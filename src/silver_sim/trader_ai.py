"""跨城散商 AI（可抽換市場情報、雙端積分與市場深度最佳混裝、7A 剩貨斬倉與 7B 空船調度）。

規格依據：
- docs/design/economy_v8.md §3.1, §3.2（靠港最低停泊約束、全世界貨物守恆）
- docs/design/economy_v8.md §4.1, §4.3（散商透支測試開關、雙向貿易稅與向城市有利捨入）
- docs/design/economy_v8.md §7.3（可抽換情報窗口、雙端曲線積分與邊際打平點、每格邊際利潤混裝、
  最低出航門檻不綁定固定日薪、四道計算減重、7A 到港保本先賣／剩貨分流／漸進讓價／強制斬倉、
  7B 空船計入空跑時間之兩段式調度）
"""

from __future__ import annotations

import hashlib
import random
import time
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING, Protocol, runtime_checkable

from silver_sim.auto_route import max_sell_qty_within_price_limit
from silver_sim.buy_orders import PortBuyOrder, effective_buy_order_unit_price
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    CargoLotAge,
    Fleet,
    FleetOwnershipError,
    FleetStatus,
    Ship,
    fleet_buy_from_market,
    fleet_sell_to_market,
    resolve_good_cargo_space,
)
from silver_sim.harbor_lighterage import HarborDepth
if TYPE_CHECKING:
    from silver_sim.shipbuilding import ShipbuildingManager
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    InsufficientFundsError,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    PriceBand,
    PriceModel,
)
from silver_sim.sea_chart import RouteNotFoundError, SeaRoute, compute_voyage_ticks
from silver_sim.trader_advisor import (
    FleetBurnRecord,
    FleetMandate,
    FleetProfile,
    MandateRole,
    MerchantArchetype,
    MerchantTradeMemoryView,
    TraderAdvisorConfig,
    assign_guild_mandates,
)
from silver_sim.warehouse import InsufficientStockError

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld


EXACT_SHORTLIST_SIZE = 2
ROUND_TRIP_SHORTLIST_SIZE = 3
HERD_CONGESTION_FLEET_THRESHOLD = 3
_ZERO_FRACTION = Fraction(0)

# G18 TD-01：與 Godot trader_route_planner.gd / trader_ai.gd 1:1 位元對齊之純整數快篩與剪枝常數
SCREEN_PRICE_SCALE = 1_000_000
SCREEN_DAYS_SCALE = 1000
SCREEN_RATE_EXTRA = 1000
SCREEN_SPACE_SCALE = 1_000_000
_TRAPEZOID_DIVISOR = 2
REPO_PRUNE_TOP_PAIRS = 4


def _bf_floor_mul_int(frac: Fraction, scale: int) -> int:
    return (frac.numerator * scale) // frac.denominator


def _intel_k_buy_s(intel: CityMarketIntel) -> int:
    return _bf_floor_mul_int(intel._k_buy, SCREEN_PRICE_SCALE)  # noqa: SLF001


def _intel_k_sell_s(intel: CityMarketIntel) -> int:
    return _bf_floor_mul_int(intel._k_sell, SCREEN_PRICE_SCALE)  # noqa: SLF001


def _intel_knots_s(intel: CityMarketIntel, good_id: str) -> list[tuple[int, int]]:
    if not intel._is_five_band:  # noqa: SLF001
        return []
    raw_knots = intel.price_model.clamped_days_knots(good_id, is_specialty=intel.is_specialty(good_id))  # type: ignore[union-attr]
    return [
        (_bf_floor_mul_int(x, SCREEN_DAYS_SCALE), _bf_floor_mul_int(y, SCREEN_PRICE_SCALE))
        for x, y in raw_knots
    ]


def _intel_daily_sub(intel: CityMarketIntel, good_id: str) -> int:
    return _bf_floor_mul_int(intel.consumption_of(good_id), intel.qty_scale * SCREEN_RATE_EXTRA)


def _intel_drawdown_sub(intel: CityMarketIntel, good_id: str) -> int:
    return _bf_floor_mul_int(intel.net_daily_drawdown_of(good_id), intel.qty_scale * SCREEN_RATE_EXTRA)


def _eval_int_knots_py(knots_s: list[tuple[int, int]], daily_sub: int, stock_raw: int) -> int:
    if not knots_s:
        return 0
    last_idx = len(knots_s) - 1
    if daily_sub <= 0:
        return knots_s[last_idx][1]
    scale_mul = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
    days_s = (stock_raw * scale_mul) // daily_sub
    if days_s <= knots_s[0][0]:
        return knots_s[0][1]
    if days_s >= knots_s[last_idx][0]:
        return knots_s[last_idx][1]
    for idx in range(last_idx):
        x1, y1 = knots_s[idx + 1]
        if days_s <= x1:
            x0, y0 = knots_s[idx]
            if x1 <= x0:
                return y0
            return y0 + ((y1 - y0) * (days_s - x0)) // (x1 - x0)
    return knots_s[last_idx][1]


def _intel_spot_s(intel: CityMarketIntel, good_id: str) -> int:
    if intel._is_five_band:  # noqa: SLF001
        return _eval_int_knots_py(_intel_knots_s(intel, good_id), _intel_daily_sub(intel, good_id), intel.stock_of(good_id).raw)
    return _bf_floor_mul_int(intel.current_price(good_id), SCREEN_PRICE_SCALE)


def _intel_buy_orders_s(intel: CityMarketIntel, good_id: str) -> list[tuple[int, int]]:
    orders = intel.buy_orders_of(good_id)
    if not orders:
        return []
    out: list[tuple[int, int]] = []
    for o in orders:
        out.append((o.remaining_qty.raw, _bf_floor_mul_int(o.effective_unit_price, SCREEN_PRICE_SCALE)))
    return out


def _integrate_int_knots_py(
    knots_s: list[tuple[int, int]],
    daily_sub: int,
    q_lo_raw: int,
    q_hi_raw: int,
    qty_scale: int,
    money_scale: int,
) -> int:
    if q_hi_raw <= q_lo_raw or not knots_s:
        return 0
    last_idx = len(knots_s) - 1
    floor_p_s = knots_s[last_idx][1]
    if daily_sub <= 0:
        silver_s = ((q_hi_raw - q_lo_raw) * floor_p_s) // qty_scale
        return (silver_s * money_scale) // SCREEN_PRICE_SCALE
    days_mul = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
    d_lo = (q_lo_raw * days_mul) // daily_sub
    d_hi = (q_hi_raw * days_mul) // daily_sub
    area_sum = 0
    for idx in range(last_idx):
        x0, y0 = knots_s[idx]
        x1, y1 = knots_s[idx + 1]
        if x1 <= d_lo:
            continue
        if x0 >= d_hi:
            break
        l_d = x0 if d_lo <= x0 else d_lo
        r_d = x1 if d_hi >= x1 else d_hi
        w_d = r_d - l_d
        if w_d <= 0:
            continue
        p_l = y0
        p_r = y1
        if x1 > x0:
            dx_k = x1 - x0
            dy_k = y1 - y0
            if l_d > x0:
                p_l = y0 + (dy_k * (l_d - x0)) // dx_k
            if r_d < x1:
                p_r = y0 + (dy_k * (r_d - x0)) // dx_k
        area_sum += ((p_l + p_r) * w_d) // _TRAPEZOID_DIVISOR
    last_x = knots_s[last_idx][0]
    if d_hi > last_x:
        tl = last_x if d_lo <= last_x else d_lo
        tw = d_hi - tl
        if tw > 0:
            area_sum += floor_p_s * tw
    if area_sum <= 0:
        return 0
    silver_scaled = (area_sum * daily_sub) // (SCREEN_DAYS_SCALE * SCREEN_RATE_EXTRA * qty_scale)
    return (silver_scaled * money_scale) // SCREEN_PRICE_SCALE


def _integrate_int_intel_py(intel: CityMarketIntel, good_id: str, q_lo_raw: int, q_hi_raw: int) -> int:
    if q_hi_raw <= q_lo_raw:
        return 0
    if intel._is_five_band:  # noqa: SLF001
        return _integrate_int_knots_py(
            _intel_knots_s(intel, good_id),
            _intel_daily_sub(intel, good_id),
            q_lo_raw,
            q_hi_raw,
            intel.qty_scale,
            intel.money_scale,
        )
    mid_px_s = _intel_spot_s(intel, good_id)
    silver_s = ((q_hi_raw - q_lo_raw) * mid_px_s) // intel.qty_scale
    return (silver_s * intel.money_scale) // SCREEN_PRICE_SCALE


def _merge_buy_orders_with_market_int_py(
    knots_s: list[tuple[int, int]],
    daily_sub: int,
    base_stock_raw: int,
    orders_s: list[tuple[int, int]],
    max_total_q_raw: int,
) -> list[tuple[int, int, int, int]]:
    if max_total_q_raw <= 0 or not knots_s:
        return []
    last_idx = len(knots_s) - 1
    floor_p_s = knots_s[last_idx][1]
    pieces: list[tuple[int, int, int]] = []
    if daily_sub <= 0:
        pieces.append((-1, floor_p_s, floor_p_s))
    else:
        days_mul = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
        d_start = (base_stock_raw * days_mul) // daily_sub
        for idx in range(last_idx):
            xa, ya = knots_s[idx]
            xb, yb = knots_s[idx + 1]
            if xb <= d_start:
                continue
            left_d = xa if d_start <= xa else d_start
            left_p = ya
            if left_d != xa and xb > xa:
                left_p = ya + ((yb - ya) * (left_d - xa)) // (xb - xa)
            dx_raw = ((xb - left_d) * daily_sub) // days_mul
            if dx_raw > 0:
                pieces.append((dx_raw, left_p, yb))
        pieces.append((-1, floor_p_s, floor_p_s))
    segments: list[tuple[int, int, int, int]] = []
    q_cur = 0
    ord_idx = 0
    mkt_idx = 0
    rem_dx, mkt_p0, mkt_p1 = pieces[0]
    while q_cur < max_total_q_raw:
        need = max_total_q_raw - q_cur
        has_ord = ord_idx < len(orders_s)
        ord_px = orders_s[ord_idx][1] if has_ord else -1
        if has_ord and ord_px >= mkt_p0:
            ord_rem = orders_s[ord_idx][0]
            take_q = ord_rem if ord_rem <= need else need
            if take_q > 0:
                segments.append((q_cur, q_cur + take_q, ord_px, ord_px))
                q_cur += take_q
            ord_idx += 1
            continue
        if rem_dx < 0:
            segments.append((q_cur, max_total_q_raw, mkt_p0, mkt_p0))
            break
        if has_ord and mkt_p1 < ord_px < mkt_p0:
            split_dx = (rem_dx * (mkt_p0 - ord_px)) // (mkt_p0 - mkt_p1)
            take_q2 = split_dx if split_dx <= need else need
            if take_q2 > 0:
                end_p2 = ord_px if take_q2 == split_dx else mkt_p0 - ((mkt_p0 - mkt_p1) * take_q2) // rem_dx
                segments.append((q_cur, q_cur + take_q2, mkt_p0, end_p2))
                q_cur += take_q2
                rem_dx -= take_q2
                mkt_p0 = end_p2
            else:
                mkt_p0 = ord_px
            if rem_dx <= 0:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = pieces[mkt_idx]
        else:
            take_q3 = rem_dx if rem_dx <= need else need
            if take_q3 > 0:
                end_p3 = mkt_p1 if take_q3 == rem_dx else mkt_p0 - ((mkt_p0 - mkt_p1) * take_q3) // rem_dx
                segments.append((q_cur, q_cur + take_q3, mkt_p0, end_p3))
                q_cur += take_q3
                rem_dx -= take_q3
                if rem_dx <= 0:
                    mkt_idx += 1
                    rem_dx, mkt_p0, mkt_p1 = pieces[mkt_idx]
                else:
                    mkt_p0 = end_p3
            else:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = pieces[mkt_idx]
    return segments


def _integrate_merged_int_money_py(
    segs: list[tuple[int, int, int, int]],
    qty_scale: int,
    money_scale: int,
) -> int:
    silver_s = 0
    for q0, q1, p0, p1 in segs:
        if q1 > q0:
            mid_p = (p0 + p1) // _TRAPEZOID_DIVISOR
            silver_s += ((q1 - q0) * mid_p) // qty_scale
    return (silver_s * money_scale) // SCREEN_PRICE_SCALE


def _snap_buy_cost_int_py(
    origin_intel: CityMarketIntel,
    sp_map: Mapping[str, int],
    unit_spaces: Mapping[str, int],
    good_curve_meta: Mapping[str, tuple[int, int]],
    k_a: int,
) -> int:
    cost_raw = 0
    qty_scale = origin_intel.qty_scale
    for g, sp_m in sp_map.items():
        if sp_m > 0:
            sa_g = good_curve_meta[g][0]
            q_raw = min(sa_g, (sp_m * qty_scale) // unit_spaces[g])
            if q_raw > 0:
                gross = _integrate_int_intel_py(origin_intel, g, sa_g - q_raw, sa_g)
                cost_raw += (gross * k_a) // SCREEN_PRICE_SCALE
    return cost_raw


def _filter_top_goods_int(
    segs_by_good: dict[str, list[tuple[int, int, int, int]]],
    unit_spaces: dict[str, int],
    good_curve_meta: dict[str, tuple[int, int]] | None,
    good_rem_orders: dict[str, list[tuple[int, int]]] | None,
    max_goods: int,
) -> None:
    """依單位艙容邊際淨利（最高段 y0）由高至低保留最多 max_goods 種商品，同分依 good_id 升序打破平手。"""
    if max_goods <= 0 or len(segs_by_good) <= max_goods:
        return
    ranked = sorted(
        segs_by_good.keys(),
        key=lambda g: (-max(seg[2] for seg in segs_by_good[g]), g),
    )
    keep = set(ranked[:max_goods])
    for g in list(segs_by_good.keys()):
        if g not in keep:
            segs_by_good.pop(g, None)
            unit_spaces.pop(g, None)
            if good_curve_meta is not None:
                good_curve_meta.pop(g, None)
            if good_rem_orders is not None:
                good_rem_orders.pop(g, None)


def _filter_top_goods_exact(
    segments_by_good: dict[str, tuple[_MarginalSpaceSegment, ...]],
    unit_spaces: dict[str, Fraction],
    max_goods: int,
) -> None:
    """精確 Fraction 版 top-N 貨種截斷（最高段 y0 降序，good_id 升序打破平手）。"""
    if max_goods <= 0 or len(segments_by_good) <= max_goods:
        return
    ranked = sorted(
        segments_by_good.keys(),
        key=lambda g: (-max(seg.y0 for seg in segments_by_good[g]), g),
    )
    keep = set(ranked[:max_goods])
    for g in list(segments_by_good.keys()):
        if g not in keep:
            segments_by_good.pop(g, None)
            unit_spaces.pop(g, None)


def _filter_top_goods_float(
    segs_by_good: dict[str, list[tuple[float, float, float, float]]],
    unit_spaces: dict[str, float],
    good_curve_cache: dict[str, Any],
    good_rem_orders: dict[str, Any],
    max_goods: int,
) -> None:
    """預篩 float 版 top-N 貨種截斷（最高段 y0 降序，good_id 升序打破平手）。"""
    if max_goods <= 0 or len(segs_by_good) <= max_goods:
        return
    ranked = sorted(
        segs_by_good.keys(),
        key=lambda g: (-max(seg[2] for seg in segs_by_good[g]), g),
    )
    keep = set(ranked[:max_goods])
    for g in list(segs_by_good.keys()):
        if g not in keep:
            segs_by_good.pop(g, None)
            unit_spaces.pop(g, None)
            good_curve_cache.pop(g, None)
            good_rem_orders.pop(g, None)


def _fast_alloc_int_direct_py(
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    remaining_space_micro: int,
    available_cash_raw: int,
    unlimited_cash: bool,
    per_good_spaces_micro: Mapping[str, int],
    default_space_micro: int,
    max_goods_per_dispatch: int = 0,
) -> tuple[dict[str, int], int]:
    qty_scale = origin_intel.qty_scale
    k_a = _intel_k_buy_s(origin_intel)
    k_b = _intel_k_sell_s(dest_intel)
    both_five_band = origin_intel._is_five_band and dest_intel._is_five_band  # noqa: SLF001
    days_mul = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE

    segs_by_good: dict[str, list[tuple[int, int, int, int]]] = {}
    unit_spaces: dict[str, int] = {}
    good_curve_meta: dict[str, tuple[int, int]] = {}
    good_rem_orders: dict[str, list[tuple[int, int]]] = {}
    quick_rejects = 0

    if remaining_space_micro > 0 and (unlimited_cash or available_cash_raw > 0):
        for gid in origin_intel.list_tradable_goods():
            sa = origin_intel.stock_of(gid).raw
            if sa <= 0:
                continue
            if k_b <= 0:
                quick_rejects += 1
                continue
            p_a = _intel_spot_s(origin_intel, gid)
            sb_eff = dest_intel.stock_of(gid).raw
            p_b = _intel_spot_s(dest_intel, gid)
            rem_ord = _intel_buy_orders_s(dest_intel, gid)
            p_b_top = max(p_b, rem_ord[0][1]) if rem_ord else p_b
            if p_b_top * k_b <= p_a * k_a:
                quick_rejects += 1
                continue
            unit_sp = per_good_spaces_micro.get(gid, default_space_micro)
            max_q_space = (remaining_space_micro * qty_scale) // unit_sp
            q_cap = sa if sa < max_q_space else max_q_space
            if q_cap <= 0:
                continue

            good_segs: list[tuple[int, int, int, int]] = []
            if both_five_band:
                fk_a = _intel_knots_s(origin_intel, gid)
                fk_b = _intel_knots_s(dest_intel, gid)
                da = _intel_daily_sub(origin_intel, gid)
                db = _intel_daily_sub(dest_intel, gid)
                if not rem_ord:
                    pts_set = {0, q_cap}
                    if da > 0:
                        for kpx, _ in fk_a:
                            qp = sa - (kpx * da) // days_mul
                            if 0 < qp < q_cap:
                                pts_set.add(qp)
                    if db > 0:
                        for kpx, _ in fk_b:
                            qp = (kpx * db) // days_mul - sb_eff
                            if 0 < qp < q_cap:
                                pts_set.add(qp)
                    pts = sorted(pts_set)
                    qa = pts[0]
                    pb_a0 = _eval_int_knots_py(fk_b, db, sb_eff + qa)
                    pa_a0 = _eval_int_knots_py(fk_a, da, sa - qa)
                    ma = (pb_a0 * k_b) // SCREEN_PRICE_SCALE - (pa_a0 * k_a) // SCREEN_PRICE_SCALE
                    for pidx in range(len(pts) - 1):
                        if ma <= 0:
                            break
                        qb = pts[pidx + 1]
                        pb_b0 = _eval_int_knots_py(fk_b, db, sb_eff + qb)
                        pa_b0 = _eval_int_knots_py(fk_a, da, sa - qb)
                        mb = (pb_b0 * k_b) // SCREEN_PRICE_SCALE - (pa_b0 * k_a) // SCREEN_PRICE_SCALE
                        x0_m = (qa * unit_sp) // qty_scale
                        y0_s = (ma * SCREEN_SPACE_SCALE) // unit_sp
                        if mb >= 0:
                            x1_m = (qb * unit_sp) // qty_scale
                            y1_s = (mb * SCREEN_SPACE_SCALE) // unit_sp
                            if x1_m > x0_m:
                                good_segs.append((x0_m, x1_m, y0_s, y1_s))
                            if mb == 0:
                                break
                            qa = qb
                            ma = mb
                        else:
                            denom = ma - mb
                            q_star = qa + ((qb - qa) * ma) // denom if denom > 0 else qa
                            xs_m = (q_star * unit_sp) // qty_scale
                            if xs_m > x0_m:
                                good_segs.append((x0_m, xs_m, y0_s, 0))
                            break
                else:
                    d_segs = _merge_buy_orders_with_market_int_py(fk_b, db, sb_eff, rem_ord, q_cap)
                    a_pts_set: set[int] = set()
                    if da > 0:
                        for kpx, _ in fk_a:
                            qp = sa - (kpx * da) // days_mul
                            if 0 < qp < q_cap:
                                a_pts_set.add(qp)
                    a_pts = sorted(a_pts_set)
                    stopped = False
                    for bq0, bq1, bp0, bp1 in d_segs:
                        if stopped:
                            break
                        if bq1 <= bq0:
                            continue
                        sub_pts = [bq0] + [qp for qp in a_pts if bq0 < qp < bq1] + [bq1]
                        b_span = bq1 - bq0
                        for sidx in range(len(sub_pts) - 1):
                            qa2 = sub_pts[sidx]
                            qb2 = sub_pts[sidx + 1]
                            pa_qa = _eval_int_knots_py(fk_a, da, sa - qa2)
                            pb_qa = bp0 if bp0 == bp1 else bp0 + ((bp1 - bp0) * (qa2 - bq0)) // b_span
                            ma2 = (pb_qa * k_b) // SCREEN_PRICE_SCALE - (pa_qa * k_a) // SCREEN_PRICE_SCALE
                            if ma2 <= 0:
                                stopped = True
                                break
                            pa_qb = _eval_int_knots_py(fk_a, da, sa - qb2)
                            pb_qb = bp0 if bp0 == bp1 else bp0 + ((bp1 - bp0) * (qb2 - bq0)) // b_span
                            mb2 = (pb_qb * k_b) // SCREEN_PRICE_SCALE - (pa_qb * k_a) // SCREEN_PRICE_SCALE
                            x0_m2 = (qa2 * unit_sp) // qty_scale
                            y0_s2 = (ma2 * SCREEN_SPACE_SCALE) // unit_sp
                            if mb2 >= 0:
                                x1_m2 = (qb2 * unit_sp) // qty_scale
                                y1_s2 = (mb2 * SCREEN_SPACE_SCALE) // unit_sp
                                if x1_m2 > x0_m2:
                                    good_segs.append((x0_m2, x1_m2, y0_s2, y1_s2))
                                if mb2 == 0:
                                    stopped = True
                                    break
                            else:
                                denom2 = ma2 - mb2
                                q_star2 = qa2 + ((qb2 - qa2) * ma2) // denom2 if denom2 > 0 else qa2
                                xs_m2 = (q_star2 * unit_sp) // qty_scale
                                if xs_m2 > x0_m2:
                                    good_segs.append((x0_m2, xs_m2, y0_s2, 0))
                                stopped = True
                                break
                    good_rem_orders[gid] = rem_ord
            else:
                m0 = (p_b_top * k_b) // SCREEN_PRICE_SCALE - (p_a * k_a) // SCREEN_PRICE_SCALE
                if m0 > 0:
                    qx1 = (q_cap * unit_sp) // qty_scale
                    if qx1 > 0:
                        good_segs.append((0, qx1, (m0 * SCREEN_SPACE_SCALE) // unit_sp, 0))
                    if rem_ord:
                        good_rem_orders[gid] = rem_ord

            if good_segs:
                segs_by_good[gid] = good_segs
                unit_spaces[gid] = unit_sp
                good_curve_meta[gid] = (sa, sb_eff)

    _filter_top_goods_int(
        segs_by_good, unit_spaces, good_curve_meta, good_rem_orders, max_goods_per_dispatch
    )

    est_buy_qty_raw: dict[str, int] = {}
    if not segs_by_good:
        return est_buy_qty_raw, quick_rejects

    gids = sorted(segs_by_good.keys())
    alloc_sp = {g: 0 for g in gids}
    snapshots: list[dict[str, int]] = []
    if not unlimited_cash:
        snapshots.append(dict(alloc_sp))
    heights_set: set[int] = set()
    horiz_by_y: dict[int, list[tuple[str, int, int]]] = {}
    slope_entries: list[list[Any]] = []
    for g in gids:
        seg_list = segs_by_good[g]
        s_segs: list[tuple[int, int, int, int]] = []
        has_prev = False
        prev_y1 = 0
        is_mono = True
        for x0, x1, y0, y1 in seg_list:
            heights_set.add(y0)
            if y1 != y0:
                heights_set.add(y1)
            if y0 == y1:
                horiz_by_y.setdefault(y0, []).append((g, x0, x1))
            elif y0 > y1:
                if has_prev and y0 > prev_y1:
                    is_mono = False
                has_prev = True
                prev_y1 = y1
                s_segs.append((y0, y1, x1 - x0, y0 - y1))
        slope_entries.append([g, s_segs, seg_list, len(s_segs), 0, is_mono])

    heights = sorted(heights_set, reverse=True)
    rem = remaining_space_micro
    n_h = len(heights)
    for hidx in range(n_h):
        if rem <= 0:
            break
        hy = heights[hidx]
        if hy in horiz_by_y:
            for hg, hx0, hx1 in horiz_by_y[hy]:
                if rem <= 0:
                    break
                cur_sp = alloc_sp[hg]
                if cur_sp <= hx1:
                    sx = cur_sp if cur_sp > hx0 else hx0
                    step = min(hx1 - sx, rem)
                    if step > 0:
                        alloc_sp[hg] = sx + step
                        rem -= step
                        if not unlimited_cash:
                            snapshots.append(dict(alloc_sp))
        if rem <= 0 or hidx == n_h - 1:
            break
        ny = heights[hidx + 1]
        dy = hy - ny
        if dy <= 0:
            continue
        active_needs: list[tuple[str, int]] = []
        needed_space = 0
        for se in slope_entries:
            sg, s_segs, seg_list, n_s, c, is_mono = se
            if is_mono:
                while c < n_s and s_segs[c][1] >= hy:
                    c += 1
                se[4] = c
                if c < n_s:
                    ss_y0, ss_y1, ss_w, ss_h = s_segs[c]
                    if ss_y0 >= hy and ss_y1 <= ny:
                        need_g = (dy * ss_w) // ss_h
                        if need_g > 0:
                            active_needs.append((sg, need_g))
                            needed_space += need_g
            else:
                for sx0, sx1, sy0_r, sy1_r in seg_list:
                    if sy0_r > sy1_r and sy0_r >= hy and sy1_r <= ny:
                        need_g2 = (dy * (sx1 - sx0)) // (sy0_r - sy1_r)
                        if need_g2 > 0:
                            active_needs.append((sg, need_g2))
                            needed_space += need_g2
                        break
        if needed_space <= 0:
            continue
        if needed_space <= rem:
            for ag, an_v in active_needs:
                alloc_sp[ag] += an_v
            rem -= needed_space
            if not unlimited_cash:
                snapshots.append(dict(alloc_sp))
        else:
            for ag, an_v in active_needs:
                alloc_sp[ag] += (rem * an_v) // needed_space
            rem = 0
            if not unlimited_cash:
                snapshots.append(dict(alloc_sp))
            break

    chosen_sp = alloc_sp
    if not unlimited_cash:
        full_c = _snap_buy_cost_int_py(origin_intel, alloc_sp, unit_spaces, good_curve_meta, k_a)
        if full_c > available_cash_raw and full_c > 0:
            lo_s = snapshots[0]
            hi_s = snapshots[-1]
            lo_c = 0
            hi_c = full_c
            for sidx in range(len(snapshots) - 1):
                c_nxt = _snap_buy_cost_int_py(origin_intel, snapshots[sidx + 1], unit_spaces, good_curve_meta, k_a)
                if c_nxt > available_cash_raw:
                    lo_s = snapshots[sidx]
                    hi_s = snapshots[sidx + 1]
                    hi_c = c_nxt
                    break
                lo_c = c_nxt
            cash_span = hi_c - lo_c
            cash_rem = max(0, min(available_cash_raw - lo_c, max(0, cash_span)))
            chosen_sp = {}
            for g in gids:
                s0_g = lo_s.get(g, 0)
                s1_g = hi_s.get(g, 0)
                chosen_sp[g] = (s0_g + ((s1_g - s0_g) * cash_rem) // cash_span) if cash_span > 0 else s0_g

    money_scale = origin_intel.money_scale
    for g in gids:
        sp_m = chosen_sp.get(g, 0)
        if sp_m <= 0:
            continue
        q_raw = (sp_m * qty_scale) // unit_spaces[g]
        if q_raw <= 0:
            continue
        sa_g, sb_eff_g = good_curve_meta[g]
        if q_raw > sa_g:
            q_raw = sa_g
        if q_raw <= 0:
            continue
        bc_gross = _integrate_int_intel_py(origin_intel, g, sa_g - q_raw, sa_g)
        bc_raw = (bc_gross * k_a) // SCREEN_PRICE_SCALE
        rem_ord = good_rem_orders.get(g, [])
        if not rem_ord:
            if dest_intel._is_five_band:  # noqa: SLF001
                sr_gross = _integrate_int_knots_py(
                    _intel_knots_s(dest_intel, g),
                    _intel_daily_sub(dest_intel, g),
                    sb_eff_g,
                    sb_eff_g + q_raw,
                    qty_scale,
                    money_scale,
                )
            else:
                sr_gross = _integrate_int_intel_py(dest_intel, g, sb_eff_g, sb_eff_g + q_raw)
        elif dest_intel._is_five_band:  # noqa: SLF001
            segs_g = _merge_buy_orders_with_market_int_py(
                _intel_knots_s(dest_intel, g),
                _intel_daily_sub(dest_intel, g),
                sb_eff_g,
                rem_ord,
                q_raw,
            )
            sr_gross = _integrate_merged_int_money_py(segs_g, qty_scale, money_scale)
        else:
            top_px_s = rem_ord[0][1]
            sr_gross = (((q_raw * top_px_s) // qty_scale) * money_scale) // SCREEN_PRICE_SCALE
        sr_raw = (sr_gross * k_b) // SCREEN_PRICE_SCALE
        if sr_raw - bc_raw > 0:
            est_buy_qty_raw[g] = q_raw
    return est_buy_qty_raw, quick_rejects


def _ceil_fraction_to_int(val: Fraction) -> int:
    num = val.numerator
    if num <= 0:
        return 0
    den = val.denominator
    return (num + den - 1) // den


def _floor_fraction_to_int(val: Fraction) -> int:
    num = val.numerator
    if num <= 0:
        return 0
    return num // val.denominator


@dataclass(frozen=True)
class FleetExpansionConfig:
    """散商市場自適應原地加掛同型船與四道護欄參數（全數集中定義於 data/，零 magic number）。"""

    enabled: bool = False
    review_interval_days: int = 30
    min_recent_trade_load_ratio: Fraction = Fraction(65, 100)
    max_ships_per_fleet: int = 8
    cash_reserve_after_purchase: Fraction = Fraction(15000, 1)
    ship_purchase_cost_by_type: Mapping[str, Fraction] = field(default_factory=dict)
    max_new_ships_per_trader_per_review: int = 1
    min_trips_since_last_expansion: int = 1
    working_capital_per_existing_ship: Fraction = Fraction(0)
    require_retained_earnings_only: bool = False
    require_positive_recent_operating_profit: bool = False

    def __post_init__(self) -> None:
        if not isinstance(self.enabled, bool):
            raise TypeError("FleetExpansionConfig.enabled must be bool")
        if not isinstance(self.require_retained_earnings_only, bool):
            raise TypeError(
                "FleetExpansionConfig.require_retained_earnings_only must be bool"
            )
        if not isinstance(self.require_positive_recent_operating_profit, bool):
            raise TypeError(
                "FleetExpansionConfig.require_positive_recent_operating_profit must be bool"
            )
        if self.review_interval_days < 1:
            raise ValueError(
                f"review_interval_days must be >= 1, got {self.review_interval_days}"
            )
        if not (0 < self.min_recent_trade_load_ratio <= 1):
            raise ValueError(
                "min_recent_trade_load_ratio must be in (0, 1], "
                f"got {self.min_recent_trade_load_ratio}"
            )
        if self.max_ships_per_fleet < 1:
            raise ValueError(
                f"max_ships_per_fleet must be >= 1, got {self.max_ships_per_fleet}"
            )
        if self.max_new_ships_per_trader_per_review < 1:
            raise ValueError(
                "max_new_ships_per_trader_per_review must be >= 1, "
                f"got {self.max_new_ships_per_trader_per_review}"
            )
        if self.min_trips_since_last_expansion < 1:
            raise ValueError(
                "min_trips_since_last_expansion must be >= 1, "
                f"got {self.min_trips_since_last_expansion}"
            )
        if self.cash_reserve_after_purchase < 0:
            raise ValueError(
                "cash_reserve_after_purchase must be >= 0, "
                f"got {self.cash_reserve_after_purchase}"
            )
        if self.working_capital_per_existing_ship < 0:
            raise ValueError(
                "working_capital_per_existing_ship must be >= 0, "
                f"got {self.working_capital_per_existing_ship}"
            )
        copied: dict[str, Fraction] = {}
        for st_id, cost in self.ship_purchase_cost_by_type.items():
            if not st_id or cost <= 0:
                raise ValueError(
                    f"Invalid ship_purchase_cost_by_type[{st_id!r}]={cost}"
                )
            copied[st_id] = cost
        object.__setattr__(self, "ship_purchase_cost_by_type", copied)


@dataclass(frozen=True)
class TraderAIConfig:
    """散商 AI 決策參數設定（全部由外部集中設定傳入，零 magic number）。"""

    min_dispatch_profit: Fraction
    min_dispatch_roi: Fraction
    idle_recheck_ticks: int
    hop_discount_step: Fraction
    min_discount_floor_ratio: Fraction
    max_cargo_hops: int
    max_cargo_hold_ticks: int
    initial_stagger_max_ticks: int = 0
    initial_stagger_seed: int = 0
    include_port_stay_in_score: bool = False
    compare_empty_reposition_against_local: bool = False
    in_transit_cargo_discount_ratio: Fraction = Fraction(0)
    planned_return_reservation_ratio: Fraction = Fraction(0)
    home_port_return_priority_multiplier: Fraction = Fraction(1)
    home_port_max_away_hops: int = 0
    allow_reposition_piggyback_cargo: bool = False
    empty_reposition_vs_local_min_ratio: Fraction = Fraction(1)
    reposition_origin_reservation_ratio: Fraction = Fraction(0)
    voyage_consumption_projection_ratio: Fraction = Fraction(0)
    fleet_expansion: FleetExpansionConfig | None = None
    same_owner_reservation_only: bool = False
    enable_freshness_risk_discount: bool = False
    freshness_discount_horizon_days: int = 30
    freshness_min_confidence_ratio: Fraction = Fraction(7, 10)
    enable_top_k_route_dispersion: bool = False
    dispersion_top_k: int = 3
    dispersion_score_min_ratio: Fraction = Fraction(88, 100)
    enable_home_port_preventive_restock: bool = False
    preventive_restock_low_stock_days: Fraction = Fraction(15)
    preventive_restock_priority_multiplier: Fraction = Fraction(3, 2)
    preventive_restock_good_ids: frozenset[str] = field(default_factory=frozenset)
    stop_loss_local_small_cargo_ratio: Fraction = Fraction(3, 20)
    stop_loss_relocation_require_gain_above_wages: bool = True
    stop_loss_max_relocation_voyage_ticks: int = 120
    stop_loss_dust_clear_ratio: Fraction = Fraction(0)
    perf_enabled: bool = False
    perf_idle_replan_cooldown_hours: int = 0
    perf_advisor_replan_interval_days: int = 0
    perf_max_fleet_evals_per_tick: int = 0
    perf_enable_tick_intel_cache: bool = False
    perf_enable_fast_candidate_pruning: bool = False
    shipbuilding_ordnance_urgent_priority_mult: Fraction = Fraction(1, 1)
    band4_glut_export_priority_mult: Fraction = Fraction(1, 1)
    _min_dispatch_profit_f: float = field(init=False, repr=False, compare=False)
    _min_dispatch_roi_f: float = field(init=False, repr=False, compare=False)
    _hop_discount_step_f: float = field(init=False, repr=False, compare=False)
    _min_discount_floor_ratio_f: float = field(init=False, repr=False, compare=False)
    _voyage_proj_ratio_f: float = field(init=False, repr=False, compare=False)

    def __post_init__(self) -> None:
        if self.min_dispatch_profit < 0:
            raise ValueError(
                f"min_dispatch_profit must be >= 0, got {self.min_dispatch_profit}"
            )
        if self.min_dispatch_roi < 0:
            raise ValueError(
                f"min_dispatch_roi must be >= 0, got {self.min_dispatch_roi}"
            )
        if self.idle_recheck_ticks < 1:
            raise ValueError(
                f"idle_recheck_ticks must be >= 1, got {self.idle_recheck_ticks}"
            )
        if self.hop_discount_step < 0:
            raise ValueError(
                f"hop_discount_step must be >= 0, got {self.hop_discount_step}"
            )
        if (
            self.min_discount_floor_ratio < 0
            or self.min_discount_floor_ratio > 1
        ):
            raise ValueError(
                f"min_discount_floor_ratio must be in [0, 1], "
                f"got {self.min_discount_floor_ratio}"
            )
        if self.max_cargo_hops < 1:
            raise ValueError(
                f"max_cargo_hops must be >= 1, got {self.max_cargo_hops}"
            )
        if self.max_cargo_hold_ticks < 1:
            raise ValueError(
                f"max_cargo_hold_ticks must be >= 1, got {self.max_cargo_hold_ticks}"
            )
        if self.initial_stagger_max_ticks < 0:
            raise ValueError(
                f"initial_stagger_max_ticks must be >= 0, "
                f"got {self.initial_stagger_max_ticks}"
            )
        if (
            self.in_transit_cargo_discount_ratio < 0
            or self.in_transit_cargo_discount_ratio > 1
        ):
            raise ValueError(
                f"in_transit_cargo_discount_ratio must be in [0, 1], "
                f"got {self.in_transit_cargo_discount_ratio}"
            )
        if (
            self.planned_return_reservation_ratio < 0
            or self.planned_return_reservation_ratio > 1
        ):
            raise ValueError(
                f"planned_return_reservation_ratio must be in [0, 1], "
                f"got {self.planned_return_reservation_ratio}"
            )
        if self.home_port_return_priority_multiplier < 1:
            raise ValueError(
                f"home_port_return_priority_multiplier must be >= 1, "
                f"got {self.home_port_return_priority_multiplier}"
            )
        if self.home_port_max_away_hops < 0:
            raise ValueError(
                f"home_port_max_away_hops must be >= 0, "
                f"got {self.home_port_max_away_hops}"
            )
        if self.empty_reposition_vs_local_min_ratio < 1:
            raise ValueError(
                f"empty_reposition_vs_local_min_ratio must be >= 1, "
                f"got {self.empty_reposition_vs_local_min_ratio}"
            )
        if (
            self.reposition_origin_reservation_ratio < 0
            or self.reposition_origin_reservation_ratio > 1
        ):
            raise ValueError(
                f"reposition_origin_reservation_ratio must be in [0, 1], "
                f"got {self.reposition_origin_reservation_ratio}"
            )
        if (
            self.voyage_consumption_projection_ratio < 0
            or self.voyage_consumption_projection_ratio > 1
        ):
            raise ValueError(
                f"voyage_consumption_projection_ratio must be in [0, 1], "
                f"got {self.voyage_consumption_projection_ratio}"
            )
        if not isinstance(self.same_owner_reservation_only, bool):
            raise ValueError("same_owner_reservation_only must be bool")
        if not isinstance(self.enable_freshness_risk_discount, bool):
            raise ValueError("enable_freshness_risk_discount must be bool")
        if self.freshness_discount_horizon_days < 1:
            raise ValueError(
                "freshness_discount_horizon_days must be >= 1, "
                f"got {self.freshness_discount_horizon_days}"
            )
        if (
            self.freshness_min_confidence_ratio < 0
            or self.freshness_min_confidence_ratio > 1
        ):
            raise ValueError(
                "freshness_min_confidence_ratio must be in [0, 1], "
                f"got {self.freshness_min_confidence_ratio}"
            )
        if not isinstance(self.enable_top_k_route_dispersion, bool):
            raise ValueError("enable_top_k_route_dispersion must be bool")
        if self.dispersion_top_k < 1:
            raise ValueError(
                f"dispersion_top_k must be >= 1, got {self.dispersion_top_k}"
            )
        if (
            self.dispersion_score_min_ratio < 0
            or self.dispersion_score_min_ratio > 1
        ):
            raise ValueError(
                "dispersion_score_min_ratio must be in [0, 1], "
                f"got {self.dispersion_score_min_ratio}"
            )
        if not isinstance(self.enable_home_port_preventive_restock, bool):
            raise ValueError("enable_home_port_preventive_restock must be bool")
        if self.preventive_restock_low_stock_days < 0:
            raise ValueError(
                "preventive_restock_low_stock_days must be >= 0, "
                f"got {self.preventive_restock_low_stock_days}"
            )
        if self.preventive_restock_priority_multiplier < 1:
            raise ValueError(
                "preventive_restock_priority_multiplier must be >= 1, "
                f"got {self.preventive_restock_priority_multiplier}"
            )
        if self.shipbuilding_ordnance_urgent_priority_mult < 1:
            raise ValueError(
                "shipbuilding_ordnance_urgent_priority_mult must be >= 1, "
                f"got {self.shipbuilding_ordnance_urgent_priority_mult}"
            )
        if self.band4_glut_export_priority_mult < 1:
            raise ValueError(
                "band4_glut_export_priority_mult must be >= 1, "
                f"got {self.band4_glut_export_priority_mult}"
            )
        if (
            self.stop_loss_local_small_cargo_ratio < 0
            or self.stop_loss_local_small_cargo_ratio > 1
        ):
            raise ValueError(
                "stop_loss_local_small_cargo_ratio must be in [0, 1], "
                f"got {self.stop_loss_local_small_cargo_ratio}"
            )
        if not isinstance(self.stop_loss_relocation_require_gain_above_wages, bool):
            raise ValueError(
                "stop_loss_relocation_require_gain_above_wages must be bool"
            )
        if self.stop_loss_max_relocation_voyage_ticks < 0:
            raise ValueError(
                "stop_loss_max_relocation_voyage_ticks must be >= 0, "
                f"got {self.stop_loss_max_relocation_voyage_ticks}"
            )
        if (
            self.stop_loss_dust_clear_ratio < 0
            or self.stop_loss_dust_clear_ratio > 1
        ):
            raise ValueError(
                "stop_loss_dust_clear_ratio must be in [0, 1], "
                f"got {self.stop_loss_dust_clear_ratio}"
            )
        object.__setattr__(self, "_min_dispatch_profit_f", float(self.min_dispatch_profit))
        object.__setattr__(self, "_min_dispatch_roi_f", float(self.min_dispatch_roi))
        object.__setattr__(self, "_hop_discount_step_f", float(self.hop_discount_step))
        object.__setattr__(
            self, "_min_discount_floor_ratio_f", float(self.min_discount_floor_ratio)
        )
        object.__setattr__(
            self, "_voyage_proj_ratio_f", float(self.voyage_consumption_projection_ratio)
        )


@dataclass(frozen=True)
class TraderAITelemetry:
    """散商 AI 運作統計遙測（用於驗證計算減重、調度、斬倉、收購單交貨與動態加船行為）。"""

    decision_evaluations: int
    idle_cooldown_skips: int
    quick_reject_skips: int
    trade_dispatches: int
    reposition_dispatches: int
    stop_loss_local_liquidations: int
    stop_loss_relocation_dispatches: int
    buy_order_deliveries: int = 0
    ships_added: int = 0
    crew_added: int = 0
    ship_purchase_spend_raw: int = 0
    stop_loss_local_sold_qty_raw: int = 0
    stop_loss_relocation_qty_raw: int = 0
    expected_trade_profit_raw_total: int = 0
    top_k_dispersed_dispatches: int = 0
    preventive_restock_dispatches: int = 0
    liner_trade_dispatches: int = 0
    liner_empty_reposition_dispatches: int = 0
    liner_skip_stop_dispatches: int = 0
    liner_circuit_breaker_triggers: int = 0
    advisor_reviews_run: int = 0
    burn_memory_records_logged: int = 0
    roamer_trade_dispatches: int = 0
    liner_stop_loss_local_liquidations: int = 0
    roamer_stop_loss_local_liquidations: int = 0
    liner_stop_loss_local_sold_qty_raw: int = 0
    roamer_stop_loss_local_sold_qty_raw: int = 0
    non_trade_ship_ai_purchase_count: int = 0


@dataclass(frozen=True)
class FleetAITelemetry:
    """單一散商船隊完整營運與決策遙測快照。"""

    fleet_id: str
    home_port_id: str | None
    trade_dispatches: int
    empty_reposition_dispatches: int
    stop_loss_local_liquidations: int
    stop_loss_relocation_dispatches: int
    home_arrivals: int
    total_departures: int
    sum_departure_load_ratio: Fraction
    goods_bought_qty_raw: int
    goods_bought_space: Fraction
    goods_sold_qty_raw: int
    max_other_fleets_same_dest: int
    departures_with_3plus_en_route: int
    reposition_piggyback_dispatches: int = 0
    sum_trade_load_ratio: Fraction = field(default_factory=Fraction)
    sum_trade_cargo_space: Fraction = field(default_factory=Fraction)
    chained_empty_repositions: int = 0
    buy_order_deliveries: int = 0
    buy_order_delivered_qty_raw: int = 0
    goods_bought_qty_raw_by_good: Mapping[str, int] = field(default_factory=dict)
    ships_added: int = 0
    crew_added: int = 0
    ship_purchase_spend_raw: int = 0
    departures_with_3plus_same_good_en_route: int = 0
    max_other_fleets_same_dest_good: int = 0
    expected_trade_profit_raw_total: int = 0
    stop_loss_local_sold_qty_raw: int = 0
    stop_loss_relocation_qty_raw: int = 0
    top_k_dispersed_dispatches: int = 0
    preventive_restock_dispatches: int = 0
    liner_trade_dispatches: int = 0
    roamer_trade_dispatches: int = 0
    liner_empty_reposition_dispatches: int = 0
    liner_skip_stop_dispatches: int = 0
    liner_circuit_breaker_triggers: int = 0
    liner_stop_loss_local_liquidations: int = 0
    roamer_stop_loss_local_liquidations: int = 0
    liner_stop_loss_local_sold_qty_raw: int = 0
    roamer_stop_loss_local_sold_qty_raw: int = 0


@dataclass
class _MutableFleetTelemetry:
    fleet_id: str
    home_port_id: str | None
    trade_dispatches: int = 0
    empty_reposition_dispatches: int = 0
    stop_loss_local_liquidations: int = 0
    stop_loss_relocation_dispatches: int = 0
    home_arrivals: int = 0
    total_departures: int = 0
    sum_departure_load_ratio: Fraction = field(default_factory=Fraction)
    goods_bought_qty_raw: int = 0
    goods_bought_space: Fraction = field(default_factory=Fraction)
    goods_sold_qty_raw: int = 0
    max_other_fleets_same_dest: int = 0
    departures_with_3plus_en_route: int = 0
    reposition_piggyback_dispatches: int = 0
    sum_trade_load_ratio: Fraction = field(default_factory=Fraction)
    sum_trade_cargo_space: Fraction = field(default_factory=Fraction)
    chained_empty_repositions: int = 0
    buy_order_deliveries: int = 0
    buy_order_delivered_qty_raw: int = 0
    goods_bought_qty_raw_by_good: dict[str, int] = field(default_factory=dict)
    last_dispatch_kind: str = ""
    ships_added: int = 0
    crew_added: int = 0
    ship_purchase_spend_raw: int = 0
    departures_with_3plus_same_good_en_route: int = 0
    max_other_fleets_same_dest_good: int = 0
    expected_trade_profit_raw_total: int = 0
    stop_loss_local_sold_qty_raw: int = 0
    stop_loss_relocation_qty_raw: int = 0
    top_k_dispersed_dispatches: int = 0
    preventive_restock_dispatches: int = 0
    liner_trade_dispatches: int = 0
    roamer_trade_dispatches: int = 0
    liner_empty_reposition_dispatches: int = 0
    liner_skip_stop_dispatches: int = 0
    liner_circuit_breaker_triggers: int = 0
    liner_stop_loss_local_liquidations: int = 0
    roamer_stop_loss_local_liquidations: int = 0
    liner_stop_loss_local_sold_qty_raw: int = 0
    roamer_stop_loss_local_sold_qty_raw: int = 0

    def to_frozen(self) -> FleetAITelemetry:
        return FleetAITelemetry(
            fleet_id=self.fleet_id,
            home_port_id=self.home_port_id,
            trade_dispatches=self.trade_dispatches,
            empty_reposition_dispatches=self.empty_reposition_dispatches,
            stop_loss_local_liquidations=self.stop_loss_local_liquidations,
            stop_loss_relocation_dispatches=self.stop_loss_relocation_dispatches,
            home_arrivals=self.home_arrivals,
            total_departures=self.total_departures,
            sum_departure_load_ratio=self.sum_departure_load_ratio,
            goods_bought_qty_raw=self.goods_bought_qty_raw,
            goods_bought_space=self.goods_bought_space,
            goods_sold_qty_raw=self.goods_sold_qty_raw,
            max_other_fleets_same_dest=self.max_other_fleets_same_dest,
            departures_with_3plus_en_route=self.departures_with_3plus_en_route,
            reposition_piggyback_dispatches=self.reposition_piggyback_dispatches,
            sum_trade_load_ratio=self.sum_trade_load_ratio,
            sum_trade_cargo_space=self.sum_trade_cargo_space,
            chained_empty_repositions=self.chained_empty_repositions,
            buy_order_deliveries=self.buy_order_deliveries,
            buy_order_delivered_qty_raw=self.buy_order_delivered_qty_raw,
            goods_bought_qty_raw_by_good=dict(
                sorted(self.goods_bought_qty_raw_by_good.items())
            ),
            ships_added=self.ships_added,
            crew_added=self.crew_added,
            ship_purchase_spend_raw=self.ship_purchase_spend_raw,
            departures_with_3plus_same_good_en_route=(
                self.departures_with_3plus_same_good_en_route
            ),
            max_other_fleets_same_dest_good=self.max_other_fleets_same_dest_good,
            expected_trade_profit_raw_total=self.expected_trade_profit_raw_total,
            stop_loss_local_sold_qty_raw=self.stop_loss_local_sold_qty_raw,
            stop_loss_relocation_qty_raw=self.stop_loss_relocation_qty_raw,
            top_k_dispersed_dispatches=self.top_k_dispersed_dispatches,
            preventive_restock_dispatches=self.preventive_restock_dispatches,
            liner_trade_dispatches=self.liner_trade_dispatches,
            roamer_trade_dispatches=self.roamer_trade_dispatches,
            liner_empty_reposition_dispatches=self.liner_empty_reposition_dispatches,
            liner_skip_stop_dispatches=self.liner_skip_stop_dispatches,
            liner_circuit_breaker_triggers=self.liner_circuit_breaker_triggers,
            liner_stop_loss_local_liquidations=self.liner_stop_loss_local_liquidations,
            roamer_stop_loss_local_liquidations=self.roamer_stop_loss_local_liquidations,
            liner_stop_loss_local_sold_qty_raw=self.liner_stop_loss_local_sold_qty_raw,
            roamer_stop_loss_local_sold_qty_raw=self.roamer_stop_loss_local_sold_qty_raw,
        )


SHIPBUILDING_ORDNANCE_GOOD_IDS: frozenset[str] = frozenset({"cannons", "weapons"})


@dataclass(frozen=True)
class BuyOrderIntelEntry:
    """港口情報快照中可見之單張有效 PortBuyOrder 資訊（嚴禁跨船預扣）。"""

    remaining_qty: Quantity
    effective_unit_price: Fraction
    purpose: str = ""

    def __post_init__(self) -> None:
        if self.remaining_qty.raw <= 0:
            raise ValueError(
                f"BuyOrderIntelEntry.remaining_qty must be > 0, got raw={self.remaining_qty.raw}"
            )
        if self.effective_unit_price <= 0:
            raise ValueError(
                f"BuyOrderIntelEntry.effective_unit_price must be > 0, got {self.effective_unit_price}"
            )


def _five_band_market_sell_pieces(
    *,
    price_model: FiveBandPriceModel,
    good_id: str,
    base_stock: Fraction,
    daily: Fraction,
    is_specialty: bool,
) -> list[tuple[Fraction | None, Fraction, Fraction]]:
    """建構從 base_stock 起向右賣出之五段折線開放市場線段 `(dx_or_None, p_start, p_end)`。"""
    knots = price_model.clamped_days_knots(good_id, is_specialty=is_specialty)
    floor_px = knots[-1][1]
    if daily == 0:
        return [(None, floor_px, floor_px)]
    d_start = base_stock / daily
    pieces: list[tuple[Fraction | None, Fraction, Fraction]] = []
    for idx in range(len(knots) - 1):
        xa, ya = knots[idx]
        xb, yb = knots[idx + 1]
        if xb <= d_start:
            continue
        left_d = xa if d_start <= xa else d_start
        if left_d == xa or xb == xa:
            left_p = ya
        else:
            left_p = ya + (yb - ya) * (left_d - xa) / (xb - xa)
        dx = (xb - left_d) * daily
        if dx > 0:
            pieces.append((dx, left_p, yb))
    pieces.append((None, floor_px, floor_px))
    return pieces


def _merge_buy_orders_with_market_frac(
    *,
    price_model: FiveBandPriceModel,
    good_id: str,
    base_stock: Fraction,
    daily: Fraction,
    is_specialty: bool,
    orders: tuple[BuyOrderIntelEntry, ...],
    max_total_q: Fraction,
) -> tuple[list[tuple[Fraction, Fraction, Fraction, Fraction]], Fraction, Fraction]:
    """依高價優先（同價先收購單）合併港口臨時收購單與五段開放市場賣出曲線。

    回傳 `(線段列表 (q0, q1, p0, p1), 收購單合計消耗量, 開放市場合計增加量)`。
    """
    if max_total_q <= 0:
        return ([], Fraction(0), Fraction(0))
    mkt_pieces = _five_band_market_sell_pieces(
        price_model=price_model,
        good_id=good_id,
        base_stock=base_stock,
        daily=daily,
        is_specialty=is_specialty,
    )
    sorted_orders = sorted(
        orders, key=lambda o: o.effective_unit_price, reverse=True
    )
    segments: list[tuple[Fraction, Fraction, Fraction, Fraction]] = []
    q_cur = Fraction(0)
    ord_consumed = Fraction(0)
    mkt_added = Fraction(0)
    ord_idx = 0
    mkt_idx = 0
    rem_dx, mkt_p0, mkt_p1 = mkt_pieces[0]

    while q_cur < max_total_q:
        need = max_total_q - q_cur
        has_ord = ord_idx < len(sorted_orders)
        ord_px = sorted_orders[ord_idx].effective_unit_price if has_ord else Fraction(-1)
        if has_ord and ord_px >= mkt_p0:
            ord_rem = sorted_orders[ord_idx].remaining_qty.to_fraction()
            take_q = ord_rem if ord_rem <= need else need
            if take_q > 0:
                segments.append((q_cur, q_cur + take_q, ord_px, ord_px))
                q_cur += take_q
                ord_consumed += take_q
            ord_idx += 1
            continue

        if rem_dx is None:
            segments.append((q_cur, max_total_q, mkt_p0, mkt_p0))
            mkt_added += need
            q_cur = max_total_q
            break

        if has_ord and mkt_p1 < ord_px < mkt_p0:
            split_dx = rem_dx * (mkt_p0 - ord_px) / (mkt_p0 - mkt_p1)
            take_q = split_dx if split_dx <= need else need
            if take_q > 0:
                end_p = (
                    ord_px
                    if take_q == split_dx
                    else mkt_p0 - (mkt_p0 - mkt_p1) * (take_q / rem_dx)
                )
                segments.append((q_cur, q_cur + take_q, mkt_p0, end_p))
                q_cur += take_q
                mkt_added += take_q
                rem_dx = rem_dx - take_q
                mkt_p0 = end_p
            if rem_dx <= 0:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = mkt_pieces[mkt_idx]
        else:
            take_q = rem_dx if rem_dx <= need else need
            if take_q > 0:
                end_p = (
                    mkt_p1
                    if take_q == rem_dx
                    else mkt_p0 - (mkt_p0 - mkt_p1) * (take_q / rem_dx)
                )
                segments.append((q_cur, q_cur + take_q, mkt_p0, end_p))
                q_cur += take_q
                mkt_added += take_q
                rem_dx = rem_dx - take_q
                if rem_dx <= 0:
                    mkt_idx += 1
                    rem_dx, mkt_p0, mkt_p1 = mkt_pieces[mkt_idx]
                else:
                    mkt_p0 = end_p
            else:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = mkt_pieces[mkt_idx]

    return (segments, ord_consumed, mkt_added)


@dataclass(frozen=True)
class CityMarketIntel:
    """單一城市市場情報快照（與即時／延遲情報來源解耦，含港口臨時收購單）。"""

    city_id: str
    qty_scale: int
    money_scale: int
    trade_tax_rate: Fraction
    price_model: PriceModel
    daily_consumption: DailyConsumptionSnapshot
    specialty_goods: frozenset[str]
    stocks_by_good: Mapping[str, Quantity]
    observed_tick: int
    buy_orders_by_good: Mapping[str, tuple[BuyOrderIntelEntry, ...]] = field(
        default_factory=dict
    )
    true_daily_consumption: DailyConsumptionSnapshot | None = None
    local_daily_production: Mapping[str, Fraction] | None = None
    total_population: int | None = None
    active_workshop_counts_by_good: Mapping[str, int] | None = None
    total_beds: int | None = None
    class_satisfactions_int: Mapping[str, int] | None = None
    is_unknown_fallback: bool = False
    _spot_price_cache: dict[str, Fraction] = field(
        init=False, repr=False, compare=False
    )
    _spot_price_float_cache: dict[str, float] = field(
        init=False, repr=False, compare=False
    )
    _stock_float_cache: dict[str, float] = field(
        init=False, repr=False, compare=False
    )
    _consumption_float_cache: dict[str, float] = field(
        init=False, repr=False, compare=False
    )
    _net_drawdown_float_cache: dict[str, float] = field(
        init=False, repr=False, compare=False
    )
    _buy_orders_float_cache: dict[str, tuple[tuple[float, float], ...]] = field(
        init=False, repr=False, compare=False
    )
    _k_buy: Fraction = field(init=False, repr=False, compare=False)
    _k_sell: Fraction = field(init=False, repr=False, compare=False)
    _k_buy_float: float = field(init=False, repr=False, compare=False)
    _k_sell_float: float = field(init=False, repr=False, compare=False)
    _is_five_band: bool = field(init=False, repr=False, compare=False)
    _zero_qty: Quantity = field(init=False, repr=False, compare=False)
    _zero_money: Money = field(init=False, repr=False, compare=False)
    _tradable_goods_cache: tuple[str, ...] = field(
        init=False, repr=False, compare=False
    )
    _tradable_goods_set: frozenset[str] = field(
        init=False, repr=False, compare=False
    )
    _reversion_prep_cache: tuple[
        tuple[Fraction, Fraction],
        tuple[tuple[str, int, int, int, Quantity], ...],
        dict[str, Quantity],
    ] | None = field(init=False, repr=False, compare=False)
    _saturated_reverted_cache: tuple[object, CityMarketIntel] | None = field(
        init=False, repr=False, compare=False
    )

    def __post_init__(self) -> None:
        if not self.city_id:
            raise ValueError("CityMarketIntel.city_id must be non-empty")
        if self.qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {self.qty_scale}")
        if self.money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {self.money_scale}")
        if self.trade_tax_rate < 0:
            raise ValueError(
                f"trade_tax_rate must be >= 0, got {self.trade_tax_rate}"
            )
        if self.observed_tick < 0:
            raise ValueError(
                f"observed_tick must be >= 0, got {self.observed_tick}"
            )
        copied: dict[str, Quantity] = {}
        for gid, qty in self.stocks_by_good.items():
            if not gid:
                raise ValueError("stocks_by_good key must be non-empty")
            if qty.scale != self.qty_scale:
                raise ValueError(
                    f"Stock scale for {gid!r} ({qty.scale}) != qty_scale ({self.qty_scale})"
                )
            if qty.raw < 0:
                raise ValueError(
                    f"Stock for {gid!r} cannot be negative, got raw={qty.raw}"
                )
            copied[gid] = qty
        copied_orders: dict[str, tuple[BuyOrderIntelEntry, ...]] = {}
        for gid, entries in self.buy_orders_by_good.items():
            if not gid:
                raise ValueError("buy_orders_by_good key must be non-empty")
            valid_entries = tuple(
                sorted(
                    entries,
                    key=lambda e: e.effective_unit_price,
                    reverse=True,
                )
            )
            for entry in valid_entries:
                if entry.remaining_qty.scale != self.qty_scale:
                    raise ValueError(
                        f"Buy order scale for {gid!r} ({entry.remaining_qty.scale}) "
                        f"!= qty_scale ({self.qty_scale})"
                    )
            if valid_entries:
                copied_orders[gid] = valid_entries

        copied_local_prod: dict[str, Fraction] | None = None
        if self.local_daily_production is not None:
            copied_local_prod = {
                gid: val
                for gid, val in self.local_daily_production.items()
                if val > 0
            }

        if self.total_population is not None and self.total_population < 0:
            raise ValueError(
                f"total_population must be >= 0, got {self.total_population}"
            )
        copied_ws_counts: dict[str, int] | None = None
        if self.active_workshop_counts_by_good is not None:
            copied_ws_counts = {
                gid: cnt
                for gid, cnt in self.active_workshop_counts_by_good.items()
                if cnt > 0
            }

        k_buy = Fraction(1, 1) + self.trade_tax_rate
        k_sell = Fraction(1, 1) - self.trade_tax_rate
        tradable = tuple(
            sorted(
                set(copied.keys())
                | set(self.daily_consumption.list_goods())
                | set(copied_orders.keys())
            )
        )
        object.__setattr__(self, "stocks_by_good", copied)
        object.__setattr__(self, "buy_orders_by_good", copied_orders)
        object.__setattr__(self, "local_daily_production", copied_local_prod)
        object.__setattr__(self, "active_workshop_counts_by_good", copied_ws_counts)
        object.__setattr__(self, "_spot_price_cache", {})
        object.__setattr__(self, "_spot_price_float_cache", {})
        object.__setattr__(self, "_stock_float_cache", {})
        object.__setattr__(self, "_consumption_float_cache", {})
        object.__setattr__(self, "_net_drawdown_float_cache", {})
        object.__setattr__(self, "_buy_orders_float_cache", {})
        object.__setattr__(self, "_k_buy", k_buy)
        object.__setattr__(self, "_k_sell", k_sell)
        object.__setattr__(self, "_k_buy_float", float(k_buy))
        object.__setattr__(self, "_k_sell_float", float(k_sell))
        object.__setattr__(
            self, "_is_five_band", isinstance(self.price_model, FiveBandPriceModel)
        )
        object.__setattr__(self, "_zero_qty", Quantity.zero(self.qty_scale))
        object.__setattr__(self, "_zero_money", Money.zero(self.money_scale))
        object.__setattr__(self, "_tradable_goods_cache", tradable)
        object.__setattr__(self, "_tradable_goods_set", frozenset(tradable))
        object.__setattr__(self, "_reversion_prep_cache", None)
        object.__setattr__(self, "_saturated_reverted_cache", None)

    @classmethod
    def _from_derived(
        cls,
        base: CityMarketIntel,
        *,
        stocks_by_good: Mapping[str, Quantity],
        buy_orders_by_good: Mapping[str, tuple[BuyOrderIntelEntry, ...]],
        is_unknown_fallback: bool,
        stocks_same_keys: bool = True,
    ) -> CityMarketIntel:
        """從已驗證之基底快照快速衍生新庫存／急單視圖（略過重複檢核與排序）。"""
        inst = object.__new__(cls)
        object.__setattr__(inst, "city_id", base.city_id)
        object.__setattr__(inst, "qty_scale", base.qty_scale)
        object.__setattr__(inst, "money_scale", base.money_scale)
        object.__setattr__(inst, "trade_tax_rate", base.trade_tax_rate)
        object.__setattr__(inst, "price_model", base.price_model)
        object.__setattr__(inst, "daily_consumption", base.daily_consumption)
        object.__setattr__(inst, "specialty_goods", base.specialty_goods)
        object.__setattr__(inst, "stocks_by_good", stocks_by_good)
        object.__setattr__(inst, "observed_tick", base.observed_tick)
        object.__setattr__(inst, "buy_orders_by_good", buy_orders_by_good)
        object.__setattr__(inst, "true_daily_consumption", base.true_daily_consumption)
        object.__setattr__(inst, "local_daily_production", base.local_daily_production)
        object.__setattr__(inst, "total_population", base.total_population)
        object.__setattr__(
            inst, "active_workshop_counts_by_good", base.active_workshop_counts_by_good
        )
        object.__setattr__(inst, "is_unknown_fallback", is_unknown_fallback)
        object.__setattr__(inst, "_spot_price_cache", {})
        object.__setattr__(inst, "_spot_price_float_cache", {})
        object.__setattr__(inst, "_stock_float_cache", {})
        object.__setattr__(inst, "_consumption_float_cache", {})
        object.__setattr__(inst, "_net_drawdown_float_cache", {})
        object.__setattr__(inst, "_buy_orders_float_cache", {})
        object.__setattr__(inst, "_k_buy", base._k_buy)
        object.__setattr__(inst, "_k_sell", base._k_sell)
        object.__setattr__(inst, "_k_buy_float", base._k_buy_float)
        object.__setattr__(inst, "_k_sell_float", base._k_sell_float)
        object.__setattr__(inst, "_is_five_band", base._is_five_band)
        object.__setattr__(inst, "_zero_qty", base._zero_qty)
        object.__setattr__(inst, "_zero_money", base._zero_money)
        if stocks_same_keys and (
            buy_orders_by_good.keys() == base.buy_orders_by_good.keys()
            or (
                not base.buy_orders_by_good
                and all(gid in base._tradable_goods_set for gid in buy_orders_by_good)
            )
        ):
            tradable = base._tradable_goods_cache
            tradable_set = base._tradable_goods_set
        else:
            tradable = tuple(
                sorted(
                    set(stocks_by_good.keys())
                    | set(base.daily_consumption.list_goods())
                    | set(buy_orders_by_good.keys())
                )
            )
            tradable_set = frozenset(tradable)
        object.__setattr__(inst, "_tradable_goods_cache", tradable)
        object.__setattr__(inst, "_tradable_goods_set", tradable_set)
        object.__setattr__(inst, "_reversion_prep_cache", None)
        object.__setattr__(inst, "_saturated_reverted_cache", None)
        return inst

    def stock_of(self, good_id: str) -> Quantity:
        return self.stocks_by_good.get(good_id, self._zero_qty)

    def consumption_of(self, good_id: str) -> Fraction:
        return self.daily_consumption.consumption_of(good_id)

    def true_consumption_of(self, good_id: str) -> Fraction:
        if self.true_daily_consumption is not None:
            return self.true_daily_consumption.consumption_of(good_id)
        return self.consumption_of(good_id)

    def local_production_of(self, good_id: str) -> Fraction:
        if self.local_daily_production is None:
            return Fraction(0)
        return self.local_daily_production.get(good_id, Fraction(0))

    def active_workshop_count_of(self, good_id: str) -> int:
        if self.active_workshop_counts_by_good is None:
            return 0
        return self.active_workshop_counts_by_good.get(good_id, 0)

    def net_daily_drawdown_of(self, good_id: str) -> Fraction:
        net = self.true_consumption_of(good_id) - self.local_production_of(good_id)
        return net if net.numerator > 0 else Fraction(0)

    def is_specialty(self, good_id: str) -> bool:
        return good_id in self.specialty_goods

    def buy_orders_of(self, good_id: str) -> tuple[BuyOrderIntelEntry, ...]:
        return self.buy_orders_by_good.get(good_id, ())

    def buy_orders_float_of(self, good_id: str) -> tuple[tuple[float, float], ...]:
        cached = self._buy_orders_float_cache.get(good_id)
        if cached is not None:
            return cached
        orders = self.buy_orders_of(good_id)
        val = (
            tuple(
                (o.remaining_qty.raw / self.qty_scale, float(o.effective_unit_price))
                for o in orders
            )
            if orders
            else ()
        )
        self._buy_orders_float_cache[good_id] = val
        return val

    def list_tradable_goods(self) -> tuple[str, ...]:
        return self._tradable_goods_cache

    def with_consumed_self_sale(
        self, sold_by_good: Mapping[str, Quantity]
    ) -> CityMarketIntel:
        """供單一船隊在同一次航線規劃中扣除『自己』餘貨賣出所消耗的收購單／庫存（嚴禁跨船共用）。"""
        if not sold_by_good:
            return self
        new_stocks = dict(self.stocks_by_good)
        new_orders = dict(self.buy_orders_by_good)
        changed = False
        stocks_same_keys = True
        for gid, qty in sold_by_good.items():
            if qty.raw <= 0:
                continue
            changed = True
            orders = new_orders.get(gid, ())
            base_s = new_stocks.get(gid, self._zero_qty)
            if not orders:
                if gid not in new_stocks:
                    stocks_same_keys = False
                new_stocks[gid] = Quantity._from_trusted_raw(
                    base_s.raw + qty.raw, self.qty_scale
                )
                continue
            if self._is_five_band:
                assert isinstance(self.price_model, FiveBandPriceModel)
                _, ord_cons, mkt_add = _merge_buy_orders_with_market_frac(
                    price_model=self.price_model,
                    good_id=gid,
                    base_stock=base_s.to_fraction(),
                    daily=self.consumption_of(gid),
                    is_specialty=self.is_specialty(gid),
                    orders=orders,
                    max_total_q=qty.to_fraction(),
                )
                ord_cons_raw = min(
                    qty.raw,
                    (ord_cons.numerator * self.qty_scale) // ord_cons.denominator
                    if ord_cons.numerator > 0
                    else 0,
                )
                mkt_add_raw = qty.raw - ord_cons_raw
                if mkt_add_raw > 0:
                    if gid not in new_stocks:
                        stocks_same_keys = False
                    new_stocks[gid] = Quantity._from_trusted_raw(
                        base_s.raw + mkt_add_raw, self.qty_scale
                    )
                rem_consume_raw = ord_cons_raw
                updated_list: list[BuyOrderIntelEntry] = []
                for entry in orders:
                    if rem_consume_raw <= 0:
                        updated_list.append(entry)
                    elif entry.remaining_qty.raw <= rem_consume_raw:
                        rem_consume_raw -= entry.remaining_qty.raw
                    else:
                        updated_list.append(
                            BuyOrderIntelEntry(
                                remaining_qty=Quantity._from_trusted_raw(
                                    entry.remaining_qty.raw - rem_consume_raw,
                                    self.qty_scale,
                                ),
                                effective_unit_price=entry.effective_unit_price,
                            )
                        )
                        rem_consume_raw = 0
                if updated_list:
                    new_orders[gid] = tuple(updated_list)
                else:
                    new_orders.pop(gid, None)
            else:
                if gid not in new_stocks:
                    stocks_same_keys = False
                new_stocks[gid] = Quantity._from_trusted_raw(
                    base_s.raw + qty.raw, self.qty_scale
                )

        if not changed:
            return self
        return CityMarketIntel._from_derived(
            self,
            stocks_by_good=new_stocks,
            buy_orders_by_good=new_orders,
            is_unknown_fallback=self.is_unknown_fallback,
            stocks_same_keys=stocks_same_keys,
        )

    def current_price(
        self, good_id: str, *, stock_override: Quantity | None = None
    ) -> Fraction:
        if stock_override is None:
            cached = self._spot_price_cache.get(good_id)
            if cached is not None:
                return cached
            price = self.price_model.price_at(
                good_id,
                self.stock_of(good_id),
                self.consumption_of(good_id),
                is_specialty=self.is_specialty(good_id),
            )
            self._spot_price_cache[good_id] = price
            return price
        return self.price_model.price_at(
            good_id,
            stock_override,
            self.consumption_of(good_id),
            is_specialty=self.is_specialty(good_id),
        )

    def spot_price_float(self, good_id: str) -> float:
        cached = self._spot_price_float_cache.get(good_id)
        if cached is not None:
            return cached
        if self._is_five_band:
            assert isinstance(self.price_model, FiveBandPriceModel)
            cons_f = self.consumption_float(good_id)
            if cons_f <= 0.0:
                val = float(self.price_model.profile_of(good_id).price_floor)
            else:
                d = self.stock_float(good_id) / cons_f
                knots = self.price_model.clamped_days_knots_float(
                    good_id, is_specialty=self.is_specialty(good_id)
                )
                if d <= knots[0][0]:
                    val = knots[0][1]
                elif d >= knots[-1][0]:
                    val = knots[-1][1]
                else:
                    val = knots[-1][1]
                    for idx in range(len(knots) - 1):
                        x0, y0 = knots[idx]
                        x1, y1 = knots[idx + 1]
                        if d <= x1:
                            val = (
                                y0
                                if x1 <= x0
                                else y0 + (y1 - y0) * ((d - x0) / (x1 - x0))
                            )
                            break
        else:
            val = float(self.current_price(good_id))
        self._spot_price_float_cache[good_id] = val
        return val

    def stock_float(self, good_id: str) -> float:
        cached = self._stock_float_cache.get(good_id)
        if cached is not None:
            return cached
        val = self.stock_of(good_id).raw / self.qty_scale
        self._stock_float_cache[good_id] = val
        return val

    def consumption_float(self, good_id: str) -> float:
        cached = self._consumption_float_cache.get(good_id)
        if cached is not None:
            return cached
        val = float(self.consumption_of(good_id))
        self._consumption_float_cache[good_id] = val
        return val

    def net_daily_drawdown_float(self, good_id: str) -> float:
        cached = self._net_drawdown_float_cache.get(good_id)
        if cached is not None:
            return cached
        val = float(self.net_daily_drawdown_of(good_id))
        self._net_drawdown_float_cache[good_id] = val
        return val

    def quote_buy_total(
        self, good_id: str, quantity: Quantity
    ) -> tuple[Money, Money, Money]:
        """依 §4.3 / §5.5 計算向該城買貨的 (成交額, 貿易稅, 買方總支出)。"""
        if quantity.scale != self.qty_scale:
            raise ValueError(
                f"quantity scale {quantity.scale} != intel qty_scale {self.qty_scale}"
            )
        if quantity.raw <= 0:
            zero = self._zero_money
            return (zero, zero, zero)
        stock_before = self.stock_of(good_id)
        if quantity > stock_before:
            raise InsufficientStockError(
                f"Intel {self.city_id!r} stock of {good_id!r} insufficient: "
                f"available_raw={stock_before.raw}, requested_raw={quantity.raw}"
            )
        stock_after = Quantity._from_trusted_raw(
            stock_before.raw - quantity.raw, self.qty_scale
        )
        raw_area = self.price_model.trade_value(
            good_id,
            stock_before,
            stock_after,
            self.consumption_of(good_id),
            is_specialty=self.is_specialty(good_id),
        )
        trade_amount = Money.from_fraction(
            raw_area, self.money_scale, rounding=MoneyRounding.CITY_RECEIVES
        )
        tax_amount = trade_amount.apply_rate(
            self.trade_tax_rate, rounding=MoneyRounding.CITY_RECEIVES
        )
        return (trade_amount, tax_amount, trade_amount + tax_amount)

    def quote_sell_net(
        self,
        good_id: str,
        quantity: Quantity,
        *,
        stock_offset: Quantity | None = None,
    ) -> tuple[Money, Money, Money]:
        """依 §4.3 / §5.5 / §8.1 計算賣貨給該城（含高價優先之 PortBuyOrder 與市場）的 (成交額, 貿易稅, 賣方淨實收)。"""
        if quantity.scale != self.qty_scale:
            raise ValueError(
                f"quantity scale {quantity.scale} != intel qty_scale {self.qty_scale}"
            )
        if quantity.raw <= 0:
            zero = self._zero_money
            return (zero, zero, zero)
        base_stock = self.stock_of(good_id)
        if stock_offset is not None:
            if stock_offset.scale != self.qty_scale:
                raise ValueError(
                    f"stock_offset scale {stock_offset.scale} != intel qty_scale {self.qty_scale}"
                )
            base_stock = Quantity._from_trusted_raw(
                base_stock.raw + stock_offset.raw, self.qty_scale
            )

        orders = self.buy_orders_of(good_id)
        if not orders:
            stock_after = Quantity._from_trusted_raw(
                base_stock.raw + quantity.raw, self.qty_scale
            )
            raw_area = self.price_model.trade_value(
                good_id,
                base_stock,
                stock_after,
                self.consumption_of(good_id),
                is_specialty=self.is_specialty(good_id),
            )
            trade_amount = Money.from_fraction(
                raw_area, self.money_scale, rounding=MoneyRounding.CITY_PAYS
            )
            tax_amount = trade_amount.apply_rate(
                self.trade_tax_rate, rounding=MoneyRounding.CITY_RECEIVES
            )
            return (trade_amount, tax_amount, trade_amount - tax_amount)

        if isinstance(self.price_model, FiveBandPriceModel):
            segs, _, _ = _merge_buy_orders_with_market_frac(
                price_model=self.price_model,
                good_id=good_id,
                base_stock=base_stock.to_fraction(),
                daily=self.consumption_of(gid := good_id),
                is_specialty=self.is_specialty(gid),
                orders=orders,
                max_total_q=quantity.to_fraction(),
            )
            half = Fraction(1, 2)
            raw_area = sum(
                ((p0 + p1) * half * (q1 - q0) for q0, q1, p0, p1 in segs),
                Fraction(0),
            )
        else:
            daily = self.consumption_of(good_id)
            is_spec = self.is_specialty(good_id)
            rem_q = quantity
            cur_mkt = base_stock
            raw_area = Fraction(0)
            for ord_entry in orders:
                if rem_q.raw <= 0:
                    break
                cur_px = self.price_model.price_at(
                    good_id, cur_mkt, daily, is_specialty=is_spec
                )
                if ord_entry.effective_unit_price >= cur_px:
                    take = rem_q if rem_q <= ord_entry.remaining_qty else ord_entry.remaining_qty
                    raw_area += take.to_fraction() * ord_entry.effective_unit_price
                    rem_q = rem_q - take
            if rem_q.raw > 0:
                raw_area += self.price_model.trade_value(
                    good_id,
                    cur_mkt,
                    cur_mkt + rem_q,
                    daily,
                    is_specialty=is_spec,
                )

        trade_amount = Money.from_fraction(
            raw_area, self.money_scale, rounding=MoneyRounding.CITY_PAYS
        )
        tax_amount = trade_amount.apply_rate(
            self.trade_tax_rate, rounding=MoneyRounding.CITY_RECEIVES
        )
        return (trade_amount, tax_amount, trade_amount - tax_amount)


class MarketIntelProvider(Protocol):
    """可抽換市場情報查詢介面（L2 為即時全圖行情，保留日後替換為牙行延遲情報 F2）。"""

    def get_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> CityMarketIntel:
        ...

    def get_all_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        ...


@runtime_checkable
class OwnerAwareMarketIntelProvider(MarketIntelProvider, Protocol):
    """業主分帳市場情報查詢介面（牙行完整版 F2：依船主業主帳號讀取私有情報簿＋本港牙行）。"""

    def get_trader_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,
        owner_account: str,
        current_tick: int,
    ) -> CityMarketIntel | None:
        ...

    def get_all_trader_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        owner_account: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        ...


@runtime_checkable
class GuildAdvisorIntelProvider(Protocol):
    """商會戰略顧問週檢情報介面（嚴格限定合法觀察港清單；自由散商全船在海傳入空集合只讀私帳）。"""

    def get_guild_advisor_intels(
        self,
        world: MultiCityWorld,
        *,
        owner_account: str,
        legal_observer_port_ids: Iterable[str],
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        ...


def capture_live_city_intel(
    world: MultiCityWorld,
    city_id: str,
    *,
    current_tick: int,
    include_buy_orders: bool = True,
) -> CityMarketIntel:
    """擷取單一港口當下即時市場快照（可選擇是否附帶有效 PortBuyOrder）。"""
    city = world.get_city(city_id)
    market = city.market
    book = city.buy_order_book
    all_goods = sorted(
        set(city.tracked_goods)
        | set(city.city_warehouse.list_goods())
        | set(market.daily_consumption.list_goods())
        | set(market.pricing_reference_rate.list_goods())
        | (set(book.active_good_ids()) if include_buy_orders else set())
    )
    stocks = {g: city.city_warehouse.quantity_of(g) for g in all_goods}
    specialties = frozenset(g for g in all_goods if market.is_specialty(g))
    price_model = market._price_model  # noqa: SLF001

    buy_orders: dict[str, tuple[BuyOrderIntelEntry, ...]] = {}
    if include_buy_orders and not book.is_empty():
        for gid in book.sorted_active_good_ids():
            active = book.active_orders_for_good(gid, market)
            if active:
                buy_orders[gid] = tuple(
                    BuyOrderIntelEntry(
                        remaining_qty=o.remaining_qty,
                        effective_unit_price=effective_buy_order_unit_price(o, market),
                        purpose=o.purpose.value,
                    )
                    for o in active
                )

    local_prod = city.active_daily_production_by_good
    active_ws_counts = city.active_workshop_counts_by_good
    raw_sats = getattr(city, "satisfactions", None)
    sats_int: dict[str, int] | None = (
        {
            cls.value: frac.numerator // frac.denominator
            for cls, frac in raw_sats.items()
        }
        if raw_sats is not None
        else None
    )
    raw_total_beds = getattr(city, "total_beds", None)

    return CityMarketIntel(
        city_id=city_id,
        qty_scale=world.config.qty_scale,
        money_scale=world.config.money_scale,
        trade_tax_rate=market.trade_tax_rate,
        price_model=price_model,
        daily_consumption=market.pricing_reference_rate,
        specialty_goods=specialties,
        stocks_by_good=stocks,
        observed_tick=current_tick,
        buy_orders_by_good=buy_orders,
        true_daily_consumption=market.daily_consumption,
        local_daily_production=local_prod,
        total_population=city.total_population,
        active_workshop_counts_by_good=active_ws_counts,
        total_beds=raw_total_beds,
        class_satisfactions_int=sats_int,
        is_unknown_fallback=False,
    )


class RealtimeMarketIntelProvider:
    """L2/L3 預設情報提供者：回傳全海圖各城當下即時庫存、消耗參考、價格參數與港口臨時收購單（不預扣收購單）。"""

    def get_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,  # noqa: ARG002
        current_tick: int,
    ) -> CityMarketIntel:
        return capture_live_city_intel(
            world,
            city_id,
            current_tick=current_tick,
            include_buy_orders=True,
        )

    def get_all_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        return {
            cid: self.get_city_intel(
                world,
                cid,
                observer_port_id=observer_port_id,
                current_tick=current_tick,
            )
            for cid in world.list_city_ids()
        }


def max_sell_qty_for_intel(
    *,
    intel: CityMarketIntel,
    good_id: str,
    min_marginal_price: Fraction,
    max_qty: Quantity,
    stock_offset: Quantity | None = None,
) -> Quantity:
    """依指定情報來源（含港口臨時收購單）解析計算賣後邊際價不低於下限之最大可賣數量。"""
    if min_marginal_price < 0:
        raise ValueError(
            f"min_marginal_price must be >= 0, got {min_marginal_price}"
        )
    if max_qty.scale != intel.qty_scale:
        raise ValueError(
            f"max_qty scale {max_qty.scale} != intel qty_scale {intel.qty_scale}"
        )
    if max_qty.raw <= 0:
        return Quantity.zero(intel.qty_scale)

    stock_before = intel.stock_of(good_id)
    if stock_offset is not None:
        stock_before = stock_before + stock_offset
    daily = intel.consumption_of(good_id)
    is_spec = intel.is_specialty(good_id)
    price_model = intel.price_model

    orders = intel.buy_orders_of(good_id)
    ord_cap_raw = 0
    if orders:
        ord_cap_raw = sum(
            o.remaining_qty.raw
            for o in orders
            if o.effective_unit_price >= min_marginal_price
        )
        if ord_cap_raw >= max_qty.raw:
            return max_qty

    if daily.numerator == 0:
        floor_price = price_model.price_at(
            good_id, stock_before, daily, is_specialty=is_spec
        )
        if floor_price >= min_marginal_price:
            return max_qty
        return Quantity._from_trusted_raw(min(max_qty.raw, ord_cap_raw), intel.qty_scale)  # noqa: SLF001

    if intel._is_five_band:  # noqa: SLF001
        assert isinstance(price_model, FiveBandPriceModel)
        knots = price_model.clamped_days_knots(good_id, is_specialty=is_spec)
        y_ceiling = knots[0][1]
        y_floor = knots[-1][1]
        if min_marginal_price > y_ceiling:
            mkt_raw = 0
        elif min_marginal_price <= y_floor:
            return max_qty
        else:
            d_max = _ZERO_FRACTION
            for idx in range(len(knots) - 2, -1, -1):
                xa, ya = knots[idx]
                xb, yb = knots[idx + 1]
                if yb >= min_marginal_price:
                    d_max = xb
                    break
                if ya >= min_marginal_price:
                    d_max = xa + (xb - xa) * (ya - min_marginal_price) / (ya - yb)
                    break

            max_num = d_max.numerator * daily.numerator * intel.qty_scale
            max_stock_raw = (
                max_num // (d_max.denominator * daily.denominator)
                if max_num > 0
                else 0
            )
            mkt_raw = max(0, max_stock_raw - stock_before.raw)
        return Quantity._from_trusted_raw(  # noqa: SLF001
            min(max_qty.raw, ord_cap_raw + mkt_raw), intel.qty_scale
        )

    if (
        price_model.price_at(good_id, stock_before, daily, is_specialty=is_spec)
        < min_marginal_price
    ):
        mkt_raw = 0
    else:
        rem_cap = max_qty.raw - ord_cap_raw
        lo = 0
        hi = rem_cap
        while lo < hi:
            mid = (lo + hi + 1) // 2
            after_q = Quantity(raw=stock_before.raw + mid, scale=intel.qty_scale)
            if (
                price_model.price_at(good_id, after_q, daily, is_specialty=is_spec)
                >= min_marginal_price
            ):
                lo = mid
            else:
                hi = mid - 1
        mkt_raw = lo
    return Quantity(raw=min(max_qty.raw, ord_cap_raw + mkt_raw), scale=intel.qty_scale)


def max_affordable_buy_qty_for_intel(
    *,
    intel: CityMarketIntel,
    good_id: str,
    max_qty: Quantity,
    available_balance: Money,
) -> Quantity:
    """依情報來源計算給定現金上限（含成交額與貿易稅）最多可買入數量。"""
    if max_qty.scale != intel.qty_scale:
        raise ValueError(
            f"max_qty scale {max_qty.scale} != intel qty_scale {intel.qty_scale}"
        )
    if available_balance.scale != intel.money_scale:
        raise ValueError(
            f"available_balance scale {available_balance.scale} != {intel.money_scale}"
        )
    cap_raw = min(max_qty.raw, intel.stock_of(good_id).raw)
    if cap_raw <= 0 or available_balance.raw <= 0:
        return Quantity.zero(intel.qty_scale)

    full_q = Quantity(raw=cap_raw, scale=intel.qty_scale)
    if intel.quote_buy_total(good_id, full_q)[2] <= available_balance:
        return full_q

    lo = 0
    hi = cap_raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        q = Quantity(raw=mid, scale=intel.qty_scale)
        if intel.quote_buy_total(good_id, q)[2] <= available_balance:
            lo = mid
        else:
            hi = mid - 1
    return Quantity(raw=lo, scale=intel.qty_scale)


@dataclass(frozen=True)
class _MarginalSpaceSegment:
    """單一貨物於貨艙佔位空間域 [x0, x1] 上的線性邊際淨利（貨幣 / 艙位）線段。"""

    good_id: str
    x0: Fraction
    x1: Fraction
    y0: Fraction
    y1: Fraction


def _continuous_price_from_knots(
    *,
    knots: tuple[tuple[Fraction, Fraction], ...],
    floor_price: Fraction,
    stock_qty: Fraction,
    daily_consumption: Fraction,
) -> Fraction:
    if daily_consumption == 0:
        return floor_price
    d = stock_qty / daily_consumption
    if d <= knots[0][0]:
        return knots[0][1]
    for idx in range(len(knots) - 1):
        xa, ya = knots[idx]
        xb, yb = knots[idx + 1]
        if xa <= d <= xb:
            if xb == xa:
                return ya
            return ya + (yb - ya) * (d - xa) / (xb - xa)
    return floor_price


def _combined_dest_price_at_frac(
    *,
    price_model: PriceModel,
    good_id: str,
    base_stock: Fraction,
    daily: Fraction,
    is_specialty: bool,
    orders: tuple[BuyOrderIntelEntry, ...],
    sold_qty: Fraction,
    qty_scale: int,
) -> Fraction:
    """估算在目的港（含收購單與市場曲線）累積賣出 sold_qty 後的邊際單位售價。"""
    if isinstance(price_model, FiveBandPriceModel):
        if not orders:
            return price_model.eval_continuous_price_at_stock(
                good_id,
                base_stock + sold_qty,
                daily,
                is_specialty=is_specialty,
            )
        segs, _, _ = _merge_buy_orders_with_market_frac(
            price_model=price_model,
            good_id=good_id,
            base_stock=base_stock,
            daily=daily,
            is_specialty=is_specialty,
            orders=orders,
            max_total_q=sold_qty + Fraction(1),
        )
        for q0, q1, p0, p1 in segs:
            if q0 <= sold_qty < q1:
                if q1 == q0 or p0 == p1:
                    return p0
                return p0 + (p1 - p0) * (sold_qty - q0) / (q1 - q0)
        return segs[-1][3]

    # 非 FiveBandPriceModel 保底：按訂單排序扣減後查價
    base_qty = Quantity.from_fraction_floor(base_stock, qty_scale)
    rem_frac = sold_qty
    for ord_entry in sorted(orders, key=lambda o: o.effective_unit_price, reverse=True):
        cur_px = price_model.price_at(
            good_id,
            base_qty + Quantity.from_fraction_floor(rem_frac, qty_scale),
            daily,
            is_specialty=is_specialty,
        )
        if ord_entry.effective_unit_price < cur_px:
            break
        o_q = ord_entry.remaining_qty.to_fraction()
        if rem_frac < o_q:
            return ord_entry.effective_unit_price
        rem_frac -= o_q
    return price_model.price_at(
        good_id,
        base_qty + Quantity.from_fraction_floor(rem_frac, qty_scale),
        daily,
        is_specialty=is_specialty,
    )


def build_good_marginal_segments(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    good_id: str,
    dest_stock_offset: Quantity | None,
    max_space_qty: Fraction,
    unit_space: Fraction,
) -> tuple[tuple[_MarginalSpaceSegment, ...], bool]:
    """利用五段折線轉折點（與港口臨時收購單階梯）解析求出邊際打平點 q* 與單貨邊際淨利線段。

    Returns:
        `(segments, was_quick_rejected)`
    """
    if unit_space.numerator <= 0:
        raise ValueError(f"unit_space must be > 0, got {unit_space}")

    stock_a = origin_intel.stock_of(good_id)
    if stock_a.raw <= 0 or max_space_qty.numerator <= 0:
        return ((), False)

    if dest_stock_offset is None:
        stock_b_eff = dest_intel.stock_of(good_id)
        p_b = dest_intel.current_price(good_id)
    else:
        stock_b_eff = dest_intel.stock_of(good_id) + dest_stock_offset
        p_b = dest_intel.current_price(good_id, stock_override=stock_b_eff)

    orders_b = dest_intel.buy_orders_of(good_id)

    # 減重機制 #2：2 次乘法快篩（扣稅後最高售價仍不具套利空間者直接跳過）
    p_a = origin_intel.current_price(good_id)
    p_b_top = p_b
    if orders_b and orders_b[0].effective_unit_price > p_b_top:
        p_b_top = orders_b[0].effective_unit_price
    k_a = origin_intel._k_buy  # noqa: SLF001
    k_b = dest_intel._k_sell  # noqa: SLF001
    if k_b.numerator <= 0 or p_b_top * k_b <= p_a * k_a:
        return ((), True)

    sa_frac = stock_a.to_fraction()
    q_cap = sa_frac if sa_frac <= max_space_qty else max_space_qty
    if q_cap.numerator <= 0:
        return ((), False)

    model_a = origin_intel.price_model
    model_b = dest_intel.price_model
    daily_a = origin_intel.consumption_of(good_id)
    daily_b = dest_intel.consumption_of(good_id)
    spec_a = origin_intel.is_specialty(good_id)
    spec_b = dest_intel.is_specialty(good_id)
    sb_frac = stock_b_eff.to_fraction()
    unit_is_one = unit_space.numerator == 1 and unit_space.denominator == 1

    # 減重機制 #3：分段線性折線轉折點解析求交點（僅當兩端皆為 FiveBandPriceModel）
    if origin_intel._is_five_band and dest_intel._is_five_band:  # noqa: SLF001
        assert isinstance(model_a, FiveBandPriceModel)
        assert isinstance(model_b, FiveBandPriceModel)
        knots_a = model_a.clamped_days_knots(good_id, is_specialty=spec_a)

        if not orders_b:
            knots_b = model_b.clamped_days_knots(good_id, is_specialty=spec_b)

            breakpoints: set[Fraction] = {_ZERO_FRACTION, q_cap}
            if daily_a.numerator > 0:
                for d_knot, _ in knots_a:
                    q_pt = sa_frac - d_knot * daily_a
                    if _ZERO_FRACTION < q_pt < q_cap:
                        breakpoints.add(q_pt)
            if daily_b.numerator > 0:
                for d_knot, _ in knots_b:
                    q_pt = d_knot * daily_b - sb_frac
                    if _ZERO_FRACTION < q_pt < q_cap:
                        breakpoints.add(q_pt)

            sorted_pts = sorted(breakpoints)
            segments: list[_MarginalSpaceSegment] = []

            qa = sorted_pts[0]
            if qa.numerator == 0:
                pa_curr = p_a
                pb_curr = p_b
            else:
                pa_curr = model_a.eval_continuous_price_at_stock(
                    good_id, sa_frac - qa, daily_a, is_specialty=spec_a
                )
                pb_curr = model_b.eval_continuous_price_at_stock(
                    good_id, sb_frac + qa, daily_b, is_specialty=spec_b
                )
            ma = k_b * pb_curr - k_a * pa_curr

            for idx in range(len(sorted_pts) - 1):
                if ma.numerator <= 0:
                    break
                qb = sorted_pts[idx + 1]
                pa_next = model_a.eval_continuous_price_at_stock(
                    good_id, sa_frac - qb, daily_a, is_specialty=spec_a
                )
                pb_next = model_b.eval_continuous_price_at_stock(
                    good_id, sb_frac + qb, daily_b, is_specialty=spec_b
                )
                mb = k_b * pb_next - k_a * pa_next

                if mb.numerator >= 0:
                    if unit_is_one:
                        segments.append(
                            _MarginalSpaceSegment(
                                good_id=good_id,
                                x0=qa,
                                x1=qb,
                                y0=ma,
                                y1=mb,
                            )
                        )
                    else:
                        segments.append(
                            _MarginalSpaceSegment(
                                good_id=good_id,
                                x0=qa * unit_space,
                                x1=qb * unit_space,
                                y0=ma / unit_space,
                                y1=mb / unit_space,
                            )
                        )
                    if mb.numerator == 0:
                        break
                    qa = qb
                    ma = mb
                else:
                    q_star = qa + (qb - qa) * ma / (ma - mb)
                    if q_star > qa:
                        if unit_is_one:
                            segments.append(
                                _MarginalSpaceSegment(
                                    good_id=good_id,
                                    x0=qa,
                                    x1=q_star,
                                    y0=ma,
                                    y1=_ZERO_FRACTION,
                                )
                            )
                        else:
                            segments.append(
                                _MarginalSpaceSegment(
                                    good_id=good_id,
                                    x0=qa * unit_space,
                                    x1=q_star * unit_space,
                                    y0=ma / unit_space,
                                    y1=_ZERO_FRACTION,
                                )
                            )
                    break
            return (tuple(segments), False)

        # 含港口臨時收購單：逐段走過收購單與五段開放市場的合併線段，並以來源端轉折點細分
        dest_segs, _, _ = _merge_buy_orders_with_market_frac(
            price_model=model_b,
            good_id=good_id,
            base_stock=sb_frac,
            daily=daily_b,
            is_specialty=spec_b,
            orders=orders_b,
            max_total_q=q_cap,
        )
        a_pts: list[Fraction] = []
        if daily_a.numerator > 0:
            a_pts = sorted(
                {
                    q_pt
                    for d_knot, _ in knots_a
                    if _ZERO_FRACTION < (q_pt := sa_frac - d_knot * daily_a) < q_cap
                }
            )

        segments = []
        for bq0, bq1, bp0, bp1 in dest_segs:
            if bq1 <= bq0:
                continue
            sub_pts = [bq0]
            for qp in a_pts:
                if bq0 < qp < bq1:
                    sub_pts.append(qp)
            sub_pts.append(bq1)

            b_span = bq1 - bq0
            flat_bp = bp0 == bp1
            for idx in range(len(sub_pts) - 1):
                qa = sub_pts[idx]
                qb = sub_pts[idx + 1]
                pa_qa = model_a.eval_continuous_price_at_stock(
                    good_id, sa_frac - qa, daily_a, is_specialty=spec_a
                )
                pb_qa = bp0 if flat_bp else bp0 + (bp1 - bp0) * (qa - bq0) / b_span
                ma = k_b * pb_qa - k_a * pa_qa
                if ma.numerator <= 0:
                    return (tuple(segments), False)

                pa_qb = model_a.eval_continuous_price_at_stock(
                    good_id, sa_frac - qb, daily_a, is_specialty=spec_a
                )
                pb_qb = bp0 if flat_bp else bp0 + (bp1 - bp0) * (qb - bq0) / b_span
                mb = k_b * pb_qb - k_a * pa_qb

                if mb.numerator >= 0:
                    if unit_is_one:
                        segments.append(
                            _MarginalSpaceSegment(
                                good_id=good_id,
                                x0=qa,
                                x1=qb,
                                y0=ma,
                                y1=mb,
                            )
                        )
                    else:
                        segments.append(
                            _MarginalSpaceSegment(
                                good_id=good_id,
                                x0=qa * unit_space,
                                x1=qb * unit_space,
                                y0=ma / unit_space,
                                y1=mb / unit_space,
                            )
                        )
                    if mb.numerator == 0:
                        return (tuple(segments), False)
                else:
                    q_star = qa + (qb - qa) * ma / (ma - mb)
                    if q_star > qa:
                        if unit_is_one:
                            segments.append(
                                _MarginalSpaceSegment(
                                    good_id=good_id,
                                    x0=qa,
                                    x1=q_star,
                                    y0=ma,
                                    y1=_ZERO_FRACTION,
                                )
                            )
                        else:
                            segments.append(
                                _MarginalSpaceSegment(
                                    good_id=good_id,
                                    x0=qa * unit_space,
                                    x1=q_star * unit_space,
                                    y0=ma / unit_space,
                                    y1=_ZERO_FRACTION,
                                )
                            )
                    return (tuple(segments), False)
        return (tuple(segments), False)

    # 非五段折線之可抽換模型保底：二分搜尋最大正邊際數量 q*
    qty_scale = origin_intel.qty_scale
    cap_raw = min(
        stock_a.raw,
        _floor_fraction_to_int(max_space_qty * Fraction(qty_scale, 1)),
    )
    if cap_raw <= 0:
        return ((), False)

    def _marginal_at_raw(q_raw: int) -> Fraction:
        dq = Quantity(raw=q_raw, scale=qty_scale)
        p_buy = model_a.price_at(
            good_id, stock_a - dq, daily_a, is_specialty=spec_a
        )
        if not orders_b:
            p_sell = model_b.price_at(
                good_id, stock_b_eff + dq, daily_b, is_specialty=spec_b
            )
        else:
            p_sell = _combined_dest_price_at_frac(
                price_model=model_b,
                good_id=good_id,
                base_stock=sb_frac,
                daily=daily_b,
                is_specialty=spec_b,
                orders=orders_b,
                sold_qty=dq.to_fraction(),
                qty_scale=qty_scale,
            )
        return k_b * p_sell - k_a * p_buy

    m0 = _marginal_at_raw(0)
    if m0 <= 0:
        return ((), False)
    lo = 0
    hi = cap_raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if _marginal_at_raw(mid) > 0:
            lo = mid
        else:
            hi = mid - 1
    if lo <= 0:
        return ((), False)
    q_star_q = Quantity(raw=lo, scale=qty_scale)
    m_end = max(Fraction(0), _marginal_at_raw(lo))
    return (
        (
            _MarginalSpaceSegment(
                good_id=good_id,
                x0=Fraction(0),
                x1=q_star_q.to_fraction() * unit_space,
                y0=m0 / unit_space,
                y1=m_end / unit_space,
            ),
        ),
        False,
    )


@dataclass(frozen=True)
class PlannedTradeRoute:
    """單條 A -> B 航線之完整混裝採購方案與每小時預期淨利評分。"""

    origin_port_id: str
    destination_port_id: str
    travel_ticks: int
    buy_quantities: tuple[tuple[str, Quantity], ...]
    expected_new_buy_cost: Money
    expected_new_profit: Money
    expected_leftover_gain: Money
    expected_net_profit: Money
    score_per_tick: Fraction
    qualifies: bool
    quick_rejects: int
    dest_leftover_sold: tuple[tuple[str, Quantity], ...] = ()
    expected_leftover_sell_net_raw: int = 0
    expected_lighterage_fee: Money | None = None
    expected_lighterage_extra_ticks: int = 0


def _waterfill_space_trajectory(
    *,
    good_ids: tuple[str, ...],
    segments_by_good: Mapping[str, tuple[_MarginalSpaceSegment, ...]],
    remaining_cargo_space: Fraction,
) -> tuple[dict[str, Fraction], tuple[dict[str, Fraction], ...]]:
    """沿每格邊際淨利由高至低做精確水平線掃描（Water-Filling），並記錄單調軌跡節點。"""
    alloc: dict[str, Fraction] = {gid: _ZERO_FRACTION for gid in good_ids}
    snapshots: list[dict[str, Fraction]] = [dict(alloc)]
    if remaining_cargo_space.numerator <= 0 or not segments_by_good:
        return (alloc, tuple(snapshots))

    heights_set: set[Fraction] = set()
    horiz_by_y: dict[Fraction, list[tuple[str, Fraction, Fraction]]] = {}
    sloping_by_good: list[tuple[str, list[tuple[Fraction, Fraction, Fraction]], bool]] = []
    for gid in good_ids:
        segs = segments_by_good.get(gid)
        if not segs:
            continue
        slopes_g: list[tuple[Fraction, Fraction, Fraction]] = []
        is_mono = True
        prev_y1: Fraction | None = None
        for seg in segs:
            y0 = seg.y0
            y1 = seg.y1
            heights_set.add(y0)
            heights_set.add(y1)
            if y0 == y1:
                horiz_by_y.setdefault(y0, []).append((gid, seg.x0, seg.x1))
            elif y0 > y1:
                if prev_y1 is not None and y0 > prev_y1:
                    is_mono = False
                prev_y1 = y1
                slope = (seg.x1 - seg.x0) / (y0 - y1)
                slopes_g.append((y0, y1, slope))
        if slopes_g:
            sloping_by_good.append((gid, slopes_g, is_mono))

    if not heights_set:
        return (alloc, tuple(snapshots))

    heights = sorted(heights_set, reverse=True)
    n_heights = len(heights)
    rem = remaining_cargo_space
    ptrs = [0] * len(sloping_by_good)

    for idx, level_y in enumerate(heights):
        if rem.numerator <= 0:
            break

        # 1. 在水平高度 level_y 上的等高度段依 good_id 確定性優先填滿
        horiz_list = horiz_by_y.get(level_y)
        if horiz_list is not None:
            for gid, sx0, sx1 in horiz_list:
                if rem.numerator <= 0:
                    break
                cur_x = alloc[gid]
                if cur_x <= sx1:
                    start_x = cur_x if cur_x >= sx0 else sx0
                    diff_x = sx1 - start_x
                    step = diff_x if diff_x <= rem else rem
                    if step.numerator > 0:
                        alloc[gid] = start_x + step
                        rem -= step
                        snapshots.append(dict(alloc))

        if rem.numerator <= 0 or idx == n_heights - 1:
            break

        next_y = heights[idx + 1]
        delta_y = level_y - next_y
        if delta_y.numerator <= 0:
            continue

        # 2. 在嚴格下降高度區間 [next_y, level_y] 內按各貨斜率同步推進
        active_slopes: list[tuple[str, Fraction]] = []
        total_slope = _ZERO_FRACTION
        for s_idx, (gid, slopes_g, is_mono) in enumerate(sloping_by_good):
            n_sg = len(slopes_g)
            if is_mono:
                p = ptrs[s_idx]
                while p < n_sg and slopes_g[p][1] >= level_y:
                    p += 1
                ptrs[s_idx] = p
                while p < n_sg:
                    sy0, sy1, sl = slopes_g[p]
                    if sy0 < level_y:
                        break
                    if sy1 <= next_y:
                        if sl.numerator > 0:
                            active_slopes.append((gid, sl))
                            total_slope += sl
                        break
                    p += 1
            else:
                for sy0, sy1, sl in slopes_g:
                    if sy0 >= level_y and sy1 <= next_y:
                        if sl.numerator > 0:
                            active_slopes.append((gid, sl))
                            total_slope += sl
                        break

        if total_slope.numerator <= 0:
            continue

        needed_space = delta_y * total_slope
        if needed_space <= rem:
            for gid, slope in active_slopes:
                alloc[gid] += delta_y * slope
            rem -= needed_space
            snapshots.append(dict(alloc))
        else:
            actual_dy = rem / total_slope
            for gid, slope in active_slopes:
                alloc[gid] += actual_dy * slope
            rem = _ZERO_FRACTION
            snapshots.append(dict(alloc))
            break

    return (alloc, tuple(snapshots))


def _alloc_to_quantities(
    *,
    good_ids: tuple[str, ...],
    alloc_space: Mapping[str, Fraction],
    unit_spaces: Mapping[str, Fraction],
    qty_scale: int,
) -> dict[str, Quantity]:
    qtys: dict[str, Quantity] = {}
    for gid in good_ids:
        sp = alloc_space.get(gid)
        if sp is not None and sp.numerator > 0:
            u_sp = unit_spaces[gid]
            whole_units = (sp.numerator * u_sp.denominator) // (
                sp.denominator * u_sp.numerator
            )
            if whole_units > 0:
                qtys[gid] = Quantity._from_trusted_raw(  # noqa: SLF001
                    whole_units * qty_scale, qty_scale
                )
    return qtys


def _total_buy_cost_raw(
    origin_intel: CityMarketIntel, qtys: Mapping[str, Quantity]
) -> int:
    total = 0
    for gid, qty in qtys.items():
        if qty.raw > 0:
            total += origin_intel.quote_buy_total(gid, qty)[2].raw
    return total


def _current_good_marginal_per_space(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    good_id: str,
    planned_qty: Quantity,
    dest_stock_offset: Quantity | None,
    unit_space: Fraction,
) -> Fraction:
    if planned_qty.raw == 0:
        p_a = origin_intel.current_price(good_id)
    else:
        stock_a = origin_intel.stock_of(good_id) - planned_qty
        p_a = origin_intel.current_price(good_id, stock_override=stock_a)
    base_b = dest_intel.stock_of(good_id)
    if dest_stock_offset is not None:
        base_b = base_b + dest_stock_offset
    orders_b = dest_intel.buy_orders_of(good_id)
    if not orders_b:
        if planned_qty.raw == 0 and dest_stock_offset is None:
            p_b = dest_intel.current_price(good_id)
        else:
            p_b = dest_intel.current_price(good_id, stock_override=base_b + planned_qty)
    else:
        p_b = _combined_dest_price_at_frac(
            price_model=dest_intel.price_model,
            good_id=good_id,
            base_stock=base_b.to_fraction(),
            daily=dest_intel.consumption_of(good_id),
            is_specialty=dest_intel.is_specialty(good_id),
            orders=orders_b,
            sold_qty=planned_qty.to_fraction(),
            qty_scale=dest_intel.qty_scale,
        )
    k_a = origin_intel._k_buy  # noqa: SLF001
    k_b = dest_intel._k_sell  # noqa: SLF001
    return (k_b * p_b - k_a * p_a) / unit_space


def plan_trade_route(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    travel_ticks: int,
    remaining_cargo_space: Fraction,
    available_cash: Money,
    unlimited_cash: bool,
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
    leftover_goods: Mapping[str, tuple[Quantity, Fraction, CargoLotAge]] | None,
    config: TraderAIConfig,
    port_min_stay_ticks: int = 0,
    ticks_per_day: int = 24,
    projection_ticks: int | None = None,
    dest_lighterage_extra_ticks: int = 0,
    dest_lighterage_fee_raw: int = 0,
    max_goods_per_dispatch: int = 0,
) -> PlannedTradeRoute:
    """規劃單條 A -> B 航線之最佳混裝載貨方案與評分（§7.3 / §7.6 / §8.1）。"""
    if travel_ticks < 1:
        raise ValueError(f"travel_ticks must be >= 1, got {travel_ticks}")
    if port_min_stay_ticks < 0:
        raise ValueError(f"port_min_stay_ticks must be >= 0, got {port_min_stay_ticks}")
    if ticks_per_day < 1:
        raise ValueError(f"ticks_per_day must be >= 1, got {ticks_per_day}")
    if projection_ticks is not None and projection_ticks < 0:
        raise ValueError(f"projection_ticks must be >= 0, got {projection_ticks}")
    if dest_lighterage_extra_ticks < 0:
        raise ValueError(
            f"dest_lighterage_extra_ticks must be >= 0, got {dest_lighterage_extra_ticks}"
        )
    if dest_lighterage_fee_raw < 0:
        raise ValueError(
            f"dest_lighterage_fee_raw must be >= 0, got {dest_lighterage_fee_raw}"
        )
    qty_scale = origin_intel.qty_scale
    money_scale = origin_intel.money_scale
    zero_money = origin_intel._zero_money  # noqa: SLF001

    if config.voyage_consumption_projection_ratio.numerator > 0:
        proj_t = travel_ticks if projection_ticks is None else projection_ticks
        dest_intel = _project_dest_intel_for_voyage(
            dest_intel,
            voyage_ticks=proj_t,
            ticks_per_day=ticks_per_day,
            projection_ratio=config.voyage_consumption_projection_ratio,
        )

    # Step A：評估船上既有剩貨帶往候選港 B 相較原地處分之淨增值
    leftover_gain_raw = 0
    leftover_base_raw = 0
    leftover_sell_net_raw = 0
    dest_stock_offsets: dict[str, Quantity] = {}

    if leftover_goods:
        tau_dest = dest_intel.trade_tax_rate
        k_sell_dest = dest_intel._k_sell  # noqa: SLF001
        for gid in sorted(leftover_goods.keys()):
            qty_l, avg_cost, age = leftover_goods[gid]
            if qty_l.raw <= 0:
                continue
            next_hops = age.hops_held + 1
            discount = Fraction(max(0, next_hops - 1), 1) * config.hop_discount_step
            floor_ratio = max(
                config.min_discount_floor_ratio, Fraction(1, 1) - discount
            )
            min_net_price = avg_cost * floor_ratio
            if tau_dest >= Fraction(1, 1) or k_sell_dest.numerator <= 0:
                continue
            min_mkt_price = min_net_price / k_sell_dest
            q_sell = max_sell_qty_for_intel(
                intel=dest_intel,
                good_id=gid,
                min_marginal_price=min_mkt_price,
                max_qty=qty_l,
            )
            if q_sell.raw <= 0:
                continue
            dest_net = dest_intel.quote_sell_net(gid, q_sell)[2]
            if dest_net.to_fraction() < q_sell.to_fraction() * min_net_price:
                continue
            orig_net = origin_intel.quote_sell_net(gid, q_sell)[2]
            if dest_net.raw > orig_net.raw:
                leftover_gain_raw += dest_net.raw - orig_net.raw
                leftover_base_raw += orig_net.raw
                leftover_sell_net_raw += dest_net.raw
                dest_stock_offsets[gid] = q_sell

    dest_intel_for_new = (
        dest_intel.with_consumed_self_sale(dest_stock_offsets)
        if dest_stock_offsets
        else dest_intel
    )

    quick_rejects = 0
    chosen_qtys: dict[str, Quantity] = {}
    used_fast_int_alloc = (
        bool(getattr(config, "perf_enabled", False))
        and bool(getattr(config, "perf_enable_fast_candidate_pruning", False))
        and remaining_cargo_space.numerator > 0
        and (unlimited_cash or available_cash.raw > 0)
    )
    if used_fast_int_alloc:
        rem_sp_micro = _bf_floor_mul_int(remaining_cargo_space, SCREEN_SPACE_SCALE)
        def_sp_micro = _bf_floor_mul_int(default_good_cargo_space, SCREEN_SPACE_SCALE)
        pg_micro: dict[str, int] = {}
        if per_good_spaces is not None:
            for pg_k, pg_v in per_good_spaces.items():
                pg_micro[pg_k] = _bf_floor_mul_int(pg_v, SCREEN_SPACE_SCALE)
        est_map, quick_rejects = _fast_alloc_int_direct_py(
            origin_intel,
            dest_intel_for_new,
            rem_sp_micro,
            available_cash.raw,
            unlimited_cash,
            pg_micro,
            def_sp_micro,
            max_goods_per_dispatch=max_goods_per_dispatch,
        )
        raw_qtys = {g: q for g, q in est_map.items() if q > 0}
        if not unlimited_cash and raw_qtys:
            fq_keys = sorted(raw_qtys.keys())
            tot_c_chk = 0
            c_by_g: dict[str, int] = {}
            for fg in fq_keys:
                q_fg = raw_qtys[fg]
                cfg_raw = origin_intel.quote_buy_total(fg, Quantity._from_trusted_raw(q_fg, qty_scale))[2].raw  # noqa: SLF001
                c_by_g[fg] = cfg_raw
                tot_c_chk += cfg_raw
            if tot_c_chk > available_cash.raw:
                for fg in fq_keys:
                    if tot_c_chk <= available_cash.raw:
                        break
                    cur_q_fg = raw_qtys[fg]
                    old_cg = c_by_g[fg]
                    excess = tot_c_chk - available_cash.raw
                    lo_fg = 0
                    hi_fg = cur_q_fg - 1
                    keep_fg = 0
                    keep_cg = 0
                    target_cg = max(0, old_cg - excess)
                    while lo_fg <= hi_fg:
                        mid_fg = lo_fg + ((hi_fg - lo_fg) >> 1)
                        if mid_fg == 0:
                            keep_fg = 0
                            keep_cg = 0
                            lo_fg = 1
                            continue
                        m_c = origin_intel.quote_buy_total(fg, Quantity._from_trusted_raw(mid_fg, qty_scale))[2].raw  # noqa: SLF001
                        if m_c <= target_cg:
                            keep_fg = mid_fg
                            keep_cg = m_c
                            lo_fg = mid_fg + 1
                        else:
                            hi_fg = mid_fg - 1
                    tot_c_chk = tot_c_chk - old_cg + keep_cg
                    if keep_fg > 0:
                        raw_qtys[fg] = keep_fg
                    else:
                        raw_qtys.pop(fg, None)
        chosen_qtys = {
            g: Quantity._from_trusted_raw(q, qty_scale)  # noqa: SLF001
            for g, q in raw_qtys.items()
        }
    else:
        # Step B：蒐集各貨從 A -> B 之邊際淨利線段（含 2 次乘法快篩與折點解析）
        candidate_goods = origin_intel.list_tradable_goods()
        segments_by_good: dict[str, tuple[_MarginalSpaceSegment, ...]] = {}
        unit_spaces: dict[str, Fraction] = {}

        if remaining_cargo_space.numerator > 0:
            for gid in candidate_goods:
                unit_sp = (
                    per_good_spaces.get(gid, default_good_cargo_space)
                    if per_good_spaces is not None
                    else default_good_cargo_space
                )
                max_qty_for_space = (
                    remaining_cargo_space
                    if (unit_sp.numerator == 1 and unit_sp.denominator == 1)
                    else (remaining_cargo_space / unit_sp)
                )
                segs, rejected = build_good_marginal_segments(
                    origin_intel=origin_intel,
                    dest_intel=dest_intel_for_new,
                    good_id=gid,
                    dest_stock_offset=None,
                    max_space_qty=max_qty_for_space,
                    unit_space=unit_sp,
                )
                if rejected:
                    quick_rejects += 1
                elif segs:
                    segments_by_good[gid] = segs
                    unit_spaces[gid] = unit_sp

        # Step C：純艙位限制下之精確水平線掃描混裝
        _filter_top_goods_exact(segments_by_good, unit_spaces, max_goods_per_dispatch)
        active_goods = tuple(sorted(segments_by_good.keys()))
        alloc_space, snapshots = _waterfill_space_trajectory(
            good_ids=active_goods,
            segments_by_good=segments_by_good,
            remaining_cargo_space=remaining_cargo_space,
        )
        chosen_qtys = _alloc_to_quantities(
            good_ids=active_goods,
            alloc_space=alloc_space,
            unit_spaces=unit_spaces,
            qty_scale=qty_scale,
        )

    # Step D：若不允許透支買貨，依現金上限沿最優邊際路徑精確縮放並分配餘額
    if not used_fast_int_alloc and not unlimited_cash and chosen_qtys:
        if available_cash.raw <= 0:
            chosen_qtys = {}
        else:
            full_cost_raw = _total_buy_cost_raw(origin_intel, chosen_qtys)
            if full_cost_raw > available_cash.raw:
                cross_idx = len(snapshots) - 1
                prev_qtys: dict[str, Quantity] = {}
                for snap_idx in range(len(snapshots) - 1):
                    qtys_next = _alloc_to_quantities(
                        good_ids=active_goods,
                        alloc_space=snapshots[snap_idx + 1],
                        unit_spaces=unit_spaces,
                        qty_scale=qty_scale,
                    )
                    cost_next = _total_buy_cost_raw(origin_intel, qtys_next)
                    if cost_next > available_cash.raw:
                        cross_idx = snap_idx
                        break
                    prev_qtys = qtys_next

                snap_lo = snapshots[cross_idx]
                snap_hi = snapshots[cross_idx + 1]
                step_max = 1
                for gid in active_goods:
                    diff_sp = snap_hi.get(gid, _ZERO_FRACTION) - snap_lo.get(
                        gid, _ZERO_FRACTION
                    )
                    if diff_sp.numerator > 0:
                        u_sp = unit_spaces[gid]
                        s_num = diff_sp.numerator * u_sp.denominator * qty_scale
                        s_den = diff_sp.denominator * u_sp.numerator
                        step_max += (s_num + s_den - 1) // s_den

                best_qtys = prev_qtys
                lo = 0
                hi = step_max
                while lo <= hi:
                    mid = (lo + hi) // 2
                    t = Fraction(mid, step_max)
                    interp: dict[str, Fraction] = {}
                    for gid in active_goods:
                        s0 = snap_lo.get(gid, _ZERO_FRACTION)
                        s1 = snap_hi.get(gid, _ZERO_FRACTION)
                        interp[gid] = s0 + (s1 - s0) * t
                    cand_qtys = _alloc_to_quantities(
                        good_ids=active_goods,
                        alloc_space=interp,
                        unit_spaces=unit_spaces,
                        qty_scale=qty_scale,
                    )
                    if _total_buy_cost_raw(origin_intel, cand_qtys) <= available_cash.raw:
                        best_qtys = cand_qtys
                        lo = mid + 1
                    else:
                        hi = mid - 1

                # 餘下零頭現金與空艙依當前最高邊際淨利再補一次可負擔數量
                chosen_qtys = dict(best_qtys)
                used_cost_raw = _total_buy_cost_raw(origin_intel, chosen_qtys)
                rem_cash_raw = max(0, available_cash.raw - used_cost_raw)
                used_sp = sum(
                    (
                        chosen_qtys[g].to_fraction() * unit_spaces[g]
                        for g in chosen_qtys
                    ),
                    _ZERO_FRACTION,
                )
                rem_sp = max(_ZERO_FRACTION, remaining_cargo_space - used_sp)

                if rem_cash_raw > 0 and rem_sp.numerator > 0:
                    zero_q = origin_intel._zero_qty  # noqa: SLF001
                    ranked: list[tuple[Fraction, str]] = []
                    for gid in active_goods:
                        segs = segments_by_good[gid]
                        u_sp = unit_spaces[gid]
                        x1 = segs[-1].x1
                        seg_max_raw = (
                            (x1.numerator * u_sp.denominator * qty_scale)
                            // (x1.denominator * u_sp.numerator)
                            if x1.numerator > 0
                            else 0
                        )
                        cur_q_obj = chosen_qtys.get(gid, zero_q)
                        cur_raw = cur_q_obj.raw
                        if cur_raw >= seg_max_raw:
                            continue
                        marg = _current_good_marginal_per_space(
                            origin_intel=origin_intel,
                            dest_intel=dest_intel_for_new,
                            good_id=gid,
                            planned_qty=cur_q_obj,
                            dest_stock_offset=None,
                            unit_space=u_sp,
                        )
                        if marg.numerator > 0:
                            ranked.append((-marg, gid))
                    ranked.sort()

                    for _, gid in ranked:
                        if rem_cash_raw <= 0 or rem_sp.numerator <= 0:
                            break
                        segs = segments_by_good[gid]
                        u_sp = unit_spaces[gid]
                        x1 = segs[-1].x1
                        seg_max_raw = (
                            (x1.numerator * u_sp.denominator * qty_scale)
                            // (x1.denominator * u_sp.numerator)
                            if x1.numerator > 0
                            else 0
                        )
                        prev_q = chosen_qtys.get(gid, zero_q)
                        cur_raw = prev_q.raw
                        space_cap_raw = (
                            (rem_sp.numerator * u_sp.denominator * qty_scale)
                            // (rem_sp.denominator * u_sp.numerator)
                            if rem_sp.numerator > 0
                            else 0
                        )
                        extra_cap_raw = min(seg_max_raw - cur_raw, space_cap_raw)
                        if extra_cap_raw <= 0:
                            continue
                        prev_buy = (
                            origin_intel.quote_buy_total(gid, prev_q)[2].raw
                            if cur_raw > 0
                            else 0
                        )
                        # 二分搜尋 (cur_raw, cur_raw + extra_cap_raw] 內增加支出 <= rem_cash_raw 且增量盈利之最大數量
                        max_total_raw = min(
                            origin_intel.stock_of(gid).raw, cur_raw + extra_cap_raw
                        )
                        if max_total_raw <= cur_raw:
                            continue
                        b_lo = cur_raw
                        b_hi = max_total_raw
                        while b_lo < b_hi:
                            b_mid = (b_lo + b_hi + 1) // 2
                            cand_q = Quantity._from_trusted_raw(b_mid, qty_scale)  # noqa: SLF001
                            cand_buy = origin_intel.quote_buy_total(gid, cand_q)[2].raw
                            if cand_buy - prev_buy <= rem_cash_raw:
                                b_lo = b_mid
                            else:
                                b_hi = b_mid - 1
                        b_lo = (b_lo // qty_scale) * qty_scale
                        if b_lo > cur_raw:
                            new_q = Quantity._from_trusted_raw(b_lo, qty_scale)  # noqa: SLF001
                            new_buy = origin_intel.quote_buy_total(gid, new_q)[2].raw
                            new_sell = dest_intel_for_new.quote_sell_net(
                                gid, new_q
                            )[2].raw
                            old_sell = (
                                dest_intel_for_new.quote_sell_net(gid, prev_q)[2].raw
                                if cur_raw > 0
                                else 0
                            )
                            if (new_sell - new_buy) > (old_sell - prev_buy):
                                added_raw = b_lo - cur_raw
                                added_sp = Quantity._from_trusted_raw(  # noqa: SLF001
                                    added_raw, qty_scale
                                ).to_fraction() * u_sp
                                rem_cash_raw -= new_buy - prev_buy
                                rem_sp = max(_ZERO_FRACTION, rem_sp - added_sp)
                                chosen_qtys[gid] = new_q

    # Step E：逐項精確雙端積分驗證真實淨利與出航門檻檢查
    verified_buys: list[tuple[str, Quantity]] = []
    new_buy_cost_raw = 0
    new_profit_raw = 0

    for gid in sorted(chosen_qtys.keys()):
        qty = chosen_qtys[gid]
        if qty.raw <= 0:
            continue
        buy_total = origin_intel.quote_buy_total(gid, qty)[2]
        sell_net = dest_intel_for_new.quote_sell_net(gid, qty)[2]
        good_profit_raw = sell_net.raw - buy_total.raw
        if good_profit_raw > 0:
            verified_buys.append((gid, qty))
            new_buy_cost_raw += buy_total.raw
            new_profit_raw += good_profit_raw

    total_net_gain_raw = new_profit_raw + leftover_gain_raw
    total_capital_base_raw = new_buy_cost_raw + leftover_base_raw

    new_buy_cost_money = Money._from_trusted_raw(new_buy_cost_raw, money_scale)  # noqa: SLF001
    new_profit_money = Money._from_trusted_raw(new_profit_raw, money_scale)  # noqa: SLF001
    leftover_gain_money = Money._from_trusted_raw(leftover_gain_raw, money_scale)  # noqa: SLF001
    total_net_gain_money = Money._from_trusted_raw(total_net_gain_raw, money_scale)  # noqa: SLF001

    effective_net_gain_raw = total_net_gain_raw - max(0, dest_lighterage_fee_raw)
    effective_net_gain_money = Money._from_trusted_raw(effective_net_gain_raw, money_scale)  # noqa: SLF001
    roi_ok = (
        total_capital_base_raw == 0
        or effective_net_gain_money.to_fraction()
        >= Money._from_trusted_raw(total_capital_base_raw, money_scale).to_fraction()  # noqa: SLF001
        * config.min_dispatch_roi
    )
    qualifies = (
        effective_net_gain_raw > 0
        and effective_net_gain_money.to_fraction() >= config.min_dispatch_profit
        and roi_ok
    )
    extra_stay_lt = max(0, dest_lighterage_extra_ticks)
    score_denom = (
        travel_ticks + port_min_stay_ticks + extra_stay_lt
        if config.include_port_stay_in_score
        else travel_ticks + extra_stay_lt
    )
    score = (
        effective_net_gain_money.to_fraction() / Fraction(score_denom, 1)
        if qualifies
        else _ZERO_FRACTION
    )
    if qualifies and verified_buys:
        one_frac = Fraction(1, 1)
        route_prio_mult = one_frac
        ord_mult_cfg = config.shipbuilding_ordnance_urgent_priority_mult
        glut_mult_cfg = config.band4_glut_export_priority_mult
        if ord_mult_cfg > one_frac:
            for gid, _ in verified_buys:
                if gid in SHIPBUILDING_ORDNANCE_GOOD_IDS:
                    dest_orders = dest_intel_for_new.buy_orders_of(gid)
                    if any(
                        getattr(e, "purpose", "") == "shipbuilding" for e in dest_orders
                    ):
                        if ord_mult_cfg > route_prio_mult:
                            route_prio_mult = ord_mult_cfg
                        break
        if glut_mult_cfg > one_frac and glut_mult_cfg > route_prio_mult:
            for gid, _ in verified_buys:
                orig_band = origin_intel.price_model.band_at(
                    gid,
                    origin_intel.stock_of(gid),
                    origin_intel.consumption_of(gid),
                    is_specialty=origin_intel.is_specialty(gid),
                )
                if orig_band is PriceBand.BAND_4_GLUT:
                    route_prio_mult = glut_mult_cfg
                    break
        if route_prio_mult > one_frac:
            score *= route_prio_mult
    lighterage_fee_money = Money._from_trusted_raw(  # noqa: SLF001
        max(0, dest_lighterage_fee_raw), money_scale
    )

    return PlannedTradeRoute(
        origin_port_id=origin_intel.city_id,
        destination_port_id=dest_intel.city_id,
        travel_ticks=travel_ticks,
        buy_quantities=tuple(verified_buys),
        expected_new_buy_cost=new_buy_cost_money,
        expected_new_profit=new_profit_money,
        expected_leftover_gain=leftover_gain_money,
        expected_net_profit=total_net_gain_money,
        score_per_tick=(
            score if effective_net_gain_raw > 0 else zero_money.to_fraction()
        ),
        qualifies=qualifies,
        quick_rejects=quick_rejects,
        dest_leftover_sold=tuple(sorted(dest_stock_offsets.items())),
        expected_leftover_sell_net_raw=leftover_sell_net_raw,
        expected_lighterage_fee=lighterage_fee_money,
        expected_lighterage_extra_ticks=extra_stay_lt,
    )


def _eval_float_knots(
    fk: tuple[tuple[float, float], ...],
    daily: float,
    stock_qty: float,
) -> float:
    if daily <= 0.0:
        return fk[-1][1]
    d = stock_qty / daily
    if d <= fk[0][0]:
        return fk[0][1]
    for idx in range(len(fk) - 1):
        xa, ya = fk[idx]
        xb, yb = fk[idx + 1]
        if xa <= d <= xb:
            return ya if xb == xa else ya + (yb - ya) * (d - xa) / (xb - xa)
    return fk[-1][1]


def _eval_float_price_at(
    intel: CityMarketIntel,
    good_id: str,
    stock_qty: float,
) -> float:
    if intel._is_five_band:  # noqa: SLF001
        model = intel.price_model
        assert isinstance(model, FiveBandPriceModel)
        fk = model.clamped_days_knots_float(
            good_id, is_specialty=intel.is_specialty(good_id)
        )
        return _eval_float_knots(fk, intel.consumption_float(good_id), stock_qty)
    q = Quantity(
        raw=max(0, round(stock_qty * intel.qty_scale)), scale=intel.qty_scale
    )
    return float(intel.current_price(good_id, stock_override=q))


def _integrate_float_segments(
    segs: tuple[tuple[float, float, float, float, float, float], ...],
    daily: float,
    q_lo: float,
    q_hi: float,
) -> float:
    if q_hi <= q_lo or not segs:
        return 0.0
    if daily <= 0.0:
        return segs[-1][3] * (q_hi - q_lo)
    d_lo = q_lo / daily
    d_hi = q_hi / daily
    area = 0.0
    half = 0.5
    for xa, xb, ya, _yb, slope, full_area in segs:
        if xb <= d_lo:
            continue
        if xa >= d_hi:
            break
        if d_lo <= xa and xb <= d_hi:
            if xb > xa:
                area += full_area
        else:
            sl = xa if xa > d_lo else d_lo
            sr = xb if xb < d_hi else d_hi
            if sr > sl:
                if xb == xa:
                    area += ya * (sr - sl)
                else:
                    pl = ya + slope * (sl - xa)
                    pr = ya + slope * (sr - xa)
                    area += (pl + pr) * half * (sr - sl)
    last_x = segs[-1][1]
    if d_hi > last_x:
        tail_l = last_x if last_x > d_lo else d_lo
        area += segs[-1][3] * (d_hi - tail_l)
    return area * daily


def _integrate_float_price(
    intel: CityMarketIntel,
    good_id: str,
    q_lo: float,
    q_hi: float,
) -> float:
    if q_hi <= q_lo:
        return 0.0
    if intel._is_five_band:  # noqa: SLF001
        model = intel.price_model
        assert isinstance(model, FiveBandPriceModel)
        spec = intel.is_specialty(good_id)
        segs = model.clamped_float_segments(good_id, is_specialty=spec)
        if segs:
            return _integrate_float_segments(
                segs, intel.consumption_float(good_id), q_lo, q_hi
            )
        fk = model.clamped_days_knots_float(good_id, is_specialty=spec)
        return fk[-1][1] * (q_hi - q_lo)

    q0 = Quantity(raw=max(0, round(q_lo * intel.qty_scale)), scale=intel.qty_scale)
    q1 = Quantity(raw=max(0, round(q_hi * intel.qty_scale)), scale=intel.qty_scale)
    return float(
        intel.price_model.trade_value(
            good_id,
            q0,
            q1,
            intel.consumption_of(good_id),
            is_specialty=intel.is_specialty(good_id),
        )
    )


def _five_band_market_sell_pieces_float(
    fk: tuple[tuple[float, float], ...],
    base_stock: float,
    daily: float,
) -> list[tuple[float | None, float, float]]:
    floor_px = fk[-1][1]
    if daily <= 0.0:
        return [(None, floor_px, floor_px)]
    d_start = base_stock / daily
    pieces: list[tuple[float | None, float, float]] = []
    for idx in range(len(fk) - 1):
        xa, ya = fk[idx]
        xb, yb = fk[idx + 1]
        if xb <= d_start:
            continue
        left_d = xa if d_start <= xa else d_start
        left_p = (
            ya
            if left_d == xa or xb == xa
            else ya + (yb - ya) * (left_d - xa) / (xb - xa)
        )
        dx = (xb - left_d) * daily
        if dx > 0.0:
            pieces.append((dx, left_p, yb))
    pieces.append((None, floor_px, floor_px))
    return pieces


def _merge_buy_orders_with_market_float(
    fk: tuple[tuple[float, float], ...],
    base_stock: float,
    daily: float,
    orders_f: tuple[tuple[float, float], ...],
    max_total_q: float,
) -> tuple[list[tuple[float, float, float, float]], float, float]:
    if max_total_q <= 0.0:
        return ([], 0.0, 0.0)
    mkt_pieces = _five_band_market_sell_pieces_float(fk, base_stock, daily)
    segments: list[tuple[float, float, float, float]] = []
    q_cur = 0.0
    ord_consumed = 0.0
    mkt_added = 0.0
    ord_idx = 0
    mkt_idx = 0
    rem_dx, mkt_p0, mkt_p1 = mkt_pieces[0]
    half_eps = 1e-12

    while q_cur + half_eps < max_total_q:
        need = max_total_q - q_cur
        has_ord = ord_idx < len(orders_f)
        ord_px = orders_f[ord_idx][1] if has_ord else -1.0
        if has_ord and ord_px >= mkt_p0:
            ord_rem = orders_f[ord_idx][0]
            take_q = ord_rem if ord_rem <= need else need
            if take_q > 0.0:
                segments.append((q_cur, q_cur + take_q, ord_px, ord_px))
                q_cur += take_q
                ord_consumed += take_q
            ord_idx += 1
            continue

        if rem_dx is None:
            segments.append((q_cur, max_total_q, mkt_p0, mkt_p0))
            mkt_added += need
            q_cur = max_total_q
            break

        if has_ord and mkt_p1 < ord_px < mkt_p0 and mkt_p0 > mkt_p1:
            split_dx = rem_dx * (mkt_p0 - ord_px) / (mkt_p0 - mkt_p1)
            take_q = split_dx if split_dx <= need else need
            if take_q > 0.0:
                end_p = (
                    ord_px
                    if take_q == split_dx
                    else mkt_p0 - (mkt_p0 - mkt_p1) * (take_q / rem_dx)
                )
                segments.append((q_cur, q_cur + take_q, mkt_p0, end_p))
                q_cur += take_q
                mkt_added += take_q
                rem_dx = rem_dx - take_q
                mkt_p0 = end_p
            if rem_dx <= half_eps:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = mkt_pieces[mkt_idx]
        else:
            take_q = rem_dx if rem_dx <= need else need
            if take_q > 0.0:
                end_p = (
                    mkt_p1
                    if take_q == rem_dx
                    else mkt_p0 - (mkt_p0 - mkt_p1) * (take_q / rem_dx)
                )
                segments.append((q_cur, q_cur + take_q, mkt_p0, end_p))
                q_cur += take_q
                mkt_added += take_q
                rem_dx = rem_dx - take_q
                if rem_dx <= half_eps:
                    mkt_idx += 1
                    rem_dx, mkt_p0, mkt_p1 = mkt_pieces[mkt_idx]
                else:
                    mkt_p0 = end_p
            else:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = mkt_pieces[mkt_idx]

    return (segments, ord_consumed, mkt_added)


def _max_sell_float(
    intel: CityMarketIntel,
    good_id: str,
    min_marginal_price: float,
    max_qty: float,
    *,
    stock_override_float: float | None = None,
) -> float:
    if max_qty <= 0.0:
        return 0.0
    orders_f = intel.buy_orders_float_of(good_id)
    ord_cap = 0.0
    if orders_f:
        ord_cap = sum(q for q, p in orders_f if p >= min_marginal_price)
        if ord_cap >= max_qty:
            return max_qty

    sb = intel.stock_float(good_id) if stock_override_float is None else stock_override_float
    if intel._is_five_band:  # noqa: SLF001
        model = intel.price_model
        assert isinstance(model, FiveBandPriceModel)
        fk = model.clamped_days_knots_float(
            good_id, is_specialty=intel.is_specialty(good_id)
        )
        daily = intel.consumption_float(good_id)
        if daily <= 0.0:
            return max_qty if fk[-1][1] >= min_marginal_price else min(max_qty, ord_cap)
        if min_marginal_price > fk[0][1]:
            mkt_cap = 0.0
        elif min_marginal_price <= fk[-1][1]:
            return max_qty
        else:
            d_max = 0.0
            for idx in range(len(fk) - 2, -1, -1):
                xa, ya = fk[idx]
                xb, yb = fk[idx + 1]
                if yb >= min_marginal_price:
                    d_max = xb
                    break
                if ya >= min_marginal_price:
                    d_max = xa + (xb - xa) * (ya - min_marginal_price) / (ya - yb)
                    break
            mkt_cap = max(0.0, d_max * daily - sb)
        return min(max_qty, ord_cap + mkt_cap)

    eff_intel = intel
    if stock_override_float is not None:
        delta_raw = round(sb * intel.qty_scale) - intel.stock_of(good_id).raw
        if delta_raw != 0:
            eff_intel = _clone_intel_with_stock_deltas(intel, {good_id: delta_raw})
    q_sell = max_sell_qty_for_intel(
        intel=eff_intel,
        good_id=good_id,
        min_marginal_price=Fraction(min_marginal_price),
        max_qty=Quantity(raw=round(max_qty * intel.qty_scale), scale=intel.qty_scale),
    )
    return q_sell.raw / intel.qty_scale


def _fast_screen_route_float_detail(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    remaining_cargo_space: float,
    available_cash_float: float,
    unlimited_cash: bool,
    per_good_spaces_float: Mapping[str, float] | None,
    default_space_float: float,
    leftover_goods: Mapping[str, tuple[Quantity, Fraction, CargoLotAge]] | None,
    config: TraderAIConfig,
    voyage_days_float: float = 0.0,
    skip_threshold: bool = False,
    max_goods_per_dispatch: int = 0,
) -> tuple[float, int, dict[str, float], dict[str, float]]:
    """以純浮點折線解析與水準線掃描快速預篩單條航線，回傳 `(淨利潤估值, 快篩跳過數, 預估買量, 預估賣出剩貨量)`。"""
    k_a = origin_intel._k_buy_float  # noqa: SLF001
    k_b = dest_intel._k_sell_float  # noqa: SLF001
    k_sell_a = origin_intel._k_sell_float  # noqa: SLF001
    model_a = origin_intel.price_model
    model_b = dest_intel.price_model
    origin_is_fb = origin_intel._is_five_band  # noqa: SLF001
    dest_is_fb = dest_intel._is_five_band  # noqa: SLF001
    has_voyage_proj = voyage_days_float > 0.0

    leftover_gain = 0.0
    leftover_base = 0.0
    dest_offsets: dict[str, float] = {}
    dest_mkt_offsets: dict[str, float] = {}
    dest_rem_orders_f: dict[str, tuple[tuple[float, float], ...]] = {}

    if leftover_goods and k_b > 0.0:
        step_f = config._hop_discount_step_f  # noqa: SLF001
        min_ratio_f = config._min_discount_floor_ratio_f  # noqa: SLF001
        for gid in sorted(leftover_goods.keys()):
            qty_l, avg_cost, age = leftover_goods[gid]
            if qty_l.raw <= 0:
                continue
            qty_f = qty_l.raw / origin_intel.qty_scale
            next_hops = age.hops_held + 1
            floor_ratio = max(min_ratio_f, 1.0 - max(0, next_hops - 1) * step_f)
            min_net = float(avg_cost) * floor_ratio
            sb_orig = dest_intel.stock_float(gid)
            sb = sb_orig
            if has_voyage_proj:
                dd_f = dest_intel.net_daily_drawdown_float(gid)
                if dd_f > 0.0:
                    sb = max(0.0, sb_orig - dd_f * voyage_days_float)
            q_sell = _max_sell_float(
                dest_intel,
                gid,
                min_net / k_b,
                qty_f,
                stock_override_float=sb if sb != sb_orig else None,
            )
            if q_sell <= 0.0:
                continue
            sa = origin_intel.stock_float(gid)
            orders_f = dest_intel.buy_orders_float_of(gid)
            if not orders_f:
                dest_net = k_b * _integrate_float_price(dest_intel, gid, sb, sb + q_sell)
                ord_cons_f = 0.0
                mkt_add_f = q_sell
            elif dest_is_fb:
                assert isinstance(model_b, FiveBandPriceModel)
                fk_d = model_b.clamped_days_knots_float(
                    gid, is_specialty=dest_intel.is_specialty(gid)
                )
                d_segs, ord_cons_f, mkt_add_f = _merge_buy_orders_with_market_float(
                    fk_d, sb, dest_intel.consumption_float(gid), orders_f, q_sell
                )
                dest_net = k_b * sum(
                    (p0 + p1) * 0.5 * (q1 - q0) for q0, q1, p0, p1 in d_segs
                )
            else:
                q_obj = Quantity(
                    raw=min(qty_l.raw, round(q_sell * dest_intel.qty_scale)),
                    scale=dest_intel.qty_scale,
                )
                eff_dest = dest_intel
                if sb != sb_orig:
                    delta_raw = round(sb * dest_intel.qty_scale) - dest_intel.stock_of(gid).raw
                    if delta_raw != 0:
                        eff_dest = _clone_intel_with_stock_deltas(dest_intel, {gid: delta_raw})
                dest_net = float(eff_dest.quote_sell_net(gid, q_obj)[2].to_fraction())
                ord_cons_f = 0.0
                mkt_add_f = q_sell

            if dest_net < q_sell * min_net:
                continue
            orig_net = k_sell_a * _integrate_float_price(
                origin_intel, gid, sa, sa + q_sell
            )
            if dest_net > orig_net:
                leftover_gain += dest_net - orig_net
                leftover_base += orig_net
                dest_offsets[gid] = q_sell
                dest_mkt_offsets[gid] = mkt_add_f
                if orders_f:
                    rem_c = ord_cons_f
                    rem_list: list[tuple[float, float]] = []
                    for oq, op in orders_f:
                        if rem_c <= 0.0:
                            rem_list.append((oq, op))
                        elif oq <= rem_c:
                            rem_c -= oq
                        else:
                            rem_list.append((oq - rem_c, op))
                            rem_c = 0.0
                    dest_rem_orders_f[gid] = tuple(rem_list)

    # `(x0, x1, y0, y1)` 線段在貨艙空間域上的集合
    segs_by_good: dict[str, list[tuple[float, float, float, float]]] = {}
    unit_spaces: dict[str, float] = {}
    good_rem_orders: dict[str, tuple[tuple[float, float], ...]] = {}
    good_curve_cache: dict[
        str,
        tuple[
            float,
            float,
            tuple[tuple[float, float, float, float, float, float], ...] | None,
            float,
            float,
            tuple[tuple[float, float, float, float, float, float], ...] | None,
            tuple[tuple[float, float], ...] | None,
        ],
    ] = {}
    quick_rejects = 0

    both_five_band = origin_is_fb and dest_is_fb

    if remaining_cargo_space > 0.0 and (unlimited_cash or available_cash_float > 0.0):
        space_get = per_good_spaces_float.get if per_good_spaces_float else None
        has_dest_mkt_offsets = bool(dest_mkt_offsets)
        has_dest_rem_orders = bool(dest_rem_orders_f)
        for gid in origin_intel.list_tradable_goods():
            sa = origin_intel.stock_float(gid)
            if sa <= 0.0:
                continue
            unit_sp = (
                space_get(gid, default_space_float)
                if space_get is not None
                else default_space_float
            )
            p_a = origin_intel.spot_price_float(gid)
            sb_orig = dest_intel.stock_float(gid)
            sb = sb_orig
            if has_voyage_proj:
                dd_f = dest_intel.net_daily_drawdown_float(gid)
                if dd_f > 0.0:
                    sb = max(0.0, sb_orig - dd_f * voyage_days_float)
            offset = dest_mkt_offsets.get(gid, 0.0) if has_dest_mkt_offsets else 0.0
            sb_eff = sb + offset
            p_b = (
                dest_intel.spot_price_float(gid)
                if sb_eff == sb_orig
                else _eval_float_price_at(dest_intel, gid, sb_eff)
            )
            rem_orders_f = (
                dest_rem_orders_f.get(gid, dest_intel.buy_orders_float_of(gid))
                if has_dest_rem_orders
                else dest_intel.buy_orders_float_of(gid)
            )
            p_b_top = max(p_b, rem_orders_f[0][1]) if rem_orders_f else p_b
            if k_b <= 0.0 or p_b_top * k_b <= p_a * k_a:
                quick_rejects += 1
                continue

            q_cap = min(sa, remaining_cargo_space / unit_sp)
            if q_cap <= 0.0:
                continue

            good_segs: list[tuple[float, float, float, float]] = []
            spec_a = False
            spec_b = False
            da = 0.0
            db = 0.0
            fk_b_cur: tuple[tuple[float, float], ...] | None = None
            if both_five_band:
                assert isinstance(model_a, FiveBandPriceModel)
                assert isinstance(model_b, FiveBandPriceModel)
                spec_a = origin_intel.is_specialty(gid)
                spec_b = dest_intel.is_specialty(gid)
                fk_a = model_a.clamped_days_knots_float(gid, is_specialty=spec_a)
                fk_b = model_b.clamped_days_knots_float(gid, is_specialty=spec_b)
                fk_b_cur = fk_b
                da = origin_intel.consumption_float(gid)
                db = dest_intel.consumption_float(gid)

                if not rem_orders_f:
                    pts_set: set[float] = {0.0, q_cap}
                    if da > 0.0:
                        for dk, _ in fk_a:
                            qp = sa - dk * da
                            if 0.0 < qp < q_cap:
                                pts_set.add(qp)
                    if db > 0.0:
                        for dk, _ in fk_b:
                            qp = dk * db - sb_eff
                            if 0.0 < qp < q_cap:
                                pts_set.add(qp)
                    pts = sorted(pts_set)

                    qa = pts[0]
                    ma = k_b * _eval_float_knots(fk_b, db, sb_eff + qa) - k_a * _eval_float_knots(
                        fk_a, da, sa - qa
                    )
                    for idx in range(len(pts) - 1):
                        if ma <= 0.0:
                            break
                        qb = pts[idx + 1]
                        mb = k_b * _eval_float_knots(
                            fk_b, db, sb_eff + qb
                        ) - k_a * _eval_float_knots(fk_a, da, sa - qb)
                        if mb >= 0.0:
                            good_segs.append(
                                (qa * unit_sp, qb * unit_sp, ma / unit_sp, mb / unit_sp)
                            )
                            if mb == 0.0:
                                break
                            qa = qb
                            ma = mb
                        else:
                            denom = ma - mb
                            q_star = qa + (qb - qa) * ma / denom if denom > 0.0 else qa
                            if q_star > qa:
                                good_segs.append(
                                    (qa * unit_sp, q_star * unit_sp, ma / unit_sp, 0.0)
                                )
                            break
                else:
                    dest_segs_f, _, _ = _merge_buy_orders_with_market_float(
                        fk_b, sb_eff, db, rem_orders_f, q_cap
                    )
                    a_pts_f: list[float] = []
                    if da > 0.0:
                        a_pts_f = sorted(
                            {
                                sa - dk * da
                                for dk, _ in fk_a
                                if 0.0 < sa - dk * da < q_cap
                            }
                        )
                    stopped = False
                    for bq0, bq1, bp0, bp1 in dest_segs_f:
                        if stopped or bq1 <= bq0:
                            break
                        sub_pts_f = [bq0]
                        for qp in a_pts_f:
                            if bq0 < qp < bq1:
                                sub_pts_f.append(qp)
                        sub_pts_f.append(bq1)
                        b_span = bq1 - bq0
                        for idx in range(len(sub_pts_f) - 1):
                            qa = sub_pts_f[idx]
                            qb = sub_pts_f[idx + 1]
                            pa_qa = _eval_float_knots(fk_a, da, sa - qa)
                            pb_qa = (
                                bp0
                                if bp0 == bp1
                                else bp0 + (bp1 - bp0) * (qa - bq0) / b_span
                            )
                            ma = k_b * pb_qa - k_a * pa_qa
                            if ma <= 0.0:
                                stopped = True
                                break
                            pa_qb = _eval_float_knots(fk_a, da, sa - qb)
                            pb_qb = (
                                bp0
                                if bp0 == bp1
                                else bp0 + (bp1 - bp0) * (qb - bq0) / b_span
                            )
                            mb = k_b * pb_qb - k_a * pa_qb
                            if mb >= 0.0:
                                good_segs.append(
                                    (
                                        qa * unit_sp,
                                        qb * unit_sp,
                                        ma / unit_sp,
                                        mb / unit_sp,
                                    )
                                )
                                if mb == 0.0:
                                    stopped = True
                                    break
                            else:
                                denom = ma - mb
                                q_star = (
                                    qa + (qb - qa) * ma / denom if denom > 0.0 else qa
                                )
                                if q_star > qa:
                                    good_segs.append(
                                        (
                                            qa * unit_sp,
                                            q_star * unit_sp,
                                            ma / unit_sp,
                                            0.0,
                                        )
                                    )
                                stopped = True
                                break
                    good_rem_orders[gid] = rem_orders_f
            else:
                m0 = k_b * p_b_top - k_a * p_a
                if m0 > 0.0:
                    good_segs.append(
                        (0.0, q_cap * unit_sp, m0 / unit_sp, 0.0)
                    )
                    if rem_orders_f:
                        good_rem_orders[gid] = rem_orders_f

            if good_segs:
                segs_by_good[gid] = good_segs
                unit_spaces[gid] = unit_sp
                if origin_is_fb:
                    assert isinstance(model_a, FiveBandPriceModel)
                    if not both_five_band:
                        spec_a = origin_intel.is_specialty(gid)
                        da = origin_intel.consumption_float(gid)
                    segs_a_raw = model_a.clamped_float_segments(gid, is_specialty=spec_a)
                    segs_a_opt: tuple[
                        tuple[float, float, float, float, float, float], ...
                    ] | None = segs_a_raw if segs_a_raw else None
                else:
                    segs_a_opt = None
                if dest_is_fb:
                    assert isinstance(model_b, FiveBandPriceModel)
                    if not both_five_band:
                        spec_b = dest_intel.is_specialty(gid)
                        db = dest_intel.consumption_float(gid)
                    if rem_orders_f:
                        segs_b_opt: tuple[
                            tuple[float, float, float, float, float, float], ...
                        ] | None = None
                        if fk_b_cur is None:
                            fk_b_cur = model_b.clamped_days_knots_float(
                                gid, is_specialty=spec_b
                            )
                    else:
                        segs_b_raw = model_b.clamped_float_segments(
                            gid, is_specialty=spec_b
                        )
                        segs_b_opt = segs_b_raw if segs_b_raw else None
                else:
                    segs_b_opt = None
                good_curve_cache[gid] = (
                    sa,
                    da,
                    segs_a_opt,
                    sb_eff,
                    db,
                    segs_b_opt,
                    fk_b_cur,
                )

    _filter_top_goods_float(
        segs_by_good, unit_spaces, good_curve_cache, good_rem_orders, max_goods_per_dispatch
    )

    # 水平線掃描（Float Waterfill）與預算估算
    alloc_qty: dict[str, float] = {}
    new_buy_cost = 0.0
    new_profit = 0.0

    if segs_by_good:
        gids = sorted(segs_by_good.keys())
        alloc_sp: dict[str, float] = {g: 0.0 for g in gids}
        snapshots: list[dict[str, float]] | None = None if unlimited_cash else [dict(alloc_sp)]
        hset: set[float] = set()
        horiz_by_y: dict[float, list[tuple[str, float, float]]] = {}
        slope_entries: list[
            tuple[
                str,
                tuple[tuple[float, float, float], ...],
                list[tuple[float, float, float, float]],
                int,
                list[int],
                bool,
            ]
        ] = []
        for g in gids:
            seg_list = segs_by_good[g]
            s_segs_list: list[tuple[float, float, float]] = []
            prev_y1: float | None = None
            is_mono = True
            for x0, x1, y0, y1 in seg_list:
                hset.add(y0)
                hset.add(y1)
                if y0 == y1:
                    horiz_by_y.setdefault(y0, []).append((g, x0, x1))
                elif y0 > y1:
                    if prev_y1 is not None and y0 > prev_y1:
                        is_mono = False
                    prev_y1 = y1
                    s_segs_list.append((y0, y1, (x1 - x0) / (y0 - y1)))
            slope_entries.append(
                (g, tuple(s_segs_list), seg_list, len(s_segs_list), [0], is_mono)
            )
        heights = sorted(hset, reverse=True)
        rem = remaining_cargo_space
        n_heights = len(heights)

        for idx, hy in enumerate(heights):
            if rem <= 0.0:
                break
            horiz_list = horiz_by_y.get(hy)
            if horiz_list is not None:
                for g, x0, x1 in horiz_list:
                    if rem <= 0.0:
                        break
                    cur_sp = alloc_sp[g]
                    if cur_sp <= x1:
                        sx = cur_sp if cur_sp > x0 else x0
                        step = min(x1 - sx, rem)
                        if step > 0.0:
                            alloc_sp[g] = sx + step
                            rem -= step
                            if snapshots is not None:
                                snapshots.append(dict(alloc_sp))
            if rem <= 0.0 or idx == n_heights - 1:
                break
            ny = heights[idx + 1]
            dy = hy - ny
            if dy <= 0.0:
                continue
            slopes: list[tuple[str, float]] = []
            tot_s = 0.0
            for g, s_segs, seg_list, n_s, c_state, is_mono in slope_entries:
                if is_mono:
                    c = c_state[0]
                    while c < n_s and s_segs[c][1] >= hy:
                        c += 1
                    c_state[0] = c
                    if c < n_s:
                        sy0, sy1, ss = s_segs[c]
                        if sy0 >= hy and sy1 <= ny and ss > 0.0:
                            slopes.append((g, ss))
                            tot_s += ss
                else:
                    for x0, x1, y0, y1 in seg_list:
                        if y0 > y1 and y0 >= hy and y1 <= ny:
                            s = (x1 - x0) / (y0 - y1)
                            if s > 0.0:
                                slopes.append((g, s))
                                tot_s += s
                            break
            if tot_s <= 0.0:
                continue
            need = dy * tot_s
            if need <= rem:
                for g, s in slopes:
                    alloc_sp[g] += dy * s
                rem -= need
                if snapshots is not None:
                    snapshots.append(dict(alloc_sp))
            else:
                ady = rem / tot_s
                for g, s in slopes:
                    alloc_sp[g] += ady * s
                rem = 0.0
                if snapshots is not None:
                    snapshots.append(dict(alloc_sp))
                break

        def _snap_buy_cost(sp_map: Mapping[str, float]) -> float:
            cost = 0.0
            for g, sp in sp_map.items():
                if sp > 0.0:
                    q = sp / unit_spaces[g]
                    sa_g, da_g, segs_a_g, _, _, _, _ = good_curve_cache[g]
                    if segs_a_g is not None:
                        cost += k_a * _integrate_float_segments(
                            segs_a_g, da_g, sa_g - q, sa_g
                        )
                    else:
                        cost += k_a * _integrate_float_price(
                            origin_intel, g, sa_g - q, sa_g
                        )
            return cost

        chosen_sp: Mapping[str, float] = alloc_sp
        if not unlimited_cash:
            assert snapshots is not None
            full_c = _snap_buy_cost(alloc_sp)
            if full_c > available_cash_float and full_c > 0.0:
                lo_s = snapshots[0]
                hi_s = snapshots[-1]
                lo_c = 0.0
                hi_c = full_c
                for s_idx in range(len(snapshots) - 1):
                    c_nxt = _snap_buy_cost(snapshots[s_idx + 1])
                    if c_nxt > available_cash_float:
                        lo_s = snapshots[s_idx]
                        hi_s = snapshots[s_idx + 1]
                        hi_c = c_nxt
                        break
                    lo_c = c_nxt
                denom = hi_c - lo_c
                t = (
                    max(0.0, min(1.0, (available_cash_float - lo_c) / denom))
                    if denom > 0.0
                    else 0.0
                )
                chosen_sp = {
                    g: lo_s.get(g, 0.0) + (hi_s.get(g, 0.0) - lo_s.get(g, 0.0)) * t
                    for g in gids
                }

        for g in gids:
            sp = chosen_sp.get(g, 0.0)
            if sp > 0.0:
                q = sp / unit_spaces[g]
                sa_g, da_g, segs_a_g, sb_eff_g, db_g, segs_b_g, fk_b_g = (
                    good_curve_cache[g]
                )
                bc = k_a * (
                    _integrate_float_segments(segs_a_g, da_g, sa_g - q, sa_g)
                    if segs_a_g is not None
                    else _integrate_float_price(origin_intel, g, sa_g - q, sa_g)
                )
                rem_ord = good_rem_orders.get(g, ())
                if not rem_ord:
                    sr = k_b * (
                        _integrate_float_segments(
                            segs_b_g, db_g, sb_eff_g, sb_eff_g + q
                        )
                        if segs_b_g is not None
                        else _integrate_float_price(
                            dest_intel, g, sb_eff_g, sb_eff_g + q
                        )
                    )
                elif fk_b_g is not None:
                    segs_g, _, _ = _merge_buy_orders_with_market_float(
                        fk_b_g, sb_eff_g, db_g, rem_ord, q
                    )
                    sr = k_b * sum(
                        (p0 + p1) * 0.5 * (q1 - q0) for q0, q1, p0, p1 in segs_g
                    )
                else:
                    sr = k_b * q * rem_ord[0][1]
                gp = sr - bc
                if gp > 0.0:
                    alloc_qty[g] = q
                    new_buy_cost += bc
                    new_profit += gp

    total_net = new_profit + leftover_gain
    total_cap = new_buy_cost + leftover_base
    if not skip_threshold:
        if total_net <= 0.0:
            return (0.0, quick_rejects, {}, {})
        if total_net < config._min_dispatch_profit_f:  # noqa: SLF001
            return (0.0, quick_rejects, {}, {})
        if total_cap > 0.0 and total_net < total_cap * config._min_dispatch_roi_f:  # noqa: SLF001
            return (0.0, quick_rejects, {}, {})
    return (total_net, quick_rejects, alloc_qty, dest_offsets)


def _fast_screen_route_float(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    remaining_cargo_space: float,
    available_cash_float: float,
    unlimited_cash: bool,
    per_good_spaces_float: Mapping[str, float] | None,
    default_space_float: float,
    leftover_goods: Mapping[str, tuple[Quantity, Fraction, CargoLotAge]] | None,
    config: TraderAIConfig,
    voyage_days_float: float = 0.0,
) -> tuple[float, int]:
    """以純浮點折線解析與水準線掃描快速預篩單條航線預期淨利潤，回傳 `(淨利潤估值, 快篩跳過數)`。"""
    est_net, qr, _, _ = _fast_screen_route_float_detail(
        origin_intel=origin_intel,
        dest_intel=dest_intel,
        remaining_cargo_space=remaining_cargo_space,
        available_cash_float=available_cash_float,
        unlimited_cash=unlimited_cash,
        per_good_spaces_float=per_good_spaces_float,
        default_space_float=default_space_float,
        leftover_goods=leftover_goods,
        config=config,
        voyage_days_float=voyage_days_float,
    )
    return (est_net, qr)


def _clone_intel_with_stock_deltas(
    intel: CityMarketIntel,
    deltas_raw: Mapping[str, int],
) -> CityMarketIntel:
    """依各貨庫存調整量產生不可變 CityMarketIntel 副本（嚴禁預扣或修改他船可見之 buy_orders_by_good）。"""
    if not deltas_raw:
        return intel
    new_stocks = dict(intel.stocks_by_good)
    changed = False
    same_keys = True
    qty_scale = intel.qty_scale
    for gid, delta in deltas_raw.items():
        if delta == 0:
            continue
        old_qty = new_stocks.get(gid)
        cur_raw = old_qty.raw if old_qty is not None else 0
        nxt_raw = cur_raw + delta
        if nxt_raw < 0:
            nxt_raw = 0
        if nxt_raw != cur_raw:
            if old_qty is None:
                same_keys = False
            new_stocks[gid] = Quantity._from_trusted_raw(nxt_raw, qty_scale)
            changed = True
    if not changed:
        return intel
    return CityMarketIntel._from_derived(
        intel,
        stocks_by_good=new_stocks,
        buy_orders_by_good=intel.buy_orders_by_good,
        is_unknown_fallback=intel.is_unknown_fallback,
        stocks_same_keys=same_keys,
    )


def _project_dest_intel_for_voyage(
    dest_intel: CityMarketIntel,
    *,
    voyage_ticks: int,
    ticks_per_day: int,
    projection_ratio: Fraction,
) -> CityMarketIntel:
    """依航程天數與目的港每日淨消耗（真消耗 − 本地產出），預估船隊抵達時該港剩餘庫存。"""
    if projection_ratio.numerator <= 0 or voyage_ticks <= 0 or ticks_per_day <= 0:
        return dest_intel
    qty_scale = dest_intel.qty_scale
    scale_num = voyage_ticks * projection_ratio.numerator * qty_scale
    scale_den = ticks_per_day * projection_ratio.denominator
    deltas: dict[str, int] = {}
    for gid in dest_intel.list_tradable_goods():
        net_dd = dest_intel.net_daily_drawdown_of(gid)
        if net_dd.numerator <= 0:
            continue
        draw_raw = (net_dd.numerator * scale_num) // (net_dd.denominator * scale_den)
        if draw_raw > 0:
            deltas[gid] = -draw_raw
    if not deltas:
        return dest_intel
    return _clone_intel_with_stock_deltas(dest_intel, deltas)


def _has_urgent_band_at_dest(
    dest_intel: CityMarketIntel,
    good_ids: Iterable[str],
    *,
    voyage_days: Fraction = Fraction(0),
) -> bool:
    """檢查待運往目的港的任一貨物是否於預計到港時亮起 0 級或 1 級缺貨預警。"""
    qty_scale = dest_intel.qty_scale
    has_voyage = voyage_days.numerator > 0
    scale_num = voyage_days.numerator * qty_scale if has_voyage else 0
    scale_den = voyage_days.denominator
    for gid in good_ids:
        stock_q = dest_intel.stock_of(gid)
        if has_voyage:
            net_dd = dest_intel.net_daily_drawdown_of(gid)
            if net_dd.numerator > 0:
                draw_raw = (net_dd.numerator * scale_num) // (net_dd.denominator * scale_den)
                if draw_raw > 0:
                    rem_raw = stock_q.raw - draw_raw
                    stock_q = Quantity._from_trusted_raw(  # noqa: SLF001
                        rem_raw if rem_raw > 0 else 0,
                        qty_scale,
                    )
        band = dest_intel.price_model.band_at(
            gid,
            stock_q,
            dest_intel.consumption_of(gid),
            is_specialty=dest_intel.is_specialty(gid),
        )
        if band is PriceBand.BAND_0_CRITICAL or band is PriceBand.BAND_1_SHORTAGE:
            return True
    return False


def _build_projected_intel_maps(
    *,
    world: MultiCityWorld,
    raw_intel: Mapping[str, CityMarketIntel],
    exclude_fleet_id: str,
    config: TraderAIConfig,
    planned_returns: Mapping[str, tuple[str, str, dict[str, Quantity]]],
    planned_reposition_buys: Mapping[str, tuple[str, str, dict[str, Quantity]]]
    | None = None,
    owner_account: AccountId | None = None,
) -> tuple[dict[str, CityMarketIntel], dict[str, CityMarketIntel]]:
    """產生 `(sell_intel_by_city, future_buy_intel_by_city)` 供防扎堆與防同城撞單評估。"""
    in_transit_ratio = config.in_transit_cargo_discount_ratio
    ret_ratio = config.planned_return_reservation_ratio
    repo_res_ratio = config.reposition_origin_reservation_ratio
    if in_transit_ratio == 0 and ret_ratio == 0 and repo_res_ratio == 0:
        copied = dict(raw_intel)
        return (copied, dict(raw_intel))

    has_in_transit = in_transit_ratio > 0
    in_transit_num = in_transit_ratio.numerator
    in_transit_den = in_transit_ratio.denominator
    has_ret = ret_ratio > 0
    ret_num = ret_ratio.numerator
    ret_den = ret_ratio.denominator
    has_repo_res = repo_res_ratio > 0 and planned_reposition_buys is not None
    repo_res_num = repo_res_ratio.numerator
    repo_res_den = repo_res_ratio.denominator

    sell_deltas: dict[str, dict[str, int]] = {}
    future_buy_deltas: dict[str, dict[str, int]] = {}

    for other in world.fleet_registry.list_fleets():
        if other.fleet_id == exclude_fleet_id:
            continue
        if other.owner_account.account_type is not AccountType.TRADER:
            continue
        if (
            config.same_owner_reservation_only
            and owner_account is not None
            and other.owner_account != owner_account
        ):
            continue

        if (
            has_in_transit
            and other.status is FleetStatus.SAILING
            and other.voyage is not None
        ):
            dest_id = other.voyage.route.destination_port_id
            for gid in other.cargo_hold.list_active_goods():
                qty_raw = other.cargo_hold.quantity_of(gid).raw
                if qty_raw <= 0:
                    continue
                add_raw = (qty_raw * in_transit_num) // in_transit_den
                if add_raw > 0:
                    d_map = sell_deltas.setdefault(dest_id, {})
                    d_map[gid] = d_map.get(gid, 0) + add_raw

        if has_ret and other.fleet_id in planned_returns:
            ret_home_id, ret_dest_id, ret_qtys = planned_returns[other.fleet_id]
            active_for_return = (
                other.status is FleetStatus.SAILING
                and other.voyage is not None
                and other.voyage.route.destination_port_id == ret_dest_id
            ) or (
                other.status is FleetStatus.DOCKED
                and other.current_port_id == ret_dest_id
            )
            if active_for_return:
                for gid, q_ret in ret_qtys.items():
                    res_raw = (q_ret.raw * ret_num) // ret_den
                    if res_raw > 0:
                        home_map = sell_deltas.setdefault(ret_home_id, {})
                        home_map[gid] = home_map.get(gid, 0) + res_raw
                        buy_map = future_buy_deltas.setdefault(ret_dest_id, {})
                        buy_map[gid] = buy_map.get(gid, 0) - res_raw

        if (
            has_repo_res
            and planned_reposition_buys is not None
            and other.fleet_id in planned_reposition_buys
        ):
            repo_sell_id, repo_buy_id, repo_qtys = planned_reposition_buys[
                other.fleet_id
            ]
            active_for_repo = (
                other.status is FleetStatus.SAILING
                and other.voyage is not None
                and other.voyage.route.destination_port_id == repo_buy_id
            ) or (
                other.status is FleetStatus.DOCKED
                and other.current_port_id == repo_buy_id
            )
            if active_for_repo:
                for gid, q_repo in repo_qtys.items():
                    res_raw = (q_repo.raw * repo_res_num) // repo_res_den
                    if res_raw > 0:
                        sell_map = sell_deltas.setdefault(repo_sell_id, {})
                        sell_map[gid] = sell_map.get(gid, 0) + res_raw
                        buy_map = future_buy_deltas.setdefault(repo_buy_id, {})
                        buy_map[gid] = buy_map.get(gid, 0) - res_raw

    sell_intel: dict[str, CityMarketIntel] = {}
    future_buy_intel: dict[str, CityMarketIntel] = {}
    for cid, intel in raw_intel.items():
        sell_intel[cid] = _clone_intel_with_stock_deltas(
            intel, sell_deltas.get(cid, {})
        )
        future_buy_intel[cid] = _clone_intel_with_stock_deltas(
            intel, future_buy_deltas.get(cid, {})
        )
    return (sell_intel, future_buy_intel)


class TrampTraderAI:
    """跨城散商船隊自動決策引擎（實作 world.TraderPortHandler 介面）。"""

    def __init__(
        self,
        *,
        config: TraderAIConfig,
        intel_provider: MarketIntelProvider | None = None,
        advisor_config: TraderAdvisorConfig | None = None,
        trader_archetypes: Mapping[str, MerchantArchetype] | None = None,
    ) -> None:
        self._config = config
        self._intel_provider: MarketIntelProvider = (
            intel_provider
            if intel_provider is not None
            else RealtimeMarketIntelProvider()
        )
        self._owner_aware_intel_provider: OwnerAwareMarketIntelProvider | None = (
            self._intel_provider
            if isinstance(self._intel_provider, OwnerAwareMarketIntelProvider)
            else None
        )
        self._guild_advisor_intel_provider: GuildAdvisorIntelProvider | None = (
            self._intel_provider
            if isinstance(self._intel_provider, GuildAdvisorIntelProvider)
            else None
        )
        self._advisor_config = advisor_config
        self._trader_archetypes: dict[str, MerchantArchetype] = (
            dict(trader_archetypes) if trader_archetypes is not None else {}
        )
        self._last_arrival_processed_tick: dict[str, int] = {}
        self._idle_next_check_tick: dict[str, int] = {}
        self._forced_liquidation_goods: dict[str, set[str]] = {}
        self._initial_stagger_initialized: bool = False
        self._initial_start_tick: dict[str, int] = {}
        self._away_hops: dict[str, int] = {}
        self._planned_returns: dict[str, tuple[str, str, dict[str, Quantity]]] = {}
        self._planned_reposition_buys: dict[
            str, tuple[str, str, dict[str, Quantity]]
        ] = {}
        self._fleet_stats: dict[str, _MutableFleetTelemetry] = {}
        self._exp_window_trade_dispatches: dict[str, int] = {}
        self._exp_window_trade_load_sum: dict[str, Fraction] = {}
        self._pending_ship_expansion: set[str] = set()
        self._pending_expansion_approved_day: dict[str, int] = {}
        self._added_ship_seq: dict[str, int] = {}
        self._added_ship_crews: dict[str, int] = {}
        self._last_review_operating_net_raw: dict[AccountId, int] = {}
        self._pending_review_operating_net_raw: dict[AccountId, int] = {}
        self._exp_ledger_cursor: int = 0

        # L2 商會戰略顧問 ＋ 14 天自家踩坑私帳記憶 ＋ L1 班輪執行／熔斷狀態
        self._mandates: dict[str, FleetMandate] = {}
        self._advisor_owner_phase: dict[str, int] = {}
        self._advisor_phases_initialized: bool = False
        self._sea_distance_cache_cities: tuple[str, ...] = ()
        self._sea_distance_cache: dict[tuple[str, str], Fraction] = {}
        self._sea_distance_floats_cache: dict[tuple[str, str], float] = {}
        self._per_good_spaces_source: Mapping[str, Fraction] | None = None
        self._per_good_spaces_float_cache: dict[str, float] | None = None
        self._burn_memory: dict[str, dict[tuple[str, str], FleetBurnRecord]] = {}
        self._pending_leg_expectations: dict[
            str, tuple[str, int, tuple[tuple[str, int, Fraction], ...]]
        ] = {}
        self._liner_unprofitable_streak: dict[str, int] = {}
        self._liner_last_fail_mark: dict[str, tuple[str, int, int]] = {}
        self._broken_liner_fleets: dict[str, set[str]] = {}
        self._last_emergency_replan_tick: dict[str, int] = {}
        self._last_owner_fleet_counts: dict[str, int] = {}
        self._tick_eval_cursor_tick: int = -1
        self._tick_eval_count: int = 0

        self._decision_evaluations = 0
        self._idle_cooldown_skips = 0
        self._quick_reject_skips = 0
        self._trade_dispatches = 0
        self._reposition_dispatches = 0
        self._stop_loss_local_liquidations = 0
        self._stop_loss_relocation_dispatches = 0
        self._buy_order_deliveries = 0
        self._ships_added = 0
        self._crew_added = 0
        self._ship_purchase_spend_raw = 0
        self._stop_loss_local_sold_qty_raw = 0
        self._stop_loss_relocation_qty_raw = 0
        self._expected_trade_profit_raw_total = 0
        self._top_k_dispersed_dispatches = 0
        self._preventive_restock_dispatches = 0
        self._liner_trade_dispatches = 0
        self._liner_empty_reposition_dispatches = 0
        self._liner_skip_stop_dispatches = 0
        self._liner_circuit_breaker_triggers = 0
        self._advisor_reviews_run = 0
        self._burn_memory_records_logged = 0
        self._roamer_trade_dispatches = 0
        self._liner_stop_loss_local_liquidations = 0
        self._roamer_stop_loss_local_liquidations = 0
        self._liner_stop_loss_local_sold_qty_raw = 0
        self._roamer_stop_loss_local_sold_qty_raw = 0
        self._non_trade_ship_ai_purchase_count = 0
        self._phase_timings: dict[str, float] | None = None

    def set_phase_timings(self, timings: dict[str, float] | None) -> None:
        """掛載或停用效能分階段計時器（僅觀測耗時，不影響任何遊戲規則與計算結果）。"""
        self._phase_timings = timings

    @property
    def config(self) -> TraderAIConfig:
        return self._config

    @property
    def advisor_config(self) -> TraderAdvisorConfig | None:
        return self._advisor_config

    def forced_liquidation_goods_of(self, fleet_id: str) -> frozenset[str]:
        """查詢船隊目前正在趕往目的港強制斬倉清倉之貨物集合（唯讀，供紅線遙測區分）。"""
        return frozenset(self._forced_liquidation_goods.get(fleet_id, ()))

    def added_ship_crews(self) -> dict[str, int]:
        """回傳動態擴編新增之各船編號與標準水手編制（供水手編制守恆紅線核對）。"""
        return dict(self._added_ship_crews)

    def archetype_of(self, owner_id: str) -> MerchantArchetype:
        """查詢指定商人之公開商號流派（預設為 TRUNK_MERCHANT）。"""
        key = owner_id.split(":", 1)[1] if ":" in owner_id else owner_id
        return self._trader_archetypes.get(key, MerchantArchetype.TRUNK_MERCHANT)

    def mandate_of(self, fleet_id: str) -> FleetMandate | None:
        """唯讀查詢指定船隊目前持有之商會戰略委任狀。"""
        return self._mandates.get(fleet_id)

    def mandates_snapshot(self) -> dict[str, FleetMandate]:
        """唯讀快照所有船隊當前之商會戰略委任狀。"""
        return {fid: self._mandates[fid] for fid in sorted(self._mandates.keys())}

    def burn_memory_snapshot(
        self, owner_key: str
    ) -> dict[tuple[str, str], FleetBurnRecord]:
        """唯讀檢視指定商號自家 14 天踩坑私帳記憶。"""
        resolved = (
            owner_key
            if ":" in owner_key
            else f"{AccountType.TRADER.value}:{owner_key}"
        )
        return dict(self._burn_memory.get(resolved, ()))

    @property
    def intel_provider(self) -> MarketIntelProvider:
        return self._intel_provider

    @property
    def telemetry(self) -> TraderAITelemetry:
        return TraderAITelemetry(
            decision_evaluations=self._decision_evaluations,
            idle_cooldown_skips=self._idle_cooldown_skips,
            quick_reject_skips=self._quick_reject_skips,
            trade_dispatches=self._trade_dispatches,
            reposition_dispatches=self._reposition_dispatches,
            stop_loss_local_liquidations=self._stop_loss_local_liquidations,
            stop_loss_relocation_dispatches=self._stop_loss_relocation_dispatches,
            buy_order_deliveries=self._buy_order_deliveries,
            ships_added=self._ships_added,
            crew_added=self._crew_added,
            ship_purchase_spend_raw=self._ship_purchase_spend_raw,
            stop_loss_local_sold_qty_raw=self._stop_loss_local_sold_qty_raw,
            stop_loss_relocation_qty_raw=self._stop_loss_relocation_qty_raw,
            expected_trade_profit_raw_total=self._expected_trade_profit_raw_total,
            top_k_dispersed_dispatches=self._top_k_dispersed_dispatches,
            preventive_restock_dispatches=self._preventive_restock_dispatches,
            liner_trade_dispatches=self._liner_trade_dispatches,
            liner_empty_reposition_dispatches=self._liner_empty_reposition_dispatches,
            liner_skip_stop_dispatches=self._liner_skip_stop_dispatches,
            liner_circuit_breaker_triggers=self._liner_circuit_breaker_triggers,
            advisor_reviews_run=self._advisor_reviews_run,
            burn_memory_records_logged=self._burn_memory_records_logged,
            roamer_trade_dispatches=self._roamer_trade_dispatches,
            liner_stop_loss_local_liquidations=self._liner_stop_loss_local_liquidations,
            roamer_stop_loss_local_liquidations=self._roamer_stop_loss_local_liquidations,
            liner_stop_loss_local_sold_qty_raw=self._liner_stop_loss_local_sold_qty_raw,
            roamer_stop_loss_local_sold_qty_raw=self._roamer_stop_loss_local_sold_qty_raw,
            non_trade_ship_ai_purchase_count=self._non_trade_ship_ai_purchase_count,
        )

    @staticmethod
    def _lighterage_penalty_for(
        world: MultiCityWorld,
        fleet: Fleet,
        dest_port_id: str,
    ) -> tuple[int, int]:
        lt_mgr = world.harbor_lighterage_manager
        if lt_mgr is None or not lt_mgr.enabled or not fleet.has_deep_draft_ship:
            return (0, 0)
        extra_ticks, fee_money = lt_mgr.estimate_arrival_penalty(
            fleet_has_deep=fleet.has_deep_draft_ship,
            deep_cargo_capacity=fleet.deep_draft_cargo_capacity,
            port_id=dest_port_id,
        )
        return (extra_ticks, fee_money.raw)

    @staticmethod
    def _owner_key_from_account(owner_account: AccountId) -> str:
        return f"{owner_account.account_type.value}:{owner_account.entity_id}"

    def _advisor_enabled(self) -> bool:
        return self._advisor_config is not None and self._advisor_config.enabled

    def _get_sea_distances_by_pair(
        self, world: MultiCityWorld
    ) -> dict[tuple[str, str], Fraction]:
        city_ids = world.list_city_ids()
        if self._sea_distance_cache_cities != city_ids or not self._sea_distance_cache:
            dist_map: dict[tuple[str, str], Fraction] = {}
            dist_floats: dict[tuple[str, str], float] = {}
            for orig_id in city_ids:
                for dest_id in city_ids:
                    if orig_id == dest_id:
                        continue
                    try:
                        route = world.sea_chart.shortest_route(orig_id, dest_id)
                        dist = route.total_distance_cells
                        pair = (orig_id, dest_id)
                        dist_map[pair] = dist
                        dist_floats[pair] = float(dist)
                    except RouteNotFoundError:
                        continue
            self._sea_distance_cache_cities = city_ids
            self._sea_distance_cache = dist_map
            self._sea_distance_floats_cache = dist_floats
        return self._sea_distance_cache

    def _get_per_good_spaces_float(
        self, world: MultiCityWorld
    ) -> dict[str, float] | None:
        spaces = world.config.per_good_cargo_spaces
        if spaces is not self._per_good_spaces_source:
            self._per_good_spaces_source = spaces
            self._per_good_spaces_float_cache = (
                {k: float(v) for k, v in spaces.items()} if spaces else None
            )
        return self._per_good_spaces_float_cache

    def _effective_idle_recheck_ticks(self) -> int:
        if (
            self._config.perf_enabled
            and self._config.perf_idle_replan_cooldown_hours > 0
        ):
            return self._config.perf_idle_replan_cooldown_hours
        return self._config.idle_recheck_ticks

    def _effective_advisor_interval_days(self) -> int:
        adv = self._advisor_config
        if adv is None:
            return 1
        if (
            self._config.perf_enabled
            and self._config.perf_advisor_replan_interval_days > 0
        ):
            return self._config.perf_advisor_replan_interval_days
        return adv.review_interval_days

    def _effective_max_fleet_evals_per_tick(self) -> int:
        if (
            self._config.perf_enabled
            and self._config.perf_max_fleet_evals_per_tick > 0
        ):
            return self._config.perf_max_fleet_evals_per_tick
        return 0

    def next_think_tick_of(self, fleet_id: str) -> int:
        return self._idle_next_check_tick.get(fleet_id, 0)

    def _ensure_advisor_phases(self, owner_ids: Iterable[str]) -> None:
        adv = self._advisor_config
        if adv is None:
            return
        interval = self._effective_advisor_interval_days()
        sorted_owners = sorted(set(owner_ids))
        if not self._advisor_phases_initialized:
            self._advisor_phases_initialized = True
            rng = random.Random(self._config.initial_stagger_seed)
            pool = list(range(interval))
            rng.shuffle(pool)
            for idx, oid in enumerate(sorted_owners):
                if idx > 0 and idx % interval == 0:
                    rng.shuffle(pool)
                self._advisor_owner_phase[oid] = pool[idx % interval]
            return
        for oid in sorted_owners:
            if oid not in self._advisor_owner_phase:
                self._advisor_owner_phase[oid] = len(self._advisor_owner_phase) % interval

    def initialize_advisor_mandates(
        self, world: MultiCityWorld, *, current_tick: int = 0
    ) -> int:
        """開局（tick 0）初始化全部商會戰略顧問週檢相位與首紙船隊委任狀。"""
        adv = self._advisor_config
        if adv is None or not adv.enabled:
            return 0
        fleets_by_owner: dict[str, list[Fleet]] = {}
        for fl in sorted(world.fleet_registry.list_fleets(), key=lambda f: f.fleet_id):
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            fleets_by_owner.setdefault(fl.owner_account.entity_id, []).append(fl)
        if not fleets_by_owner:
            return 0
        self._advisor_phases_initialized = False
        self._advisor_owner_phase.clear()
        self._ensure_advisor_phases(fleets_by_owner.keys())
        reviewed = 0
        for owner_id in sorted(fleets_by_owner.keys()):
            self._review_single_owner_mandates(
                world,
                owner_id=owner_id,
                current_tick=current_tick,
                owner_fleets=fleets_by_owner[owner_id],
            )
            reviewed += 1
        return reviewed

    def review_trader_advisor_mandates(
        self, world: MultiCityWorld, day_index: int
    ) -> int:
        """L2 交錯日終週檢：僅替當日相位到期（或有未分配船隊／船數異動）之商會重新推論委任狀。"""
        adv = self._advisor_config
        if adv is None or not adv.enabled:
            return 0
        excl = getattr(world, "official_staple_trader_ids", ())
        rfe = getattr(world, "rival_fleet_evolver", None)
        director = getattr(world, "rival_tycoon_director", None)
        rival_ids: set[str] = set()
        if rfe is not None:
            rival_ids.update(getattr(rfe, "active_rival_ids", ()))
        if director is not None:
            rival_ids.update(getattr(director, "active_rival_ids", ()))
        max_tramp = 2
        if rfe is not None:
            prof = rfe.resolved_trade_fleet_profile()
            max_tramp = max(0, int(getattr(prof, "max_tramp_fleets", 2)))
        elif director is not None:
            prof_d = director.resolved_trade_fleet_profile()
            max_tramp = max(0, int(getattr(prof_d, "max_tramp_fleets", 2)))

        fleets_by_owner: dict[str, list[Fleet]] = {}
        for fl in sorted(world.fleet_registry.list_fleets(), key=lambda f: f.fleet_id):
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            oid = fl.owner_account.entity_id
            if oid in excl:
                continue
            if world._has_active_auto_route(fl):  # noqa: SLF001
                self._mandates.pop(fl.fleet_id, None)
                continue
            fleets_by_owner.setdefault(oid, []).append(fl)
        if not fleets_by_owner:
            return 0
        self._ensure_advisor_phases(fleets_by_owner.keys())
        interval = self._effective_advisor_interval_days()
        phase_due = day_index % interval
        current_tick = day_index * world.config.ticks_per_day
        reviewed = 0
        for owner_id in sorted(fleets_by_owner.keys()):
            o_fleets = fleets_by_owner[owner_id]
            # 宿敵保留最後 <= max_tramp 支自由船純散跑，不轉成 TraderAdvisor 固定專線委任
            if owner_id in rival_ids and len(o_fleets) <= max_tramp:
                for fl_t in o_fleets:
                    self._mandates.pop(fl_t.fleet_id, None)
                continue
            due_by_phase = (self._advisor_owner_phase.get(owner_id) == phase_due)
            needs_catchup = False
            if self._config.perf_enabled and not due_by_phase:
                prev_cnt = self._last_owner_fleet_counts.get(owner_id, -1)
                if prev_cnt != -1 and prev_cnt != len(o_fleets):
                    needs_catchup = True
                elif any(fl.fleet_id not in self._mandates for fl in o_fleets):
                    needs_catchup = True
            if not due_by_phase and not needs_catchup:
                continue
            self._review_single_owner_mandates(
                world,
                owner_id=owner_id,
                current_tick=current_tick,
                owner_fleets=o_fleets,
            )
            reviewed += 1
        return reviewed

    def _review_single_owner_mandates(
        self,
        world: MultiCityWorld,
        *,
        owner_id: str,
        current_tick: int,
        owner_fleets: Iterable[Fleet] | None = None,
    ) -> dict[str, FleetMandate]:
        adv = self._advisor_config
        if adv is None or not adv.enabled:
            return {}
        if owner_fleets is None:
            fleets = tuple(
                sorted(
                    (
                        fl
                        for fl in world.fleet_registry.list_fleets()
                        if fl.owner_account.account_type is AccountType.TRADER
                        and fl.owner_account.entity_id == owner_id
                    ),
                    key=lambda f: f.fleet_id,
                )
            )
        else:
            fleets = tuple(sorted(owner_fleets, key=lambda f: f.fleet_id))
        if not fleets:
            return {}

        home_port_id: str | None = None
        legal_ports: set[str] = set()
        profiles: list[FleetProfile] = []
        for fl in fleets:
            if fl.home_port_id is not None and home_port_id is None:
                home_port_id = fl.home_port_id
            if fl.status is FleetStatus.DOCKED and fl.current_port_id is not None:
                legal_ports.add(fl.current_port_id)
                cur_or_dest = fl.current_port_id
            elif fl.voyage is not None:
                cur_or_dest = fl.voyage.route.destination_port_id
            else:
                cur_or_dest = fl.home_port_id or ""
            profiles.append(
                FleetProfile(
                    fleet_id=fl.fleet_id,
                    home_port_id=fl.home_port_id,
                    bound_to_home_port=(fl.home_port_id is not None),
                    current_or_dest_port_id=cur_or_dest,
                    cargo_capacity=fl.total_cargo_capacity,
                    speed_cells_per_tick=fl.speed_cells_per_tick,
                    has_deep_draft_ship=fl.has_deep_draft_ship,
                    deep_draft_cargo_capacity=fl.deep_draft_cargo_capacity,
                )
            )
        if home_port_id is not None:
            legal_ports.add(home_port_id)

        owner_key = f"{AccountType.TRADER.value}:{owner_id}"
        if self._guild_advisor_intel_provider is not None:
            known_intels = self._guild_advisor_intel_provider.get_guild_advisor_intels(
                world,
                owner_account=owner_key,
                legal_observer_port_ids=sorted(legal_ports),
                current_tick=current_tick,
            )
        else:
            obs_port = (
                home_port_id
                if home_port_id is not None
                else (sorted(legal_ports)[0] if legal_ports else None)
            )
            if obs_port is not None:
                known_intels = self._intel_provider.get_all_city_intel(
                    world,
                    observer_port_id=obs_port,
                    current_tick=current_tick,
                )
            else:
                known_intels = {
                    cid: capture_live_city_intel(
                        world, cid, current_tick=current_tick, include_buy_orders=True
                    )
                    for cid in world.list_city_ids()
                }

        existing = {
            fl.fleet_id: self._mandates[fl.fleet_id]
            for fl in fleets
            if fl.fleet_id in self._mandates
        }
        mem_view = (
            MerchantTradeMemoryView(records_by_key=self._burn_memory.get(owner_key, {}))
            if adv.enable_burn_memory
            else None
        )
        broken_ids = frozenset(self._broken_liner_fleets.get(owner_id, ()))
        lt_mgr = world.harbor_lighterage_manager
        lt_enabled = lt_mgr is not None and lt_mgr.enabled
        shallow_ports = lt_mgr.shallow_port_ids if (lt_mgr is not None and lt_enabled) else frozenset()
        lt_extra_stay = lt_mgr.config.extra_stay_ticks if (lt_mgr is not None and lt_enabled) else 0
        lt_fee_per_cap = (
            lt_mgr.config.fee_per_deep_cargo_capacity
            if (lt_mgr is not None and lt_enabled)
            else Fraction(0)
        )
        new_mandates = assign_guild_mandates(
            owner_key=owner_key,
            archetype=self.archetype_of(owner_id),
            home_port_id=home_port_id,
            fleets=tuple(profiles),
            known_intels=known_intels,
            distance_cells_by_pair=self._get_sea_distances_by_pair(world),
            _distance_floats_by_pair=self._sea_distance_floats_cache,
            current_tick=current_tick,
            config=adv,
            existing_mandates=existing if existing else None,
            trade_memory=mem_view,
            broken_fleet_ids=broken_ids,
            shallow_port_ids=shallow_ports,
            lighterage_extra_stay_ticks=lt_extra_stay,
            lighterage_fee_per_deep_cap=lt_fee_per_cap,
        )
        for fid, new_m in new_mandates.items():
            old_m = self._mandates.get(fid)
            self._mandates[fid] = new_m
            if (
                old_m is None
                or old_m.loop_ports != new_m.loop_ports
                or old_m.role is not new_m.role
                or fid in broken_ids
            ):
                self._liner_unprofitable_streak.pop(fid, None)
                self._liner_last_fail_mark.pop(fid, None)
                self._idle_next_check_tick.pop(fid, None)
        self._last_owner_fleet_counts[owner_id] = len(fleets)
        if owner_id in self._broken_liner_fleets:
            for fid in new_mandates:
                self._broken_liner_fleets[owner_id].discard(fid)
        self._advisor_reviews_run += 1
        return new_mandates

    def _has_burn_memory_for_owner(self, owner_account: AccountId) -> bool:
        adv = self._advisor_config
        if adv is None or not adv.enabled or not adv.enable_burn_memory:
            return False
        return bool(self._burn_memory.get(self._owner_key_from_account(owner_account)))

    def _record_burn_event(
        self,
        *,
        owner_account: AccountId,
        port_id: str,
        good_id: str,
        current_tick: int,
        severity: Fraction = Fraction(1, 1),
    ) -> None:
        adv = self._advisor_config
        if adv is None or not adv.enabled or not adv.enable_burn_memory:
            return
        owner_key = self._owner_key_from_account(owner_account)
        book = self._burn_memory.setdefault(owner_key, {})
        book[(port_id, good_id)] = FleetBurnRecord(
            port_id=port_id,
            good_id=good_id,
            last_burn_tick=current_tick,
            severity=severity,
        )
        self._burn_memory_records_logged += 1

    def _route_burn_multiplier(
        self,
        fleet: Fleet,
        dest_id: str,
        good_ids: Iterable[str],
        current_tick: int,
    ) -> Fraction:
        adv = self._advisor_config
        if adv is None or not adv.enabled or not adv.enable_burn_memory:
            return Fraction(1, 1)
        owner_key = self._owner_key_from_account(fleet.owner_account)
        records = self._burn_memory.get(owner_key)
        if not records:
            return Fraction(1, 1)
        goods = tuple(good_ids)
        if not goods:
            return Fraction(1, 1)
        if all((dest_id, gid) not in records for gid in goods):
            return Fraction(1, 1)
        mem = MerchantTradeMemoryView(records_by_key=records)
        total = Fraction(0)
        for gid in goods:
            total += mem.burn_multiplier(
                dest_id, gid, current_tick=current_tick, config=adv
            )
        return total / Fraction(len(goods), 1)

    def _route_burn_multiplier_float(
        self,
        fleet: Fleet,
        dest_id: str,
        good_ids: Iterable[str],
        current_tick: int,
    ) -> float:
        adv = self._advisor_config
        if adv is None or not adv.enabled or not adv.enable_burn_memory:
            return 1.0
        owner_key = self._owner_key_from_account(fleet.owner_account)
        records = self._burn_memory.get(owner_key)
        if not records:
            return 1.0
        horizon_ticks = adv.burn_memory_horizon_days * adv.ticks_per_day
        if horizon_ticks <= 0:
            return 1.0
        disc_f = float(adv.burn_initial_discount_ratio)
        total_f = 0.0
        cnt = 0
        for gid in good_ids:
            cnt += 1
            rec = records.get((dest_id, gid))
            if rec is None:
                total_f += 1.0
                continue
            age_ticks = current_tick - rec.last_burn_tick
            if age_ticks < 0 or age_ticks >= horizon_ticks:
                total_f += 1.0
                continue
            floor_r = 1.0 - (1.0 - disc_f) * float(rec.severity)
            if floor_r < 0.0:
                floor_r = 0.0
            if floor_r >= 1.0:
                total_f += 1.0
            else:
                total_f += floor_r + (1.0 - floor_r) * (age_ticks / float(horizon_ticks))
        return (total_f / cnt) if cnt > 0 else 1.0

    def _active_liner_mandate(self, fleet_id: str) -> FleetMandate | None:
        adv = self._advisor_config
        if adv is None or not adv.enabled or not adv.enable_liner_loops:
            return None
        mandate = self._mandates.get(fleet_id)
        if mandate is None:
            return None
        if mandate.role not in (
            MandateRole.STAPLE_FEEDER_LOOP,
            MandateRole.TRUNK_TRADE_LOOP,
        ):
            return None
        if len(mandate.loop_ports) < 2:
            return None
        return mandate

    def _liner_target_ports(
        self,
        *,
        world: MultiCityWorld,
        port_id: str,
        mandate: FleetMandate,
    ) -> tuple[str, str, bool] | None:
        loop = mandate.loop_ports
        n_stops = len(loop)
        if n_stops < 2:
            return None
        if port_id in loop:
            idx = loop.index(port_id)
            return (
                loop[(idx + 1) % n_stops],
                loop[(idx + 2) % n_stops],
                False,
            )
        best_entry_idx: int | None = None
        best_dist: Fraction | None = None
        for idx, cand_port in enumerate(loop):
            try:
                route = world.sea_chart.shortest_route(port_id, cand_port)
            except RouteNotFoundError:
                continue
            d = route.total_distance_cells
            if best_dist is None or d < best_dist:
                best_dist = d
                best_entry_idx = idx
        if best_entry_idx is None:
            return None
        return (
            loop[best_entry_idx],
            loop[(best_entry_idx + 1) % n_stops],
            True,
        )

    def _fetch_liner_intel_subset(
        self,
        world: MultiCityWorld,
        *,
        fleet: Fleet,
        port_id: str,
        target_port_ids: Iterable[str],
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        seen: set[str] = set()
        needed: list[str] = []
        for cid in (port_id, *target_port_ids):
            if cid and cid not in seen:
                seen.add(cid)
                needed.append(cid)
        return {
            cid: self._fetch_city_intel(
                world,
                cid,
                fleet=fleet,
                port_id=port_id,
                current_tick=current_tick,
            )
            for cid in needed
        }

    def _reset_liner_failure(self, fleet_id: str) -> None:
        self._liner_unprofitable_streak.pop(fleet_id, None)
        self._liner_last_fail_mark.pop(fleet_id, None)

    def _try_dispatch_liner(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        mandate: FleetMandate,
        existing_intel: dict[str, CityMarketIntel] | None = None,
    ) -> bool:
        """L1 班輪 O(1) 執行：只抓 2～3 港情報並對指定環線下站執行精算／合法空跑／跳站。"""
        targets = self._liner_target_ports(
            world=world, port_id=port_id, mandate=mandate
        )
        if targets is None:
            return False
        next_stop, after_next, is_smooth_entry = targets
        fid = fleet.fleet_id
        stats = self._get_fleet_stats(fleet)
        self._planned_returns.pop(fid, None)
        self._planned_reposition_buys.pop(fid, None)

        timings = self._phase_timings
        t_fetch = time.perf_counter() if timings is not None else 0.0
        if existing_intel is not None and port_id in existing_intel and next_stop in existing_intel and after_next in existing_intel:
            raw_sub = existing_intel
        else:
            raw_sub = self._fetch_liner_intel_subset(
                world,
                fleet=fleet,
                port_id=port_id,
                target_port_ids=(next_stop, after_next),
                current_tick=current_tick,
            )
        if timings is not None:
            elapsed = time.perf_counter() - t_fetch
            # handle_docked_trader_fleet 目前在 tick_trader_route_eval_buy，扣除切換時間記至 intel_fetch
            timings["tick_trader_intel_fetch"] = (
                timings.get("tick_trader_intel_fetch", 0.0) + elapsed
            )
            timings["tick_trader_route_eval_buy"] = (
                timings.get("tick_trader_route_eval_buy", 0.0) - elapsed
            )

        if port_id not in raw_sub or next_stop not in raw_sub:
            return False

        if self._is_upgraded_mode(fleet):
            sell_intel, future_buy_intel = _build_projected_intel_maps(
                world=world,
                raw_intel=raw_sub,
                exclude_fleet_id=fid,
                config=self._config,
                planned_returns=self._planned_returns,
                planned_reposition_buys=self._planned_reposition_buys,
                owner_account=fleet.owner_account,
            )
        else:
            sell_intel = raw_sub
            future_buy_intel = raw_sub

        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        rem_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        available_cash = world.ledger.balance_of(fleet.owner_account)
        unlimited_cash = world.ledger.trader_allow_negative_buy
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        money_scale = world.config.money_scale
        proj_ratio = self._config.voyage_consumption_projection_ratio
        proj_ratio_f = self._config._voyage_proj_ratio_f  # noqa: SLF001
        home_id = fleet.home_port_id
        rem_f = float(rem_space)
        cap_f = float(fleet.total_cargo_capacity)
        cash_f = float(available_cash.to_fraction())
        per_good_f = self._get_per_good_spaces_float(world)
        def_sp_f = float(world.config.default_good_cargo_space)
        eff_speed = world.fleet_effective_speed(fleet)

        # 1. 優先檢驗現行環線下站 port_id -> next_stop
        t_next: int | None = None
        try:
            r_next = world.sea_chart.shortest_route(port_id, next_stop)
            t_next = compute_voyage_ticks(
                r_next.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
        except RouteNotFoundError:
            t_next = None

        lt_ext_next = 0
        lt_fee_next_raw = 0
        lt_fee_next_f = 0.0
        if t_next is not None:
            lt_ext_next, lt_fee_next_raw = self._lighterage_penalty_for(
                world, fleet, next_stop
            )
            lt_fee_next_f = lt_fee_next_raw / float(money_scale)

        max_goods = self._max_goods_per_dispatch_for_fleet(world, fleet)
        if t_next is not None and not self._leftover_would_expire_en_route(
            max_leftover_age, t_next
        ):
            v_next_f = (
                (t_next / float(tpd)) * proj_ratio_f if proj_ratio_f > 0.0 else 0.0
            )
            est_primary, qr_prim, _, _ = _fast_screen_route_float_detail(
                origin_intel=raw_sub[port_id],
                dest_intel=sell_intel[next_stop],
                remaining_cargo_space=rem_f,
                available_cash_float=cash_f,
                unlimited_cash=unlimited_cash,
                per_good_spaces_float=per_good_f,
                default_space_float=def_sp_f,
                leftover_goods=leftovers,
                config=self._config,
                voyage_days_float=v_next_f,
                skip_threshold=True,
                max_goods_per_dispatch=max_goods,
            )
            self._quick_reject_skips += qr_prim
            if (est_primary - lt_fee_next_f) > 0.0:
                primary_plan = plan_trade_route(
                    origin_intel=raw_sub[port_id],
                    dest_intel=sell_intel[next_stop],
                    travel_ticks=t_next,
                    remaining_cargo_space=rem_space,
                    available_cash=available_cash,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces=world.config.per_good_cargo_spaces,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                    leftover_goods=leftovers,
                    config=self._config,
                    port_min_stay_ticks=stay,
                    ticks_per_day=tpd,
                    dest_lighterage_extra_ticks=lt_ext_next,
                    dest_lighterage_fee_raw=lt_fee_next_raw,
                    max_goods_per_dispatch=max_goods,
                )
                if primary_plan.qualifies:
                    is_prev = False
                    if home_id is not None and next_stop == home_id:
                        v_days = (
                            Fraction(t_next, tpd) * proj_ratio
                            if proj_ratio > 0
                            else Fraction(0)
                        )
                        goods_del = {g for g, _ in primary_plan.buy_quantities} | {
                            g for g, _ in primary_plan.dest_leftover_sold
                        }
                        _, is_prev = self._home_port_priority_multiplier(
                            sell_intel[next_stop],
                            goods_del,
                            urgent_voyage_days=v_days,
                            arrival_voyage_days=Fraction(t_next, tpd),
                        )
                    if self._execute_outbound_plan(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        plan=primary_plan,
                        was_preventive_restock=is_prev,
                    ):
                        self._reset_liner_failure(fid)
                        self._liner_trade_dispatches += 1
                        stats.liner_trade_dispatches += 1
                        return True

        # 2. 合法空跑補貨／拉糧：船艙潔淨無餘貨時，評估 port_id ->(空) next_stop ->(滿) after_next
        if (
            not leftovers
            and t_next is not None
            and after_next != next_stop
            and next_stop in future_buy_intel
            and after_next in sell_intel
        ):
            try:
                r_na = world.sea_chart.shortest_route(next_stop, after_next)
                t_na = compute_voyage_ticks(
                    r_na.total_distance_cells,
                    eff_speed,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
            except RouteNotFoundError:
                t_na = None
            if t_na is not None:
                lt_ext_after, lt_fee_after_raw = self._lighterage_penalty_for(
                    world, fleet, after_next
                )
                lt_fee_after_f = lt_fee_after_raw / float(money_scale)
                proj_ticks_na = t_next + stay + lt_ext_next + t_na
                v_na_f = (
                    (proj_ticks_na / float(tpd)) * proj_ratio_f
                    if proj_ratio_f > 0.0
                    else 0.0
                )
                est_next, qr_next, _, _ = _fast_screen_route_float_detail(
                    origin_intel=future_buy_intel[next_stop],
                    dest_intel=sell_intel[after_next],
                    remaining_cargo_space=cap_f,
                    available_cash_float=max(0.0, cash_f - lt_fee_next_f),
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_float=per_good_f,
                    default_space_float=def_sp_f,
                    leftover_goods=None,
                    config=self._config,
                    voyage_days_float=v_na_f,
                    max_goods_per_dispatch=max_goods,
                )
                self._quick_reject_skips += qr_next
                if (est_next - lt_fee_next_f - lt_fee_after_f) > 0.0:
                    avail_cash_next = Money(
                        raw=max(0, available_cash.raw - lt_fee_next_raw),
                        scale=money_scale,
                    )
                    next_plan = plan_trade_route(
                        origin_intel=future_buy_intel[next_stop],
                        dest_intel=sell_intel[after_next],
                        travel_ticks=t_na,
                        remaining_cargo_space=fleet.total_cargo_capacity,
                        available_cash=avail_cash_next,
                        unlimited_cash=unlimited_cash,
                        per_good_spaces=world.config.per_good_cargo_spaces,
                        default_good_cargo_space=world.config.default_good_cargo_space,
                        leftover_goods=None,
                        config=self._config,
                        port_min_stay_ticks=stay,
                        ticks_per_day=tpd,
                        projection_ticks=proj_ticks_na,
                        dest_lighterage_extra_ticks=lt_ext_after,
                        dest_lighterage_fee_raw=lt_fee_after_raw,
                        max_goods_per_dispatch=max_goods,
                    )
                    if (
                        next_plan.qualifies
                        and next_plan.buy_quantities
                        and (
                            next_plan.expected_net_profit.raw
                            - lt_fee_next_raw
                            - lt_fee_after_raw
                        )
                        > 0
                    ):
                        if home_id is not None and after_next == home_id:
                            self._planned_returns[fid] = (
                                home_id,
                                next_stop,
                                dict(next_plan.buy_quantities),
                            )
                        elif self._config.reposition_origin_reservation_ratio > 0:
                            self._planned_reposition_buys[fid] = (
                                after_next,
                                next_stop,
                                dict(next_plan.buy_quantities),
                            )
                        is_prev_repo = False
                        if home_id is not None and after_next == home_id:
                            v_days_na = (
                                Fraction(proj_ticks_na, tpd) * proj_ratio
                                if proj_ratio > 0
                                else Fraction(0)
                            )
                            _, is_prev_repo = self._home_port_priority_multiplier(
                                sell_intel[after_next],
                                (g for g, _ in next_plan.buy_quantities),
                                urgent_voyage_days=v_days_na,
                                arrival_voyage_days=Fraction(proj_ticks_na, tpd),
                            )
                        self._reset_liner_failure(fid)
                        self._liner_empty_reposition_dispatches += 1
                        stats.liner_empty_reposition_dispatches += 1
                        self._depart_fleet_tracked(
                            world=world,
                            fleet=fleet,
                            destination_port_id=next_stop,
                            current_tick=current_tick,
                            dispatch_kind="reposition",
                            was_preventive_restock=is_prev_repo,
                        )
                        return True

        # 3. 3 港環線允許跳站減損：若 P_i -> P_{i+1} 連空跑亦無利，改測 P_i -> P_{i+2}
        if (
            len(mandate.loop_ports) >= 3
            and not is_smooth_entry
            and after_next not in (port_id, next_stop)
            and after_next in sell_intel
        ):
            try:
                r_skip = world.sea_chart.shortest_route(port_id, after_next)
                t_skip = compute_voyage_ticks(
                    r_skip.total_distance_cells,
                    eff_speed,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
            except RouteNotFoundError:
                t_skip = None
            if t_skip is not None and not self._leftover_would_expire_en_route(
                max_leftover_age, t_skip
            ):
                lt_ext_skip, lt_fee_skip_raw = self._lighterage_penalty_for(
                    world, fleet, after_next
                )
                lt_fee_skip_f = lt_fee_skip_raw / float(money_scale)
                v_skip_f = (
                    (t_skip / float(tpd)) * proj_ratio_f if proj_ratio_f > 0.0 else 0.0
                )
                est_skip, qr_skip, _, _ = _fast_screen_route_float_detail(
                    origin_intel=raw_sub[port_id],
                    dest_intel=sell_intel[after_next],
                    remaining_cargo_space=rem_f,
                    available_cash_float=cash_f,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_float=per_good_f,
                    default_space_float=def_sp_f,
                    leftover_goods=leftovers,
                    config=self._config,
                    voyage_days_float=v_skip_f,
                    max_goods_per_dispatch=max_goods,
                )
                self._quick_reject_skips += qr_skip
                if (est_skip - lt_fee_skip_f) > 0.0:
                    skip_plan = plan_trade_route(
                        origin_intel=raw_sub[port_id],
                        dest_intel=sell_intel[after_next],
                        travel_ticks=t_skip,
                        remaining_cargo_space=rem_space,
                        available_cash=available_cash,
                        unlimited_cash=unlimited_cash,
                        per_good_spaces=world.config.per_good_cargo_spaces,
                        default_good_cargo_space=world.config.default_good_cargo_space,
                        leftover_goods=leftovers,
                        config=self._config,
                        port_min_stay_ticks=stay,
                        ticks_per_day=tpd,
                        dest_lighterage_extra_ticks=lt_ext_skip,
                        dest_lighterage_fee_raw=lt_fee_skip_raw,
                        max_goods_per_dispatch=max_goods,
                    )
                    if skip_plan.qualifies:
                        is_prev_skip = False
                        if home_id is not None and after_next == home_id:
                            v_days_s = (
                                Fraction(t_skip, tpd) * proj_ratio
                                if proj_ratio > 0
                                else Fraction(0)
                            )
                            goods_s = {g for g, _ in skip_plan.buy_quantities} | {
                                g for g, _ in skip_plan.dest_leftover_sold
                            }
                            _, is_prev_skip = self._home_port_priority_multiplier(
                                sell_intel[after_next],
                                goods_s,
                                urgent_voyage_days=v_days_s,
                                arrival_voyage_days=Fraction(t_skip, tpd),
                            )
                        if self._execute_outbound_plan(
                            world=world,
                            fleet=fleet,
                            port_id=port_id,
                            current_tick=current_tick,
                            plan=skip_plan,
                            was_preventive_restock=is_prev_skip,
                        ):
                            self._reset_liner_failure(fid)
                            self._liner_trade_dispatches += 1
                            stats.liner_trade_dispatches += 1
                            self._liner_skip_stop_dispatches += 1
                            stats.liner_skip_stop_dispatches += 1
                            return True

        return False

    def _record_liner_failure_and_maybe_replan(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> tuple[bool, int | None]:
        """記錄班輪無利停留，達停泊延遲與連續失敗站門檻後觸發單商號緊急重簽。"""
        adv = self._advisor_config
        if adv is None or not adv.enabled or not adv.enable_liner_circuit_breaker:
            return (False, None)
        fid = fleet.fleet_id
        delay_ticks = adv.broken_loop_replan_delay_ticks
        dock_anchor_tick = max(fleet.arrived_tick, fleet.repair_complete_tick)
        elapsed_stay = current_tick - dock_anchor_tick
        if elapsed_stay < delay_ticks:
            wake_tick = min(
                current_tick + self._effective_idle_recheck_ticks(),
                dock_anchor_tick + delay_ticks,
            )
            return (False, wake_tick)

        prev_mark = self._liner_last_fail_mark.get(fid)
        should_increment = (
            prev_mark is None
            or prev_mark[0] != port_id
            or prev_mark[1] != dock_anchor_tick
            or (current_tick - prev_mark[2])
            >= max(self._effective_idle_recheck_ticks(), delay_ticks)
        )
        if should_increment:
            self._liner_unprofitable_streak[fid] = (
                self._liner_unprofitable_streak.get(fid, 0) + 1
            )
            self._liner_last_fail_mark[fid] = (
                port_id,
                dock_anchor_tick,
                current_tick,
            )

        streak = self._liner_unprofitable_streak.get(fid, 0)
        if streak < adv.broken_consecutive_unprofitable_legs:
            return (False, None)

        owner_id = fleet.owner_account.entity_id
        tpd = world.config.ticks_per_day
        cooldown_ticks = adv.emergency_replan_cooldown_days * tpd
        last_replan = self._last_emergency_replan_tick.get(owner_id)
        if last_replan is not None and (current_tick - last_replan) < cooldown_ticks:
            return (False, None)

        self._broken_liner_fleets.setdefault(owner_id, set()).add(fid)
        self._last_emergency_replan_tick[owner_id] = current_tick
        self._review_single_owner_mandates(
            world,
            owner_id=owner_id,
            current_tick=current_tick,
        )
        self._liner_circuit_breaker_triggers += 1
        self._get_fleet_stats(fleet).liner_circuit_breaker_triggers += 1
        return (True, None)

    def _record_stop_loss_local_liquidation(
        self,
        *,
        fleet: Fleet,
        stats: _MutableFleetTelemetry,
        sold_qty_raw: int,
    ) -> None:
        self._stop_loss_local_liquidations += 1
        stats.stop_loss_local_liquidations += 1
        self._stop_loss_local_sold_qty_raw += sold_qty_raw
        stats.stop_loss_local_sold_qty_raw += sold_qty_raw
        if self._active_liner_mandate(fleet.fleet_id) is not None:
            self._liner_stop_loss_local_liquidations += 1
            stats.liner_stop_loss_local_liquidations += 1
            self._liner_stop_loss_local_sold_qty_raw += sold_qty_raw
            stats.liner_stop_loss_local_sold_qty_raw += sold_qty_raw
        elif self._advisor_enabled():
            self._roamer_stop_loss_local_liquidations += 1
            stats.roamer_stop_loss_local_liquidations += 1
            self._roamer_stop_loss_local_sold_qty_raw += sold_qty_raw
            stats.roamer_stop_loss_local_sold_qty_raw += sold_qty_raw

    def _accumulate_operating_net_from_ledger(
        self, world: MultiCityWorld
    ) -> None:
        """以 O(1) 增量游標累計尚未結算之各商會實質營運淨利，確保日終封存前完成游標推進。"""
        ledger = world.ledger
        total_seq = ledger.total_entry_count
        if self._exp_ledger_cursor >= total_seq:
            return
        pending = self._pending_review_operating_net_raw
        for entry in ledger.iter_entries_since(self._exp_ledger_cursor):
            cat = entry.category
            amt = entry.amount.raw
            if cat is MoneyFlowCategory.MARKET_TRADE:
                if entry.to_account.account_type is AccountType.TRADER:
                    pending[entry.to_account] = pending.get(entry.to_account, 0) + amt
                if entry.from_account.account_type is AccountType.TRADER:
                    pending[entry.from_account] = (
                        pending.get(entry.from_account, 0) - amt
                    )
            elif cat in (
                MoneyFlowCategory.TRADE_TAX,
                MoneyFlowCategory.CREW_WAGE,
                MoneyFlowCategory.SHIP_REPAIR,
                MoneyFlowCategory.HARBOR_LIGHTERAGE,
            ):
                if entry.from_account.account_type is AccountType.TRADER:
                    pending[entry.from_account] = (
                        pending.get(entry.from_account, 0) - amt
                    )
        self._exp_ledger_cursor = total_seq

    def _advance_recent_operating_net_by_trader(
        self, world: MultiCityWorld
    ) -> dict[AccountId, int]:
        """計算自上次擴編檢視起各商會的實質營運淨利（raw 整數，排除買船資本支出）。"""
        self._accumulate_operating_net_from_ledger(world)
        net_by_trader = dict(self._pending_review_operating_net_raw)
        self._pending_review_operating_net_raw.clear()
        return net_by_trader

    def review_fleet_expansions(
        self, world: MultiCityWorld, day_index: int
    ) -> int:
        """定期檢視高滿載散商船隊，依四道護欄擇優排入待擴編並為已在港船隊原地加掛或下單造船。"""
        exp_cfg = self._config.fleet_expansion
        if exp_cfg is None or not exp_cfg.enabled:
            return 0
        self._accumulate_operating_net_from_ledger(world)
        if day_index < 1 or (day_index % exp_cfg.review_interval_days) != 0:
            return 0

        self._last_review_operating_net_raw = (
            self._advance_recent_operating_net_by_trader(world)
        )
        self._pending_ship_expansion.clear()
        self._pending_expansion_approved_day.clear()

        sbm = world.shipbuilding_manager
        use_shipbuilding = sbm is not None and sbm.enabled

        excl = getattr(world, "official_staple_trader_ids", ())
        candidates_by_owner: dict[AccountId, list[tuple[Fraction, int, Fleet]]] = {}
        for fl in sorted(
            world.fleet_registry.list_fleets(), key=lambda f: f.fleet_id
        ):
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            if fl.owner_account.entity_id in excl:
                continue
            if not fl.ships[0].ship_type.is_ai_trade_ship:
                continue
            fid = fl.fleet_id
            if len(fl.ships) >= exp_cfg.max_ships_per_fleet:
                self._exp_window_trade_dispatches.pop(fid, None)
                self._exp_window_trade_load_sum.pop(fid, None)
                continue
            if use_shipbuilding:
                assert sbm is not None
                open_fl = sbm.open_orders_for_fleet_count(fid)
                if (
                    open_fl >= sbm.config.max_concurrent_orders_per_fleet
                    or (len(fl.ships) + open_fl) >= exp_cfg.max_ships_per_fleet
                ):
                    continue
            w_dep = self._exp_window_trade_dispatches.get(fid, 0)
            if w_dep < exp_cfg.min_trips_since_last_expansion:
                # 未達最低航次門檻者保留累計至下次檢視
                continue
            w_dep = self._exp_window_trade_dispatches.pop(fid, 0)
            w_load = self._exp_window_trade_load_sum.pop(fid, Fraction(0))
            if w_dep <= 0:
                continue
            avg_load = w_load / Fraction(w_dep, 1)
            if avg_load < exp_cfg.min_recent_trade_load_ratio:
                continue
            candidates_by_owner.setdefault(fl.owner_account, []).append(
                (avg_load, w_dep, fl)
            )

        added_now = 0
        for owner_acct in sorted(candidates_by_owner.keys()):
            if (
                exp_cfg.require_positive_recent_operating_profit
                and self._last_review_operating_net_raw.get(owner_acct, 0) <= 0
            ):
                continue
            slot_budget = exp_cfg.max_new_ships_per_trader_per_review
            if use_shipbuilding:
                assert sbm is not None
                open_owner = sbm.open_orders_for_owner_count(owner_acct)
                if open_owner >= sbm.config.max_concurrent_orders_per_trader:
                    continue
                slot_budget = min(
                    slot_budget,
                    sbm.config.max_concurrent_orders_per_trader - open_owner,
                )
            ranked = sorted(
                candidates_by_owner[owner_acct],
                key=lambda item: (-item[0], -item[1], item[2].fleet_id),
            )
            for _avg_load, _w_dep, fl in ranked[:slot_budget]:
                self._pending_ship_expansion.add(fl.fleet_id)
                self._pending_expansion_approved_day[fl.fleet_id] = day_index
                if fl.status is FleetStatus.DOCKED:
                    if use_shipbuilding and fl.is_repairing(world.current_tick):
                        continue
                    if self._try_execute_pending_ship_expansion(
                        world=world, fleet=fl, round_index=day_index
                    ):
                        added_now += 1
        self._accumulate_operating_net_from_ledger(world)
        return added_now

    def _can_afford_shipbuilding_order(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        cost_raw: int,
    ) -> bool:
        """檢核 L4C 造船預付現金、保留盈餘、近期營業淨利及含在途訂單總船數周轉安全墊。"""
        exp_cfg = self._config.fleet_expansion
        if exp_cfg is None or not exp_cfg.enabled or cost_raw <= 0:
            return False

        money_scale = world.config.money_scale
        current_balance = world.ledger.balance_of(fleet.owner_account)
        remaining_raw = current_balance.raw - cost_raw
        if remaining_raw < 0:
            return False

        initial_balance = world.ledger.initial_balance_of(fleet.owner_account)
        if exp_cfg.require_retained_earnings_only and remaining_raw < initial_balance.raw:
            return False

        if (
            exp_cfg.require_positive_recent_operating_profit
            and self._last_review_operating_net_raw.get(fleet.owner_account, 0) <= 0
        ):
            return False

        sbm = world.shipbuilding_manager
        open_owner_orders = (
            sbm.open_orders_for_owner_count(fleet.owner_account)
            if sbm is not None and sbm.enabled
            else 0
        )
        owner_total_ships = (
            sum(
                len(owner_fl.ships)
                for owner_fl in world.fleet_registry.list_fleets()
                if owner_fl.owner_account == fleet.owner_account
            )
            + open_owner_orders
        )
        initial_balance_frac = Fraction(initial_balance.raw, money_scale)
        reserve_base_frac = (
            max(exp_cfg.cash_reserve_after_purchase, initial_balance_frac)
            if exp_cfg.require_retained_earnings_only
            else exp_cfg.cash_reserve_after_purchase
        )
        required_reserve_frac = reserve_base_frac + (
            exp_cfg.working_capital_per_existing_ship
            * Fraction(owner_total_ships, 1)
        )
        reserve_money = Money.from_fraction(
            required_reserve_frac,
            money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        return remaining_raw >= reserve_money.raw

    def _try_execute_pending_shipbuilding_order(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        round_index: int,
        sbm: ShipbuildingManager,
    ) -> bool:
        """L4C 動態造船模式：保留擴編資格至靠泊合資格有空位且通過財力護欄之港口下單。"""
        fid = fleet.fleet_id
        if fid not in self._pending_ship_expansion:
            return False

        exp_cfg = self._config.fleet_expansion
        if exp_cfg is None or not exp_cfg.enabled:
            self._pending_ship_expansion.discard(fid)
            self._pending_expansion_approved_day.pop(fid, None)
            return False

        primary_ship_type = fleet.ships[0].ship_type
        open_fl = sbm.open_orders_for_fleet_count(fid)
        open_owner = sbm.open_orders_for_owner_count(fleet.owner_account)
        if (
            not primary_ship_type.is_ai_trade_ship
            or (len(fleet.ships) + open_fl) >= exp_cfg.max_ships_per_fleet
            or open_fl >= sbm.config.max_concurrent_orders_per_fleet
            or open_owner >= sbm.config.max_concurrent_orders_per_trader
        ):
            self._pending_ship_expansion.discard(fid)
            self._pending_expansion_approved_day.pop(fid, None)
            return False

        if (
            fleet.status is not FleetStatus.DOCKED
            or fleet.current_port_id is None
            or fleet.is_repairing(world.current_tick)
        ):
            return False

        port_id = fleet.current_port_id
        lt_mgr = world.harbor_lighterage_manager
        depth = (
            lt_mgr.harbor_depth_of(port_id)
            if lt_mgr is not None
            else HarborDepth.DEEP
        )
        eligible, _ = sbm.check_eligibility(
            port_id,
            primary_ship_type.ship_type_id,
            harbor_depth=depth,
        )
        if not eligible or not sbm.has_free_order_slot(port_id):
            return False

        approved_day = self._pending_expansion_approved_day.get(fid, round_index)
        wait_days = max(0, round_index - approved_day)
        liner_mandate = self._active_liner_mandate(fid)
        if liner_mandate is not None:
            eligible_loop_ports: list[str] = []
            for lp in liner_mandate.loop_ports:
                lp_depth = (
                    lt_mgr.harbor_depth_of(lp)
                    if lt_mgr is not None
                    else HarborDepth.DEEP
                )
                lp_ok, _ = sbm.check_eligibility(
                    lp,
                    primary_ship_type.ship_type_id,
                    harbor_depth=lp_depth,
                )
                if lp_ok:
                    eligible_loop_ports.append(lp)
            if eligible_loop_ports:
                if (
                    port_id not in eligible_loop_ports
                    and wait_days < sbm.config.order_seek_redirect_days
                ):
                    return False
                home_id = fleet.home_port_id
                if (
                    home_id is not None
                    and home_id in eligible_loop_ports
                    and port_id != home_id
                    and sbm.has_free_order_slot(home_id)
                    and wait_days < max(1, sbm.config.order_seek_redirect_days // 2)
                ):
                    return False

        quote = sbm.quote_order(
            port_id,
            primary_ship_type.ship_type_id,
            harbor_depth=depth,
        )
        if not self._can_afford_shipbuilding_order(
            world=world,
            fleet=fleet,
            cost_raw=quote.prepaid_price.raw,
        ):
            return False

        order = sbm.place_order(
            world=world,
            port_id=port_id,
            buyer_account=fleet.owner_account,
            ship_type_id=primary_ship_type.ship_type_id,
            target_fleet_id=fid,
            approved_day=approved_day,
            enforce_concurrent_limits=True,
            max_ships_per_fleet=exp_cfg.max_ships_per_fleet,
        )
        self._pending_ship_expansion.discard(fid)
        self._pending_expansion_approved_day.pop(fid, None)
        self._exp_window_trade_dispatches[fid] = 0
        self._exp_window_trade_load_sum[fid] = Fraction(0)

        stats = self._get_fleet_stats(fleet)
        stats.ship_purchase_spend_raw += order.prepaid_price_raw
        self._ship_purchase_spend_raw += order.prepaid_price_raw
        return True

    def _max_goods_per_dispatch_for_fleet(
        self, world: MultiCityWorld, fleet: Fleet
    ) -> int:
        """回傳民商自由跑商船隊之單艙最多混載貨種數；官督漕船、固定班輪與非宿敵一律回傳 0（不限）。"""
        if fleet.owner_account.account_type is not AccountType.TRADER:
            return 0
        oid = fleet.owner_account.entity_id
        excl = getattr(world, "official_staple_trader_ids", ())
        if oid in excl:
            return 0
        if hasattr(world, "_has_active_auto_route") and world._has_active_auto_route(fleet):  # noqa: SLF001
            return 0
        rfe = getattr(world, "rival_fleet_evolver", None)
        director = getattr(world, "rival_tycoon_director", None)
        rival_ids: set[str] = set()
        if rfe is not None:
            rival_ids.update(getattr(rfe, "active_rival_ids", ()))
        if director is not None:
            rival_ids.update(getattr(director, "active_rival_ids", ()))
        if oid not in rival_ids:
            return 0
        if rfe is not None and hasattr(rfe, "get_max_goods_per_dispatch"):
            return max(0, int(rfe.get_max_goods_per_dispatch()))
        if director is not None and hasattr(director, "get_max_goods_per_dispatch"):
            return max(0, int(director.get_max_goods_per_dispatch()))
        return 0

    def _try_redirect_fleet_to_port(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        dest_port_id: str,
        current_tick: int,
        existing_intel: Mapping[str, CityMarketIntel] | None = None,
    ) -> bool:
        """L4C 逾期導航領船／尋港造船（允許沿途順路載正毛利貨；無正毛利貨則直接空航前往）。"""
        if dest_port_id == port_id:
            return False
        try:
            sea_route = world.sea_chart.shortest_route(port_id, dest_port_id)
        except RouteNotFoundError:
            return False

        travel_ticks = compute_voyage_ticks(
            sea_route.total_distance_cells,
            world.fleet_effective_speed(fleet),
            min_voyage_ticks=world.config.min_voyage_ticks,
        )
        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        if self._leftover_would_expire_en_route(max_leftover_age, travel_ticks):
            return False

        if self._config.allow_reposition_piggyback_cargo:
            timings = self._phase_timings
            t_fetch = time.perf_counter() if timings is not None else 0.0
            if (
                existing_intel is not None
                and port_id in existing_intel
                and dest_port_id in existing_intel
            ):
                raw_sub: Mapping[str, CityMarketIntel] = existing_intel
            else:
                raw_sub = self._fetch_liner_intel_subset(
                    world,
                    fleet=fleet,
                    port_id=port_id,
                    target_port_ids=(dest_port_id,),
                    current_tick=current_tick,
                )
                if timings is not None:
                    elapsed = time.perf_counter() - t_fetch
                    timings["tick_trader_intel_fetch"] = (
                        timings.get("tick_trader_intel_fetch", 0.0) + elapsed
                    )
                    timings["tick_trader_route_eval_buy"] = (
                        timings.get("tick_trader_route_eval_buy", 0.0) - elapsed
                    )
            if port_id in raw_sub and dest_port_id in raw_sub:
                if self._is_upgraded_mode(fleet):
                    sell_intel, _ = _build_projected_intel_maps(
                        world=world,
                        raw_intel=raw_sub,
                        exclude_fleet_id=fleet.fleet_id,
                        config=self._config,
                        planned_returns=self._planned_returns,
                        planned_reposition_buys=self._planned_reposition_buys,
                        owner_account=fleet.owner_account,
                    )
                else:
                    sell_intel = dict(raw_sub)
                lt_ext, lt_fee_raw = self._lighterage_penalty_for(
                    world, fleet, dest_port_id
                )
                piggyback_plan = plan_trade_route(
                    origin_intel=raw_sub[port_id],
                    dest_intel=sell_intel[dest_port_id],
                    travel_ticks=travel_ticks,
                    remaining_cargo_space=fleet.remaining_cargo_space(
                        per_good_spaces=world.config.per_good_cargo_spaces,
                        default_space=world.config.default_good_cargo_space,
                    ),
                    available_cash=world.ledger.balance_of(fleet.owner_account),
                    unlimited_cash=world.ledger.trader_allow_negative_buy,
                    per_good_spaces=world.config.per_good_cargo_spaces,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                    leftover_goods=leftovers if leftovers else None,
                    config=self._config,
                    port_min_stay_ticks=self._score_stay_ticks(world),
                    ticks_per_day=world.config.ticks_per_day,
                    dest_lighterage_extra_ticks=lt_ext,
                    dest_lighterage_fee_raw=lt_fee_raw,
                    max_goods_per_dispatch=self._max_goods_per_dispatch_for_fleet(world, fleet),
                )
                if (
                    piggyback_plan.qualifies
                    and (
                        piggyback_plan.buy_quantities
                        or piggyback_plan.dest_leftover_sold
                    )
                    and piggyback_plan.expected_net_profit.raw > 0
                    and self._execute_outbound_plan(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        plan=piggyback_plan,
                        is_reposition_piggyback=True,
                    )
                ):
                    return True

        self._depart_fleet_tracked(
            world=world,
            fleet=fleet,
            destination_port_id=dest_port_id,
            current_tick=current_tick,
            dispatch_kind="reposition",
        )
        return True

    def _try_execute_pending_ship_expansion(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        round_index: int,
    ) -> bool:
        """若停港船隊已排入擴編名單且通過四道會計／產能護欄，即原地加掛同型船或向港口船塢下單造船。"""
        sbm = world.shipbuilding_manager
        if sbm is not None and sbm.enabled:
            return self._try_execute_pending_shipbuilding_order(
                world=world,
                fleet=fleet,
                round_index=round_index,
                sbm=sbm,
            )

        fid = fleet.fleet_id
        if fid not in self._pending_ship_expansion:
            return False
        self._pending_ship_expansion.discard(fid)

        exp_cfg = self._config.fleet_expansion
        if exp_cfg is None or not exp_cfg.enabled:
            return False
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            return False
        if len(fleet.ships) >= exp_cfg.max_ships_per_fleet:
            return False

        primary_ship_type = fleet.ships[0].ship_type
        if not primary_ship_type.is_ai_trade_ship:
            return False
        cost_frac = exp_cfg.ship_purchase_cost_by_type.get(
            primary_ship_type.ship_type_id
        )
        if cost_frac is None:
            cost_frac = primary_ship_type.effective_reference_price
        if cost_frac <= 0:
            return False

        money_scale = world.config.money_scale
        cost_money = Money.from_fraction(
            cost_frac, money_scale, rounding=MoneyRounding.CITY_RECEIVES
        )
        current_balance = world.ledger.balance_of(fleet.owner_account)
        remaining_raw = current_balance.raw - cost_money.raw
        if remaining_raw < 0:
            return False

        initial_balance = world.ledger.initial_balance_of(fleet.owner_account)
        if exp_cfg.require_retained_earnings_only:
            if remaining_raw < initial_balance.raw:
                return False

        if exp_cfg.require_positive_recent_operating_profit:
            if self._last_review_operating_net_raw.get(fleet.owner_account, 0) <= 0:
                return False

        owner_total_ships = sum(
            len(owner_fl.ships)
            for owner_fl in world.fleet_registry.list_fleets()
            if owner_fl.owner_account == fleet.owner_account
        )
        initial_balance_frac = Fraction(initial_balance.raw, money_scale)
        reserve_base_frac = (
            max(exp_cfg.cash_reserve_after_purchase, initial_balance_frac)
            if exp_cfg.require_retained_earnings_only
            else exp_cfg.cash_reserve_after_purchase
        )
        required_reserve_frac = (
            reserve_base_frac
            + exp_cfg.working_capital_per_existing_ship
            * Fraction(owner_total_ships, 1)
        )
        reserve_money = Money.from_fraction(
            required_reserve_frac,
            money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        if remaining_raw < reserve_money.raw:
            return False

        seq = self._added_ship_seq.get(fid, 0) + 1
        new_ship_id = f"{fid}_dyn_{seq:03d}"
        ship_hull_scale = (
            world.hull_repair_manager.config.hull_scale
            if world.hull_repair_manager is not None
            else fleet.ships[0].hull_scale
        )
        new_ship = Ship(
            ship_id=new_ship_id,
            ship_type=primary_ship_type,
            hull_scale=ship_hull_scale,
        )

        world.ledger.transfer(
            round_index,
            TransferSpec(
                category=MoneyFlowCategory.SHIP_PURCHASE,
                from_account=fleet.owner_account,
                to_account=MARS_POOL_ACCOUNT,
                amount=cost_money,
                nature=ExpenseNature.ACTIVE,
                memo=f"ship_purchase:{fid}:{new_ship_id}",
            ),
        )
        world.fleet_registry.add_ship_to_fleet(fid, new_ship)
        if world.accounting_engine is not None:
            world.accounting_engine.record_ship_purchase(
                owner_account=fleet.owner_account,
                fleet_id=fid,
                cost_raw=cost_money.raw,
            )
        self._added_ship_seq[fid] = seq
        crew_cnt = new_ship.effective_crew_count
        self._added_ship_crews[new_ship_id] = crew_cnt

        # 成功加船後立即重置該隊擴編視窗統計，須在新船數規模下重跑至少 min_trips_since_last_expansion 趟
        self._exp_window_trade_dispatches[fid] = 0
        self._exp_window_trade_load_sum[fid] = Fraction(0)

        stats = self._get_fleet_stats(fleet)
        stats.ships_added += 1
        stats.crew_added += crew_cnt
        stats.ship_purchase_spend_raw += cost_money.raw
        self._ships_added += 1
        self._crew_added += crew_cnt
        self._ship_purchase_spend_raw += cost_money.raw
        return True

    def _sell_fleet_cargo_at_port(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        good_id: str,
        max_qty: Quantity,
        min_mkt_price: Fraction,
        min_net_unit_price: Fraction,
    ) -> Quantity:
        """停港船隊優先向本港高價（同價優先）PortBuyOrder 交貨並無縫銜接開放市場賣出（§7.3, §8.1）。"""
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale
        if max_qty.raw <= 0:
            return Quantity.zero(qty_scale)

        city = world.get_city(port_id)
        local_market = city.market
        tau = local_market.effective_trade_tax_rate(fleet.owner_account)
        if tau >= Fraction(1, 1):
            return Quantity.zero(qty_scale)

        held = fleet.cargo_hold.quantity_of(good_id)
        if held.raw <= 0:
            return Quantity.zero(qty_scale)

        stats = self._get_fleet_stats(fleet)
        remaining = max_qty if max_qty <= held else held
        sold_raw = 0
        skipped_order_ids: set[str] = set()

        while remaining.raw > 0:
            top_order: PortBuyOrder | None = None
            top_order_price = Fraction(-1)
            if city.buy_order_book.has_orders_for_good(good_id):
                active_orders = city.buy_order_book.active_orders_for_good(
                    good_id, local_market, exclude_owner=fleet.owner_account
                )
                for cand in active_orders:
                    if cand.order_id in skipped_order_ids:
                        continue
                    eff_px = effective_buy_order_unit_price(cand, local_market)
                    if eff_px * (Fraction(1, 1) - tau) < min_net_unit_price:
                        continue
                    top_order = cand
                    top_order_price = eff_px
                    break

            cur_mkt_price = local_market.current_price(good_id)
            if (
                top_order is None or cur_mkt_price > top_order_price
            ) and cur_mkt_price >= min_mkt_price:
                mkt_limit = (
                    max(min_mkt_price, top_order_price)
                    if top_order is not None
                    else min_mkt_price
                )
                mkt_chunk = max_sell_qty_within_price_limit(
                    market=local_market,
                    good_id=good_id,
                    min_marginal_price=mkt_limit,
                    max_qty=remaining,
                )
                if mkt_chunk.raw > 0 and mkt_chunk.raw < held.raw:
                    whole_raw = (mkt_chunk.raw // qty_scale) * qty_scale
                    mkt_chunk = Quantity(raw=whole_raw, scale=qty_scale)
                if mkt_chunk.raw > 0:
                    quote = local_market.quote_sell(
                        good_id, mkt_chunk, counterparty=fleet.owner_account
                    )
                    if (
                        quote.counterparty_net_cash_delta.to_fraction()
                        >= mkt_chunk.to_fraction() * min_net_unit_price
                    ):
                        fleet_sell_to_market(
                            fleet=fleet,
                            market=local_market,
                            round_index=world.active_round_index,
                            good_id=good_id,
                            quantity=mkt_chunk,
                        )
                        stats.goods_sold_qty_raw += mkt_chunk.raw
                        sold_raw += mkt_chunk.raw
                        remaining = remaining - mkt_chunk
                        continue
                if top_order is None:
                    break

            if top_order is None:
                break

            deliver_qty = (
                remaining
                if remaining <= top_order.remaining_qty
                else top_order.remaining_qty
            )
            if top_order.owner_account.account_type in (AccountType.PLAYER, AccountType.GOV):
                avail_money_raw = max(
                    0, world.ledger.balance_of(top_order.owner_account).raw
                )
                eff = top_order_price
                if avail_money_raw <= 0 or eff.numerator <= 0:
                    skipped_order_ids.add(top_order.order_id)
                    continue
                max_aff_raw = (
                    (avail_money_raw + 1) * qty_scale * eff.denominator - 1
                ) // (eff.numerator * money_scale)
                capped_q: Quantity | None = None
                while max_aff_raw > 0:
                    cand_q = Quantity(
                        raw=min(deliver_qty.raw, max_aff_raw), scale=qty_scale
                    )
                    q_quote = city.buy_order_book.quote_delivery(
                        top_order.order_id,
                        cand_q,
                        local_market,
                        seller_account=fleet.owner_account,
                    )
                    if q_quote.gross_amount.raw <= avail_money_raw:
                        capped_q = cand_q
                        break
                    max_aff_raw = cand_q.raw - 1
                if capped_q is None or capped_q.raw <= 0:
                    skipped_order_ids.add(top_order.order_id)
                    continue
                deliver_qty = capped_q

            if deliver_qty.raw <= 0:
                skipped_order_ids.add(top_order.order_id)
                continue

            if min_net_unit_price > 0:
                d_quote = city.buy_order_book.quote_delivery(
                    top_order.order_id,
                    deliver_qty,
                    local_market,
                    seller_account=fleet.owner_account,
                )
                if (
                    d_quote.seller_net_cash_delta.to_fraction()
                    < deliver_qty.to_fraction() * min_net_unit_price
                ):
                    skipped_order_ids.add(top_order.order_id)
                    continue

            try:
                receipt = world.deliver_fleet_to_port_buy_order(
                    fleet_id=fleet.fleet_id,
                    order_id=top_order.order_id,
                    quantity=deliver_qty,
                )
            except InsufficientFundsError:
                skipped_order_ids.add(top_order.order_id)
                continue

            delivered_qty = receipt.quote.quantity
            stats.goods_sold_qty_raw += delivered_qty.raw
            stats.buy_order_deliveries += 1
            stats.buy_order_delivered_qty_raw += delivered_qty.raw
            self._buy_order_deliveries += 1
            sold_raw += delivered_qty.raw
            remaining = remaining - delivered_qty

        return Quantity(raw=sold_raw, scale=qty_scale)

    def fleet_telemetry_snapshot(self) -> dict[str, FleetAITelemetry]:
        """回傳目前所有已知散商船隊之不可變營運遙測快照。"""
        return {
            fid: self._fleet_stats[fid].to_frozen()
            for fid in sorted(self._fleet_stats.keys())
        }

    def record_external_ship_claim(
        self,
        fleet: Fleet | None,
        ship_id: str,
        crew_assigned: int,
    ) -> None:
        """冪等登記外部演化器（RivalFleetEvolver）領取之新造船隻與標準水手編制。"""
        if not ship_id or ship_id in self._added_ship_crews:
            return
        crew_c = max(0, int(crew_assigned))
        self._added_ship_crews[ship_id] = crew_c
        self._ships_added += 1
        self._crew_added += crew_c
        if fleet is not None:
            stats = self._get_fleet_stats(fleet)
            stats.ships_added += 1
            stats.crew_added += crew_c

    def _get_fleet_stats(self, fleet: Fleet) -> _MutableFleetTelemetry:
        stats = self._fleet_stats.get(fleet.fleet_id)
        if stats is None:
            stats = _MutableFleetTelemetry(
                fleet_id=fleet.fleet_id,
                home_port_id=fleet.home_port_id,
            )
            self._fleet_stats[fleet.fleet_id] = stats
        return stats

    def _is_upgraded_mode(self, fleet: Fleet) -> bool:
        return (
            fleet.home_port_id is not None
            or self._config.include_port_stay_in_score
            or self._config.compare_empty_reposition_against_local
            or self._config.in_transit_cargo_discount_ratio > 0
            or self._config.planned_return_reservation_ratio > 0
            or self._config.allow_reposition_piggyback_cargo
            or self._config.empty_reposition_vs_local_min_ratio > 1
            or self._config.reposition_origin_reservation_ratio > 0
            or self._config.same_owner_reservation_only
            or self._config.enable_freshness_risk_discount
            or self._config.enable_top_k_route_dispersion
            or self._config.enable_home_port_preventive_restock
        )

    def _fetch_all_intel(
        self,
        world: MultiCityWorld,
        *,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        if self._owner_aware_intel_provider is not None:
            owner_key = (
                f"{fleet.owner_account.account_type.value}:"
                f"{fleet.owner_account.entity_id}"
            )
            return self._owner_aware_intel_provider.get_all_trader_city_intel(
                world,
                observer_port_id=port_id,
                owner_account=owner_key,
                current_tick=current_tick,
            )
        return self._intel_provider.get_all_city_intel(
            world,
            observer_port_id=port_id,
            current_tick=current_tick,
        )

    def _fetch_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> CityMarketIntel:
        if self._owner_aware_intel_provider is not None:
            owner_key = (
                f"{fleet.owner_account.account_type.value}:"
                f"{fleet.owner_account.entity_id}"
            )
            res = self._owner_aware_intel_provider.get_trader_city_intel(
                world,
                city_id,
                observer_port_id=port_id,
                owner_account=owner_key,
                current_tick=current_tick,
            )
            if res is not None:
                return res
        return self._intel_provider.get_city_intel(
            world,
            city_id,
            observer_port_id=port_id,
            current_tick=current_tick,
        )

    def _freshness_confidence_multiplier(
        self,
        dest_intel: CityMarketIntel,
        current_tick: int,
        ticks_per_day: int,
    ) -> Fraction:
        """工具 1：依目的港情報年齡套用線性新鮮度風險折減倍率。"""
        if not self._config.enable_freshness_risk_discount:
            return Fraction(1, 1)
        if dest_intel.is_unknown_fallback:
            return self._config.freshness_min_confidence_ratio
        age_ticks = max(0, current_tick - dest_intel.observed_tick)
        if age_ticks <= 0:
            return Fraction(1, 1)
        horizon_ticks = self._config.freshness_discount_horizon_days * max(
            1, ticks_per_day
        )
        if age_ticks >= horizon_ticks:
            return self._config.freshness_min_confidence_ratio
        return Fraction(1, 1) - (
            (Fraction(1, 1) - self._config.freshness_min_confidence_ratio)
            * Fraction(age_ticks, horizon_ticks)
        )

    def _has_preventive_restock_need_at_dest(
        self,
        dest_intel: CityMarketIntel,
        good_ids: Iterable[str],
        *,
        arrival_voyage_days: Fraction = Fraction(0),
    ) -> bool:
        """工具 3：檢查待運往母港的貨物是否含現地零產出之貧民必需品且預估抵港庫存 <= 警戒天數。"""
        if (
            not self._config.enable_home_port_preventive_restock
            or not self._config.preventive_restock_good_ids
        ):
            return False
        threshold = self._config.preventive_restock_low_stock_days
        for gid in good_ids:
            if gid not in self._config.preventive_restock_good_ids:
                continue
            if dest_intel.local_production_of(gid) > 0:
                continue
            cons = dest_intel.consumption_of(gid)
            if cons <= 0:
                continue
            stock_frac = dest_intel.stock_of(gid).to_fraction()
            if arrival_voyage_days > 0:
                draw = dest_intel.net_daily_drawdown_of(gid) * arrival_voyage_days
                if draw > 0:
                    stock_frac = max(Fraction(0), stock_frac - draw)
            if (stock_frac / cons) <= threshold:
                return True
        return False

    def _home_port_priority_multiplier(
        self,
        dest_intel: CityMarketIntel,
        good_ids: Iterable[str],
        *,
        urgent_voyage_days: Fraction,
        arrival_voyage_days: Fraction,
    ) -> tuple[Fraction, bool]:
        """計算母港急貨或預防性補糧優先倍率（取較高者，避免雙重相乘放大）。"""
        goods_tuple = tuple(good_ids)
        base_mult = (
            self._config.home_port_return_priority_multiplier
            if self._config.home_port_return_priority_multiplier > 1
            and _has_urgent_band_at_dest(
                dest_intel, goods_tuple, voyage_days=urgent_voyage_days
            )
            else Fraction(1, 1)
        )
        needs_prev_restock = self._has_preventive_restock_need_at_dest(
            dest_intel,
            goods_tuple,
            arrival_voyage_days=arrival_voyage_days,
        )
        restock_mult = (
            self._config.preventive_restock_priority_multiplier
            if needs_prev_restock
            else Fraction(1, 1)
        )
        return (
            base_mult if base_mult >= restock_mult else restock_mult,
            needs_prev_restock,
        )

    def _select_dispersed_candidate_index(
        self,
        *,
        fleet_id: str,
        port_id: str,
        current_tick: int,
        salt: str,
        scores: list[Fraction],
    ) -> tuple[int, bool]:
        """工具 2：對前 Top-K 且達最高分最低比例門檻之候選路線，以確定性權重分流選擇索引。"""
        if (
            not self._config.enable_top_k_route_dispersion
            or self._config.dispersion_top_k <= 1
            or len(scores) <= 1
        ):
            return (0, False)
        best_score = scores[0]
        if best_score <= 0:
            return (0, False)
        min_score = best_score * self._config.dispersion_score_min_ratio
        eligible = [
            idx
            for idx in range(min(len(scores), self._config.dispersion_top_k))
            if scores[idx] >= min_score
        ]
        if len(eligible) <= 1:
            return (0, False)
        seed_raw = (
            f"{self._config.initial_stagger_seed}|{salt}|{fleet_id}|"
            f"{port_id}|{current_tick}"
        ).encode("utf-8")
        seed_int = int.from_bytes(
            hashlib.blake2b(seed_raw, digest_size=8).digest(),
            "big",
        )
        rng = random.Random(seed_int)
        weights = [float(scores[idx]) for idx in eligible]
        total_w = sum(weights)
        if total_w <= 0.0:
            return (0, False)
        pick = rng.uniform(0.0, total_w)
        acc = 0.0
        chosen = eligible[-1]
        for idx, weight in zip(eligible, weights):
            acc += weight
            if pick <= acc:
                chosen = idx
                break
        return (chosen, chosen != 0)

    def _score_stay_ticks(self, world: MultiCityWorld) -> int:
        return (
            world.config.port_min_stay_ticks
            if self._config.include_port_stay_in_score
            else 0
        )

    def _depart_fleet_tracked(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        destination_port_id: str,
        current_tick: int,
        dispatch_kind: str,
        is_reposition_piggyback: bool = False,
        expected_trade_profit_raw: int = 0,
        was_top_k_dispersed: bool = False,
        was_preventive_restock: bool = False,
    ) -> None:
        if fleet.in_combat or not fleet.has_min_crew_to_depart:
            return
        fid = fleet.fleet_id
        stats = self._get_fleet_stats(fleet)
        used_space = fleet.cargo_hold.used_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        cap = fleet.total_cargo_capacity
        load_ratio = used_space / cap if cap > 0 else Fraction(0)
        my_goods = set(fleet.cargo_hold.list_active_goods())
        others = 0
        same_good_counts: dict[str, int] = {}
        for other in world.fleet_registry.list_fleets():
            if (
                other.fleet_id != fid
                and other.voyage is not None
                and other.voyage.route.destination_port_id == destination_port_id
            ):
                others += 1
                if my_goods:
                    for gid in my_goods:
                        if other.cargo_hold.quantity_of(gid).raw > 0:
                            same_good_counts[gid] = same_good_counts.get(gid, 0) + 1
        others_same_good = max(same_good_counts.values(), default=0)

        if (
            stats.last_dispatch_kind == "reposition"
            and dispatch_kind == "reposition"
        ):
            stats.chained_empty_repositions += 1
        stats.last_dispatch_kind = dispatch_kind
        stats.total_departures += 1
        stats.sum_departure_load_ratio += load_ratio
        if others > stats.max_other_fleets_same_dest:
            stats.max_other_fleets_same_dest = others
        if others >= HERD_CONGESTION_FLEET_THRESHOLD:
            stats.departures_with_3plus_en_route += 1
        if others_same_good > stats.max_other_fleets_same_dest_good:
            stats.max_other_fleets_same_dest_good = others_same_good
        if others_same_good >= HERD_CONGESTION_FLEET_THRESHOLD:
            stats.departures_with_3plus_same_good_en_route += 1

        if was_top_k_dispersed:
            self._top_k_dispersed_dispatches += 1
            stats.top_k_dispersed_dispatches += 1
        if was_preventive_restock:
            self._preventive_restock_dispatches += 1
            stats.preventive_restock_dispatches += 1

        self._idle_next_check_tick.pop(fid, None)
        if dispatch_kind == "trade":
            self._trade_dispatches += 1
            stats.trade_dispatches += 1
            stats.sum_trade_load_ratio += load_ratio
            stats.sum_trade_cargo_space += used_space
            stats.expected_trade_profit_raw_total += expected_trade_profit_raw
            self._expected_trade_profit_raw_total += expected_trade_profit_raw
            self._exp_window_trade_dispatches[fid] = (
                self._exp_window_trade_dispatches.get(fid, 0) + 1
            )
            self._exp_window_trade_load_sum[fid] = (
                self._exp_window_trade_load_sum.get(fid, Fraction(0)) + load_ratio
            )
            if is_reposition_piggyback:
                stats.reposition_piggyback_dispatches += 1
        elif dispatch_kind == "reposition":
            self._reposition_dispatches += 1
            stats.empty_reposition_dispatches += 1
        elif dispatch_kind == "stop_loss_relocation":
            self._stop_loss_relocation_dispatches += 1
            stats.stop_loss_relocation_dispatches += 1
        else:
            raise ValueError(f"Unknown dispatch_kind: {dispatch_kind!r}")

        world.depart_fleet_with_hooks(
            fleet_id=fid,
            destination_port_id=destination_port_id,
            current_tick=current_tick,
        )

    def _ensure_initial_stagger_schedule(
        self, world: MultiCityWorld, current_tick: int
    ) -> None:
        if self._initial_stagger_initialized:
            return
        self._initial_stagger_initialized = True
        max_ticks = self._config.initial_stagger_max_ticks
        if max_ticks <= 1:
            return
        rng = random.Random(self._config.initial_stagger_seed)
        by_port: dict[str, list[Fleet]] = {}
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            if fl.current_port_id is None:
                continue
            by_port.setdefault(fl.current_port_id, []).append(fl)
        for pid in sorted(by_port.keys()):
            pool = list(range(max_ticks))
            rng.shuffle(pool)
            for idx, fl in enumerate(by_port[pid]):
                if idx > 0 and idx % max_ticks == 0:
                    rng.shuffle(pool)
                self._initial_start_tick[fl.fleet_id] = (
                    current_tick + pool[idx % max_ticks]
                )

    def _has_profitable_export_from_port(
        self,
        *,
        world: MultiCityWorld,
        port_id: str,
        good_id: str,
        all_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        local_intel = all_intel[port_id]
        local_buy_gross = (
            local_intel.spot_price_float(good_id) * local_intel._k_buy_float
        )
        if local_buy_gross <= 0.0:
            return False
        for dest_id, dest_intel in all_intel.items():
            if dest_id == port_id:
                continue
            dest_orders_f = dest_intel.buy_orders_float_of(good_id)
            if dest_intel.consumption_float(good_id) <= 0.0 and not dest_orders_f:
                continue
            try:
                world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            dest_sell_top = dest_intel.spot_price_float(good_id)
            if dest_orders_f and dest_orders_f[0][1] > dest_sell_top:
                dest_sell_top = dest_orders_f[0][1]
            if dest_sell_top * dest_intel._k_sell_float > local_buy_gross:
                return True
        return False

    def _is_cargo_overdue(self, age: CargoLotAge, current_tick: int) -> bool:
        return (
            age.hops_held >= self._config.max_cargo_hops
            or (current_tick - age.first_loaded_tick)
            >= self._config.max_cargo_hold_ticks
        )

    def _leftover_snapshot(
        self, fleet: Fleet
    ) -> dict[str, tuple[Quantity, Fraction, CargoLotAge]]:
        result: dict[str, tuple[Quantity, Fraction, CargoLotAge]] = {}
        for gid in fleet.cargo_hold.list_active_goods():
            qty = fleet.cargo_hold.quantity_of(gid)
            avg_cost = fleet.cargo_hold.avg_unit_cost_of(gid)
            age = fleet.cargo_hold.lot_age_of(gid)
            if qty.raw > 0 and age is not None:
                result[gid] = (qty, avg_cost, age)
        return result

    def _max_leftover_age_ticks(
        self,
        leftovers: Mapping[str, tuple[Quantity, Fraction, CargoLotAge]],
        current_tick: int,
    ) -> int | None:
        """回傳目前船艙所有剩貨中已持有最久的 tick 數；空艙回傳 None。"""
        if not leftovers:
            return None
        return max(
            current_tick - age.first_loaded_tick
            for _, _, age in leftovers.values()
        )

    def _leftover_would_expire_en_route(
        self, max_leftover_age_ticks: int | None, travel_ticks: int
    ) -> bool:
        """若帶剩貨走此航段到港時持倉時間將超過 max_cargo_hold_ticks，回傳 True。"""
        return (
            max_leftover_age_ticks is not None
            and (max_leftover_age_ticks + travel_ticks)
            > self._config.max_cargo_hold_ticks
        )

    def _find_best_outbound_plan_with_rank(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        origin_intel_map: Mapping[str, CityMarketIntel],
        dest_intel_map: Mapping[str, CityMarketIntel],
        apply_home_priority: bool,
    ) -> tuple[PlannedTradeRoute, Fraction, bool, bool] | None:
        if port_id not in origin_intel_map:
            return None
        origin_intel = origin_intel_map[port_id]
        remaining_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        proj_ratio = self._config.voyage_consumption_projection_ratio
        proj_ratio_f = self._config._voyage_proj_ratio_f  # noqa: SLF001
        home_id = fleet.home_port_id
        eff_speed = world.fleet_effective_speed(fleet)
        max_goods = self._max_goods_per_dispatch_for_fleet(world, fleet)

        reachable: list[tuple[str, int]] = []
        for dest_id in world.list_city_ids():
            if dest_id == port_id or dest_id not in dest_intel_map:
                continue
            try:
                sea_route: SeaRoute = world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            travel_ticks = compute_voyage_ticks(
                sea_route.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            if self._leftover_would_expire_en_route(max_leftover_age, travel_ticks):
                continue
            reachable.append((dest_id, travel_ticks))

        if not reachable:
            return None

        shortlisted: list[tuple[str, int]]
        count_quick_rejects_during_exact: bool
        shortlist_size = (
            self._advisor_config.roamer_exact_shortlist_size
            if self._advisor_config is not None and self._advisor_config.enabled
            else EXACT_SHORTLIST_SIZE
        )
        has_burn = self._has_burn_memory_for_owner(fleet.owner_account)
        if len(reachable) <= shortlist_size:
            shortlisted = reachable
            count_quick_rejects_during_exact = True
        else:
            rem_f = float(remaining_space)
            cash_f = float(available_cash.to_fraction())
            per_good_f = self._get_per_good_spaces_float(world)
            def_sp_f = float(world.config.default_good_cargo_space)
            money_scale_f = float(world.config.money_scale)

            scored: list[tuple[float, int, str, int]] = []
            for dest_id, travel_ticks in reachable:
                lt_ext, lt_fee_raw = self._lighterage_penalty_for(world, fleet, dest_id)
                lt_fee_f = lt_fee_raw / money_scale_f
                v_days_f = (travel_ticks / float(tpd)) * proj_ratio_f if proj_ratio_f > 0.0 else 0.0
                est_net, qr, est_buys, est_left_sold = _fast_screen_route_float_detail(
                    origin_intel=origin_intel,
                    dest_intel=dest_intel_map[dest_id],
                    remaining_cargo_space=rem_f,
                    available_cash_float=cash_f,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_float=per_good_f,
                    default_space_float=def_sp_f,
                    leftover_goods=leftovers,
                    config=self._config,
                    voyage_days_float=v_days_f,
                    max_goods_per_dispatch=max_goods,
                )
                self._quick_reject_skips += qr
                est_eff = est_net - lt_fee_f
                if est_eff > 0.0:
                    denom = travel_ticks + stay + lt_ext
                    conf_f = float(
                        self._freshness_confidence_multiplier(
                            dest_intel_map[dest_id], current_tick, tpd
                        )
                    )
                    rank_f = (est_eff * conf_f) / denom
                    if has_burn:
                        delivered_f = set(est_buys.keys()) | set(est_left_sold.keys())
                        rank_f *= self._route_burn_multiplier_float(
                            fleet, dest_id, delivered_f, current_tick
                        )
                    if (
                        apply_home_priority
                        and home_id is not None
                        and dest_id == home_id
                    ):
                        delivered = set(est_buys.keys()) | set(est_left_sold.keys())
                        v_days = Fraction(travel_ticks, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                        mult_exact, _ = self._home_port_priority_multiplier(
                            dest_intel_map[dest_id],
                            delivered,
                            urgent_voyage_days=v_days,
                            arrival_voyage_days=Fraction(travel_ticks, tpd),
                        )
                        rank_f *= float(mult_exact)
                    scored.append((-rank_f, travel_ticks, dest_id, travel_ticks))
            if not scored:
                return None
            scored.sort()
            shortlisted = [
                (dest_id, travel_ticks)
                for _, _, dest_id, travel_ticks in scored[:shortlist_size]
            ]
            count_quick_rejects_during_exact = False

        exact_cands: list[
            tuple[tuple[Fraction, Fraction, int, int], Fraction, PlannedTradeRoute, bool]
        ] = []
        for dest_id, travel_ticks in shortlisted:
            lt_ext, lt_fee_raw = self._lighterage_penalty_for(world, fleet, dest_id)
            plan = plan_trade_route(
                origin_intel=origin_intel,
                dest_intel=dest_intel_map[dest_id],
                travel_ticks=travel_ticks,
                remaining_cargo_space=remaining_space,
                available_cash=available_cash,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=leftovers,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext,
                dest_lighterage_fee_raw=lt_fee_raw,
                max_goods_per_dispatch=max_goods,
            )
            if count_quick_rejects_during_exact:
                self._quick_reject_skips += plan.quick_rejects
            if not plan.qualifies:
                continue
            conf_exact = self._freshness_confidence_multiplier(
                dest_intel_map[dest_id], current_tick, tpd
            )
            rank_score = plan.score_per_tick * conf_exact
            if has_burn:
                delivered_g = {g for g, _ in plan.buy_quantities} | {
                    g for g, _ in plan.dest_leftover_sold
                }
                rank_score *= self._route_burn_multiplier(
                    fleet, dest_id, delivered_g, current_tick
                )
            is_prev_restock = False
            if (
                apply_home_priority
                and home_id is not None
                and dest_id == home_id
            ):
                delivered_exact = {g for g, _ in plan.buy_quantities} | {
                    g for g, _ in plan.dest_leftover_sold
                }
                v_days = Fraction(travel_ticks, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                mult_exact, is_prev_restock = self._home_port_priority_multiplier(
                    dest_intel_map[dest_id],
                    delivered_exact,
                    urgent_voyage_days=v_days,
                    arrival_voyage_days=Fraction(travel_ticks, tpd),
                )
                rank_score *= mult_exact
            cand_key = (
                rank_score,
                plan.score_per_tick,
                plan.expected_net_profit.raw - lt_fee_raw,
                -plan.travel_ticks,
            )
            exact_cands.append((cand_key, rank_score, plan, is_prev_restock))

        if not exact_cands:
            return None
        exact_cands.sort(key=lambda c: c[0], reverse=True)
        chosen_idx, was_dispersed = self._select_dispersed_candidate_index(
            fleet_id=fleet.fleet_id,
            port_id=port_id,
            current_tick=current_tick,
            salt="outbound",
            scores=[c[1] for c in exact_cands],
        )
        _, chosen_rank, chosen_plan, chosen_prev_restock = exact_cands[chosen_idx]
        return (chosen_plan, chosen_rank, was_dispersed, chosen_prev_restock)

    def _find_best_outbound_plan(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        all_intel: Mapping[str, CityMarketIntel],
    ) -> PlannedTradeRoute | None:
        found = self._find_best_outbound_plan_with_rank(
            world=world,
            fleet=fleet,
            port_id=port_id,
            current_tick=current_tick,
            origin_intel_map=all_intel,
            dest_intel_map=all_intel,
            apply_home_priority=False,
        )
        return found[0] if found is not None else None

    def _find_best_reposition_candidate(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        buy_intel_map: Mapping[str, CityMarketIntel],
        sell_intel_map: Mapping[str, CityMarketIntel],
        fixed_final_dest_id: str | None = None,
        apply_home_priority: bool = False,
    ) -> tuple[str, str, PlannedTradeRoute, Fraction, bool] | None:
        total_capacity = fleet.total_cargo_capacity
        max_goods = self._max_goods_per_dispatch_for_fleet(world, fleet)
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        city_ids = world.list_city_ids()
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        proj_ratio = self._config.voyage_consumption_projection_ratio
        proj_ratio_f = self._config._voyage_proj_ratio_f  # noqa: SLF001
        home_id = fleet.home_port_id
        eff_speed = world.fleet_effective_speed(fleet)

        repo_pairs: list[tuple[str, int, str, int]] = []
        for x_id in city_ids:
            if x_id == port_id or x_id not in buy_intel_map:
                continue
            try:
                route_hx = world.sea_chart.shortest_route(port_id, x_id)
            except RouteNotFoundError:
                continue
            t_hx = compute_voyage_ticks(
                route_hx.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            y_candidates = (
                (fixed_final_dest_id,)
                if fixed_final_dest_id is not None
                else city_ids
            )
            for y_id in y_candidates:
                if y_id == x_id or y_id not in sell_intel_map:
                    continue
                try:
                    route_xy = world.sea_chart.shortest_route(x_id, y_id)
                except RouteNotFoundError:
                    continue
                t_xy = compute_voyage_ticks(
                    route_xy.total_distance_cells,
                    eff_speed,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
                repo_pairs.append((x_id, t_hx, y_id, t_xy))

        if not repo_pairs:
            return None

        shortlisted_repo: list[tuple[str, int, str, int]]
        count_qr_in_exact: bool
        has_burn = self._has_burn_memory_for_owner(fleet.owner_account)
        if len(repo_pairs) <= EXACT_SHORTLIST_SIZE:
            shortlisted_repo = repo_pairs
            count_qr_in_exact = True
        else:
            active_repo_pairs: list[tuple[str, int, str, int]] = repo_pairs
            if (
                bool(getattr(self._config, "perf_enabled", False))
                and bool(getattr(self._config, "perf_enable_fast_candidate_pruning", False))
                and len(repo_pairs) > REPO_PRUNE_TOP_PAIRS
            ):
                cap_space_micro = _bf_floor_mul_int(total_capacity, SCREEN_SPACE_SCALE)
                def_sp_micro = _bf_floor_mul_int(world.config.default_good_cargo_space, SCREEN_SPACE_SCALE)
                per_good_micro: dict[str, int] = {}
                if world.config.per_good_cargo_spaces is not None:
                    for pg_k, pg_v in world.config.per_good_cargo_spaces.items():
                        per_good_micro[pg_k] = _bf_floor_mul_int(pg_v, SCREEN_SPACE_SCALE)
                max_t_xy_by_y: dict[str, int] = {}
                for _, _, y_k, t_k in repo_pairs:
                    if y_k not in max_t_xy_by_y or t_k > max_t_xy_by_y[y_k]:
                        max_t_xy_by_y[y_k] = t_k
                qty_sc_p = world.config.qty_scale
                days_mul_p = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
                has_proj = proj_ratio.numerator > 0
                x_items_map: dict[str, list[tuple[str, int, int, int]]] = {}
                x_ka_map: dict[str, int] = {}
                y_top_map: dict[str, dict[str, int]] = {}
                y_kb_map: dict[str, int] = {}
                ub_cands: list[tuple[int, int, str, int, str, int]] = []
                for xp, t_hx_p, yp, t_xy_p in repo_pairs:
                    if xp not in x_items_map:
                        xi = buy_intel_map[xp]
                        x_list: list[tuple[str, int, int, int]] = []
                        for gx in xi.list_tradable_goods():
                            sax = xi.stock_of(gx).raw
                            if sax > 0:
                                pax = _intel_spot_s(xi, gx)
                                uspx = per_good_micro.get(gx, def_sp_micro)
                                sp_cap_x = min(cap_space_micro, (sax * uspx) // qty_sc_p)
                                if sp_cap_x > 0:
                                    x_list.append((gx, pax, uspx, sp_cap_x))
                        x_items_map[xp] = x_list
                        x_ka_map[xp] = _intel_k_buy_s(xi)
                    x_list_p = x_items_map[xp]
                    if not x_list_p:
                        continue
                    if yp not in y_top_map:
                        yi = sell_intel_map[yp]
                        kb_y = _intel_k_sell_s(yi)
                        y_kb_map[yp] = kb_y
                        y_dict: dict[str, int] = {}
                        if kb_y > 0:
                            max_v_s = (
                                _bf_floor_mul_int(Fraction(max_t_xy_by_y[yp] * SCREEN_DAYS_SCALE, tpd) * proj_ratio, 1)
                                if has_proj
                                else 0
                            )
                            for gy in yi.list_tradable_goods():
                                sby = yi.stock_of(gy).raw
                                sby_min = sby
                                if has_proj and max_v_s > 0:
                                    ddy = _intel_drawdown_sub(yi, gy)
                                    if ddy > 0:
                                        sby_min = max(0, sby - (ddy * max_v_s) // days_mul_p)
                                pby = _intel_spot_s(yi, gy)
                                if sby_min != sby and yi._is_five_band:  # noqa: SLF001
                                    pby = _eval_int_knots_py(_intel_knots_s(yi, gy), _intel_daily_sub(yi, gy), sby_min)
                                ord_y = _intel_buy_orders_s(yi, gy)
                                if ord_y and ord_y[0][1] > pby:
                                    pby = ord_y[0][1]
                                y_dict[gy] = pby
                        y_top_map[yp] = y_dict
                    kb_yp = y_kb_map[yp]
                    if kb_yp <= 0:
                        continue
                    ka_xp = x_ka_map[xp]
                    y_d_p = y_top_map[yp]
                    best_ub_total = 0
                    for gid_p, pa_p, usp_raw, sp_cap_p in x_list_p:
                        if gid_p not in y_d_p:
                            continue
                        pb_p = y_d_p[gid_p]
                        diff_p = pb_p * kb_yp - pa_p * ka_xp
                        if diff_p > 0:
                            usp_p = usp_raw if usp_raw > 1 else 1
                            g_ub = (diff_p * sp_cap_p) // usp_p
                            if g_ub > best_ub_total:
                                best_ub_total = g_ub
                    if best_ub_total > 0:
                        tot_tp = max(1, t_hx_p + stay + t_xy_p + stay)
                        ub_rate = best_ub_total // tot_tp
                        ub_cands.append((ub_rate, tot_tp, xp, t_hx_p, yp, t_xy_p))
                if not ub_cands:
                    return None
                ub_cands.sort(key=lambda r: (-r[0], r[1], r[2], r[4]))
                active_repo_pairs = [
                    (r[2], r[3], r[4], r[5]) for r in ub_cands[:REPO_PRUNE_TOP_PAIRS]
                ]
            cap_f = float(total_capacity)
            cash_f = float(available_cash.to_fraction())
            per_good_f = self._get_per_good_spaces_float(world)
            def_sp_f = float(world.config.default_good_cargo_space)
            money_scale_f = float(world.config.money_scale)
            scored_repo: list[tuple[float, int, str, int, str, int]] = []
            for x_id, t_hx, y_id, t_xy in active_repo_pairs:
                lt_ext_hx, lt_fee_hx_raw = self._lighterage_penalty_for(
                    world, fleet, x_id
                )
                lt_ext_xy, lt_fee_xy_raw = self._lighterage_penalty_for(
                    world, fleet, y_id
                )
                lt_fee_hx_f = lt_fee_hx_raw / money_scale_f
                lt_fee_xy_f = lt_fee_xy_raw / money_scale_f
                v_xy_f = (t_xy / float(tpd)) * proj_ratio_f if proj_ratio_f > 0.0 else 0.0
                est_net, qr, est_buys, _ = _fast_screen_route_float_detail(
                    origin_intel=buy_intel_map[x_id],
                    dest_intel=sell_intel_map[y_id],
                    remaining_cargo_space=cap_f,
                    available_cash_float=max(0.0, cash_f - lt_fee_hx_f),
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_float=per_good_f,
                    default_space_float=def_sp_f,
                    leftover_goods=None,
                    config=self._config,
                    voyage_days_float=v_xy_f,
                    max_goods_per_dispatch=max_goods,
                )
                self._quick_reject_skips += qr
                est_eff = est_net - lt_fee_hx_f - lt_fee_xy_f
                if est_eff > 0.0:
                    tot_t = t_hx + stay + lt_ext_hx + t_xy + stay + lt_ext_xy
                    conf_repo_f = float(
                        min(
                            self._freshness_confidence_multiplier(
                                buy_intel_map[x_id], current_tick, tpd
                            ),
                            self._freshness_confidence_multiplier(
                                sell_intel_map[y_id], current_tick, tpd
                            ),
                        )
                    )
                    rank_f = (est_eff * conf_repo_f) / tot_t
                    if has_burn:
                        rank_f *= self._route_burn_multiplier_float(
                            fleet, y_id, est_buys.keys(), current_tick
                        )
                    if (
                        apply_home_priority
                        and home_id is not None
                        and y_id == home_id
                    ):
                        v_xy_days = Fraction(t_xy, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                        mult_exact, _ = self._home_port_priority_multiplier(
                            sell_intel_map[y_id],
                            est_buys.keys(),
                            urgent_voyage_days=v_xy_days,
                            arrival_voyage_days=Fraction(t_hx + stay + lt_ext_hx + t_xy, tpd),
                        )
                        rank_f *= float(mult_exact)
                    scored_repo.append((-rank_f, tot_t, x_id, t_hx, y_id, t_xy))
            if not scored_repo:
                return None
            scored_repo.sort()
            shortlisted_repo = [
                (x_id, t_hx, y_id, t_xy)
                for _, _, x_id, t_hx, y_id, t_xy in scored_repo[:EXACT_SHORTLIST_SIZE]
            ]
            count_qr_in_exact = False

        best_x: str | None = None
        best_y: str | None = None
        best_plan_xy: PlannedTradeRoute | None = None
        best_rank_score = Fraction(0)
        best_prev_restock = False
        best_key: tuple[Fraction, Fraction, int, int] | None = None
        for x_id, t_hx, y_id, t_xy in shortlisted_repo:
            lt_ext_hx, lt_fee_hx_raw = self._lighterage_penalty_for(world, fleet, x_id)
            lt_ext_xy, lt_fee_xy_raw = self._lighterage_penalty_for(world, fleet, y_id)
            avail_cash_x = Money(
                raw=max(0, available_cash.raw - lt_fee_hx_raw),
                scale=world.config.money_scale,
            )
            plan_xy = plan_trade_route(
                origin_intel=buy_intel_map[x_id],
                dest_intel=sell_intel_map[y_id],
                travel_ticks=t_xy,
                remaining_cargo_space=total_capacity,
                available_cash=avail_cash_x,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=None,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext_xy,
                dest_lighterage_fee_raw=lt_fee_xy_raw,
                max_goods_per_dispatch=max_goods,
            )
            if count_qr_in_exact:
                self._quick_reject_skips += plan_xy.quick_rejects
            if not plan_xy.qualifies:
                continue
            eff_repo_net_raw = (
                plan_xy.expected_net_profit.raw - lt_fee_xy_raw - lt_fee_hx_raw
            )
            if eff_repo_net_raw <= 0:
                continue
            total_ticks = t_hx + stay + lt_ext_hx + t_xy + stay + lt_ext_xy
            raw_repo_score = Money(
                raw=eff_repo_net_raw, scale=world.config.money_scale
            ).to_fraction() / Fraction(total_ticks, 1)
            conf_repo = min(
                self._freshness_confidence_multiplier(
                    buy_intel_map[x_id], current_tick, tpd
                ),
                self._freshness_confidence_multiplier(
                    sell_intel_map[y_id], current_tick, tpd
                ),
            )
            rank_score = raw_repo_score * conf_repo
            if has_burn:
                rank_score *= self._route_burn_multiplier(
                    fleet,
                    y_id,
                    (g for g, _ in plan_xy.buy_quantities),
                    current_tick,
                )
            is_prev_restock = False
            if (
                apply_home_priority
                and home_id is not None
                and y_id == home_id
            ):
                v_xy_days = Fraction(t_xy, tpd) * proj_ratio if proj_ratio > 0 else Fraction(0)
                mult_exact, is_prev_restock = self._home_port_priority_multiplier(
                    sell_intel_map[y_id],
                    (g for g, _ in plan_xy.buy_quantities),
                    urgent_voyage_days=v_xy_days,
                    arrival_voyage_days=Fraction(t_hx + stay + lt_ext_hx + t_xy, tpd),
                )
                rank_score *= mult_exact
            cand_key = (
                rank_score,
                raw_repo_score,
                eff_repo_net_raw,
                -total_ticks,
            )
            if best_key is None or cand_key > best_key:
                best_x = x_id
                best_y = y_id
                best_plan_xy = plan_xy
                best_rank_score = rank_score
                best_prev_restock = is_prev_restock
                best_key = cand_key

        if best_x is None or best_y is None or best_plan_xy is None:
            return None
        return (best_x, best_y, best_plan_xy, best_rank_score, best_prev_restock)

    def _execute_outbound_plan(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        plan: PlannedTradeRoute,
        is_reposition_piggyback: bool = False,
        was_top_k_dispersed: bool = False,
        was_preventive_restock: bool = False,
    ) -> bool:
        market = world.get_city(port_id).market
        unlimited_cash = world.ledger.trader_allow_negative_buy
        qty_scale = world.config.qty_scale
        stats = self._get_fleet_stats(fleet)
        track_burn = (
            self._advisor_config is not None
            and self._advisor_config.enabled
            and self._advisor_config.enable_burn_memory
            and bool(plan.buy_quantities)
        )
        pre_buy_raw_by_good: dict[str, int] = (
            {
                gid: fleet.cargo_hold.quantity_of(gid).raw
                for gid, planned_qty in plan.buy_quantities
                if planned_qty.raw > 0
            }
            if track_burn
            else {}
        )

        bought_any = False
        for gid, planned_qty in plan.buy_quantities:
            if planned_qty.raw <= 0:
                continue
            stock_avail_raw = market.max_buyable_quantity(gid).raw
            rem_sp = fleet.remaining_cargo_space(
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_space=world.config.default_good_cargo_space,
            )
            unit_sp = resolve_good_cargo_space(
                gid,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_space=world.config.default_good_cargo_space,
            )
            space_avail_raw = _floor_fraction_to_int(
                (rem_sp / unit_sp) * Fraction(qty_scale, 1)
            )
            buy_raw = min(planned_qty.raw, stock_avail_raw, space_avail_raw)
            if buy_raw <= 0:
                continue
            buy_qty = Quantity(raw=buy_raw, scale=qty_scale)
            if not unlimited_cash:
                # 依即時餘額防守性上限夾制，確保不拋出餘額不足例外
                intel_live = CityMarketIntel(
                    city_id=port_id,
                    qty_scale=qty_scale,
                    money_scale=world.config.money_scale,
                    trade_tax_rate=market.trade_tax_rate,
                    price_model=market._price_model,  # noqa: SLF001
                    daily_consumption=market.pricing_reference_rate,
                    specialty_goods=frozenset(
                        {gid} if market.is_specialty(gid) else ()
                    ),
                    stocks_by_good={gid: market.max_buyable_quantity(gid)},
                    observed_tick=current_tick,
                )
                buy_qty = max_affordable_buy_qty_for_intel(
                    intel=intel_live,
                    good_id=gid,
                    max_qty=buy_qty,
                    available_balance=world.ledger.balance_of(fleet.owner_account),
                )
            if buy_qty.raw <= 0:
                continue
            whole_buy_raw = (buy_qty.raw // buy_qty.scale) * buy_qty.scale
            if whole_buy_raw <= 0:
                continue
            if whole_buy_raw != buy_qty.raw:
                buy_qty = Quantity(raw=whole_buy_raw, scale=buy_qty.scale)
            fleet_buy_from_market(
                fleet=fleet,
                market=market,
                round_index=world.active_round_index,
                current_tick=current_tick,
                good_id=gid,
                quantity=buy_qty,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
            )
            stats.goods_bought_qty_raw += buy_qty.raw
            stats.goods_bought_qty_raw_by_good[gid] = (
                stats.goods_bought_qty_raw_by_good.get(gid, 0) + buy_qty.raw
            )
            stats.goods_bought_space += buy_qty.to_fraction() * unit_sp
            bought_any = True

        # 防護：若非延遲餘貨計劃且實際一單位都沒買成且空艙，不空航誤出發
        if (
            plan.buy_quantities
            and not bought_any
            and not fleet.cargo_hold.list_active_goods()
        ):
            return False

        if track_burn and bought_any:
            bought_entries = tuple(
                (
                    gid,
                    after_raw - pre_raw,
                    fleet.cargo_hold.avg_unit_cost_of(gid),
                )
                for gid, pre_raw in pre_buy_raw_by_good.items()
                if (after_raw := fleet.cargo_hold.quantity_of(gid).raw) > pre_raw
            )
            if bought_entries:
                self._pending_leg_expectations[fleet.fleet_id] = (
                    plan.destination_port_id,
                    plan.expected_new_profit.raw,
                    bought_entries,
                )

        self._depart_fleet_tracked(
            world=world,
            fleet=fleet,
            destination_port_id=plan.destination_port_id,
            current_tick=current_tick,
            dispatch_kind="trade",
            is_reposition_piggyback=is_reposition_piggyback,
            expected_trade_profit_raw=plan.expected_net_profit.raw,
            was_top_k_dispersed=was_top_k_dispersed,
            was_preventive_restock=was_preventive_restock,
        )
        return True

    def _execute_reposition_plan(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        raw_intel: Mapping[str, CityMarketIntel],
        sell_intel: Mapping[str, CityMarketIntel],
        repo_res: tuple[str, str, PlannedTradeRoute, Fraction, bool],
    ) -> bool:
        """執行 7B 兩段式調度：登記目標產地預約，若首段順路有貨可賺錢則順路載貨前往。"""
        fid = fleet.fleet_id
        home_id = fleet.home_port_id
        x_id, y_id, plan_xy, _, repo_prev_restock = repo_res
        if home_id is not None and y_id == home_id and plan_xy.buy_quantities:
            self._planned_returns[fid] = (
                home_id,
                x_id,
                dict(plan_xy.buy_quantities),
            )
        elif (
            plan_xy.buy_quantities
            and self._config.reposition_origin_reservation_ratio > 0
        ):
            self._planned_reposition_buys[fid] = (
                y_id,
                x_id,
                dict(plan_xy.buy_quantities),
            )

        if (
            self._config.allow_reposition_piggyback_cargo
            and port_id in raw_intel
            and x_id in sell_intel
        ):
            try:
                route_ax = world.sea_chart.shortest_route(port_id, x_id)
            except RouteNotFoundError:
                route_ax = None
            if route_ax is not None:
                t_ax = compute_voyage_ticks(
                    route_ax.total_distance_cells,
                    world.fleet_effective_speed(fleet),
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
                lt_ext_ax, lt_fee_ax_raw = self._lighterage_penalty_for(
                    world, fleet, x_id
                )
                piggyback_plan = plan_trade_route(
                    origin_intel=raw_intel[port_id],
                    dest_intel=sell_intel[x_id],
                    travel_ticks=t_ax,
                    remaining_cargo_space=fleet.remaining_cargo_space(
                        per_good_spaces=world.config.per_good_cargo_spaces,
                        default_space=world.config.default_good_cargo_space,
                    ),
                    available_cash=world.ledger.balance_of(fleet.owner_account),
                    unlimited_cash=world.ledger.trader_allow_negative_buy,
                    per_good_spaces=world.config.per_good_cargo_spaces,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                    leftover_goods=None,
                    config=self._config,
                    port_min_stay_ticks=self._score_stay_ticks(world),
                    ticks_per_day=world.config.ticks_per_day,
                    dest_lighterage_extra_ticks=lt_ext_ax,
                    dest_lighterage_fee_raw=lt_fee_ax_raw,
                    max_goods_per_dispatch=self._max_goods_per_dispatch_for_fleet(world, fleet),
                )
                if piggyback_plan.qualifies and self._execute_outbound_plan(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    plan=piggyback_plan,
                    is_reposition_piggyback=True,
                ):
                    return True

        self._depart_fleet_tracked(
            world=world,
            fleet=fleet,
            destination_port_id=x_id,
            current_tick=current_tick,
            dispatch_kind="reposition",
            was_preventive_restock=repo_prev_restock,
        )
        return True

    def _try_dispatch_home_port(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        home_id: str,
        current_tick: int,
        raw_intel: Mapping[str, CityMarketIntel],
        sell_intel: Mapping[str, CityMarketIntel],
        future_buy_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        """母港停泊決策：評估「去程＋回程」往返綜合收益（允許去程空跑專程拉母港缺貨回賣，且不虧本）。"""
        fid = fleet.fleet_id
        max_goods = self._max_goods_per_dispatch_for_fleet(world, fleet)
        if home_id not in raw_intel or home_id not in sell_intel:
            return False
        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        is_hold_empty = not leftovers
        remaining_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        total_capacity = fleet.total_cargo_capacity
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        proj_ratio = self._config.voyage_consumption_projection_ratio
        proj_ratio_f = self._config._voyage_proj_ratio_f  # noqa: SLF001
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale

        rem_f = float(remaining_space)
        cap_f = float(total_capacity)
        cash_f = float(available_cash.to_fraction())
        per_good_f = self._get_per_good_spaces_float(world)
        def_sp_f = float(world.config.default_good_cargo_space)

        has_burn = self._has_burn_memory_for_owner(fleet.owner_account)
        eff_speed = world.fleet_effective_speed(fleet)
        scored_b: list[tuple[float, int, str, int, int | None]] = []
        for dest_id in world.list_city_ids():
            if (
                dest_id == home_id
                or dest_id not in sell_intel
                or dest_id not in future_buy_intel
            ):
                continue
            try:
                r_hb = world.sea_chart.shortest_route(home_id, dest_id)
            except RouteNotFoundError:
                continue
            t_hb = compute_voyage_ticks(
                r_hb.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            if self._leftover_would_expire_en_route(max_leftover_age, t_hb):
                continue
            t_bh: int | None = None
            try:
                r_bh = world.sea_chart.shortest_route(dest_id, home_id)
                t_bh = compute_voyage_ticks(
                    r_bh.total_distance_cells,
                    eff_speed,
                    min_voyage_ticks=world.config.min_voyage_ticks,
                )
            except RouteNotFoundError:
                t_bh = None

            lt_ext_hb, lt_fee_hb_raw = self._lighterage_penalty_for(world, fleet, dest_id)
            lt_fee_hb_f = lt_fee_hb_raw / float(money_scale)
            lt_ext_bh, lt_fee_bh_raw = (
                self._lighterage_penalty_for(world, fleet, home_id)
                if t_bh is not None
                else (0, 0)
            )
            lt_fee_bh_f = lt_fee_bh_raw / float(money_scale)

            v_hb_f = (t_hb / float(tpd)) * proj_ratio_f if proj_ratio_f > 0.0 else 0.0
            est_out, qr1, est_out_buys, est_out_left = _fast_screen_route_float_detail(
                origin_intel=raw_intel[home_id],
                dest_intel=sell_intel[dest_id],
                remaining_cargo_space=rem_f,
                available_cash_float=cash_f,
                unlimited_cash=unlimited_cash,
                per_good_spaces_float=per_good_f,
                default_space_float=def_sp_f,
                leftover_goods=leftovers,
                config=self._config,
                voyage_days_float=v_hb_f,
                max_goods_per_dispatch=max_goods,
            )
            self._quick_reject_skips += qr1
            est_out_eff = est_out - lt_fee_hb_f
            out_ok = est_out_eff > 0.0

            est_ret = 0.0
            est_ret_leg_eff = 0.0
            ret_alloc: dict[str, float] = {}
            ret_proj_t = 0
            if t_bh is not None:
                ret_proj_t = t_hb + stay + lt_ext_hb + t_bh
                v_ret_f = (
                    (ret_proj_t / float(tpd)) * proj_ratio_f
                    if proj_ratio_f > 0.0
                    else 0.0
                )
                est_ret, qr2, ret_alloc, _ = _fast_screen_route_float_detail(
                    origin_intel=future_buy_intel[dest_id],
                    dest_intel=sell_intel[home_id],
                    remaining_cargo_space=cap_f,
                    available_cash_float=max(
                        0.0, cash_f + (est_out_eff if out_ok else -lt_fee_hb_f)
                    ),
                    unlimited_cash=unlimited_cash,
                    per_good_spaces_float=per_good_f,
                    default_space_float=def_sp_f,
                    leftover_goods=None,
                    config=self._config,
                    voyage_days_float=v_ret_f,
                    max_goods_per_dispatch=max_goods,
                )
                self._quick_reject_skips += qr2
                est_ret_leg_eff = est_ret - lt_fee_bh_f
            ret_ok = (
                t_bh is not None
                and est_ret_leg_eff > 0.0
                and (out_ok or (is_hold_empty and (est_ret_leg_eff - lt_fee_hb_f) > 0.0))
            )

            conf_b_f = float(
                self._freshness_confidence_multiplier(
                    sell_intel[dest_id], current_tick, tpd
                )
            )
            conf_ret_b_f = float(
                self._freshness_confidence_multiplier(
                    future_buy_intel[dest_id], current_tick, tpd
                )
            )
            burn_out_f = (
                self._route_burn_multiplier_float(
                    fleet,
                    dest_id,
                    set(est_out_buys.keys()) | set(est_out_left.keys()),
                    current_tick,
                )
                if (has_burn and out_ok)
                else 1.0
            )
            burn_ret_f = (
                self._route_burn_multiplier_float(
                    fleet, home_id, ret_alloc.keys(), current_tick
                )
                if (has_burn and ret_ok)
                else 1.0
            )
            if ret_ok and t_bh is not None:
                ret_v_days = (
                    Fraction(ret_proj_t, tpd) * proj_ratio
                    if proj_ratio > 0
                    else Fraction(0)
                )
                ret_mult_exact, _ = self._home_port_priority_multiplier(
                    sell_intel[home_id],
                    ret_alloc.keys(),
                    urgent_voyage_days=ret_v_days,
                    arrival_voyage_days=Fraction(ret_proj_t, tpd),
                )
                ret_mult = float(ret_mult_exact)
                denom = float(t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh)
                if out_ok:
                    rank_f = (
                        est_out_eff * conf_b_f * burn_out_f
                        + est_ret_leg_eff * conf_ret_b_f * ret_mult * burn_ret_f
                    ) / denom
                else:
                    rank_f = (
                        est_ret_leg_eff * conf_ret_b_f * ret_mult * burn_ret_f
                        - lt_fee_hb_f
                    ) / denom
                if rank_f > 0.0:
                    scored_b.append((-rank_f, t_hb, dest_id, t_hb, t_bh))
            elif out_ok:
                rank_f = (est_out_eff * conf_b_f * burn_out_f) / float(
                    t_hb + stay + lt_ext_hb
                )
                scored_b.append((-rank_f, t_hb, dest_id, t_hb, t_bh))

        if not scored_b:
            return False

        scored_b.sort()
        shortlisted = scored_b[:ROUND_TRIP_SHORTLIST_SIZE]

        candidates: list[
            tuple[
                tuple[Fraction, int, int],
                str,
                PlannedTradeRoute,
                PlannedTradeRoute | None,
                bool,
                bool,
            ]
        ] = []

        for _, _, dest_id, t_hb, t_bh in shortlisted:
            lt_ext_hb, lt_fee_hb_raw = self._lighterage_penalty_for(world, fleet, dest_id)
            lt_ext_bh, lt_fee_bh_raw = (
                self._lighterage_penalty_for(world, fleet, home_id)
                if t_bh is not None
                else (0, 0)
            )
            out_plan = plan_trade_route(
                origin_intel=raw_intel[home_id],
                dest_intel=sell_intel[dest_id],
                travel_ticks=t_hb,
                remaining_cargo_space=remaining_space,
                available_cash=available_cash,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=leftovers,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext_hb,
                dest_lighterage_fee_raw=lt_fee_hb_raw,
                max_goods_per_dispatch=max_goods,
            )

            ret_plan: PlannedTradeRoute | None = None
            sell_h_after = sell_intel[home_id]
            ret_proj_t_exact = 0
            if t_bh is not None and (out_plan.qualifies or is_hold_empty):
                ret_proj_t_exact = t_hb + stay + lt_ext_hb + t_bh
                if out_plan.qualifies:
                    h_deltas = {g: -q.raw for g, q in out_plan.buy_quantities}
                    sell_h_after = _clone_intel_with_stock_deltas(
                        sell_intel[home_id], h_deltas
                    )
                    b_deltas = {g: q.raw for g, q in out_plan.buy_quantities}
                    for g, q in out_plan.dest_leftover_sold:
                        b_deltas[g] = b_deltas.get(g, 0) + q.raw
                    b_after = _clone_intel_with_stock_deltas(
                        future_buy_intel[dest_id], b_deltas
                    )
                    cash_at_b = Money(
                        raw=max(
                            0,
                            available_cash.raw
                            + out_plan.expected_new_profit.raw
                            + out_plan.expected_leftover_sell_net_raw
                            - lt_fee_hb_raw,
                        ),
                        scale=money_scale,
                    )
                    sold_left_map = dict(out_plan.dest_leftover_sold)
                    unsold_space = Fraction(0)
                    for gid, (q_l, _, _) in leftovers.items():
                        sold_q = sold_left_map.get(gid, Quantity.zero(qty_scale))
                        rem_raw = max(0, q_l.raw - sold_q.raw)
                        if rem_raw > 0:
                            u_sp = resolve_good_cargo_space(
                                gid,
                                per_good_spaces=world.config.per_good_cargo_spaces,
                                default_space=world.config.default_good_cargo_space,
                            )
                            unsold_space += (
                                Quantity(raw=rem_raw, scale=qty_scale).to_fraction()
                                * u_sp
                            )
                    ret_rem_space = max(Fraction(0), total_capacity - unsold_space)
                else:
                    b_after = future_buy_intel[dest_id]
                    cash_at_b = Money(
                        raw=max(0, available_cash.raw - lt_fee_hb_raw),
                        scale=money_scale,
                    )
                    ret_rem_space = total_capacity

                ret_plan = plan_trade_route(
                    origin_intel=b_after,
                    dest_intel=sell_h_after,
                    travel_ticks=t_bh,
                    remaining_cargo_space=ret_rem_space,
                    available_cash=cash_at_b,
                    unlimited_cash=unlimited_cash,
                    per_good_spaces=world.config.per_good_cargo_spaces,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                    leftover_goods=None,
                    config=self._config,
                    port_min_stay_ticks=stay,
                    ticks_per_day=tpd,
                    projection_ticks=ret_proj_t_exact,
                    dest_lighterage_extra_ticks=lt_ext_bh,
                    dest_lighterage_fee_raw=lt_fee_bh_raw,
                    max_goods_per_dispatch=max_goods,
                )

            conf_b = self._freshness_confidence_multiplier(
                sell_intel[dest_id], current_tick, tpd
            )
            conf_ret_b = self._freshness_confidence_multiplier(
                future_buy_intel[dest_id], current_tick, tpd
            )
            rank_score: Fraction
            total_net_raw: int
            rt_ticks: int
            is_empty_fetch = False
            is_prev_restock = False
            burn_out_ex = (
                self._route_burn_multiplier(
                    fleet,
                    dest_id,
                    {g for g, _ in out_plan.buy_quantities}
                    | {g for g, _ in out_plan.dest_leftover_sold},
                    current_tick,
                )
                if (has_burn and out_plan.qualifies)
                else Fraction(1, 1)
            )
            burn_ret_ex = (
                self._route_burn_multiplier(
                    fleet,
                    home_id,
                    (g for g, _ in ret_plan.buy_quantities),
                    current_tick,
                )
                if (has_burn and ret_plan is not None and ret_plan.qualifies)
                else Fraction(1, 1)
            )

            if (
                out_plan.qualifies
                and ret_plan is not None
                and ret_plan.qualifies
                and t_bh is not None
            ):
                ret_goods = tuple(g for g, _ in ret_plan.buy_quantities)
                ret_v_days_exact = (
                    Fraction(ret_proj_t_exact, tpd) * proj_ratio
                    if proj_ratio > 0
                    else Fraction(0)
                )
                mult, is_prev_restock = self._home_port_priority_multiplier(
                    sell_h_after,
                    ret_goods,
                    urgent_voyage_days=ret_v_days_exact,
                    arrival_voyage_days=Fraction(ret_proj_t_exact, tpd),
                )
                out_eff_raw = out_plan.expected_net_profit.raw - lt_fee_hb_raw
                ret_eff_raw = ret_plan.expected_net_profit.raw - lt_fee_bh_raw
                rt_ticks = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
                rank_score = (
                    Money(raw=out_eff_raw, scale=money_scale).to_fraction()
                    * conf_b
                    * burn_out_ex
                    + Money(raw=ret_eff_raw, scale=money_scale).to_fraction()
                    * conf_ret_b
                    * mult
                    * burn_ret_ex
                ) / Fraction(rt_ticks, 1)
                total_net_raw = out_eff_raw + ret_eff_raw
            elif out_plan.qualifies:
                rank_score = out_plan.score_per_tick * conf_b * burn_out_ex
                total_net_raw = out_plan.expected_net_profit.raw - lt_fee_hb_raw
                rt_ticks = t_hb + stay + lt_ext_hb
                ret_plan = None
            elif (
                not out_plan.qualifies
                and is_hold_empty
                and ret_plan is not None
                and ret_plan.qualifies
                and t_bh is not None
            ):
                ret_eff_raw = ret_plan.expected_net_profit.raw - lt_fee_bh_raw
                total_net_raw = ret_eff_raw - lt_fee_hb_raw
                if total_net_raw <= 0:
                    continue
                ret_goods = tuple(g for g, _ in ret_plan.buy_quantities)
                ret_v_days_exact = (
                    Fraction(ret_proj_t_exact, tpd) * proj_ratio
                    if proj_ratio > 0
                    else Fraction(0)
                )
                mult, is_prev_restock = self._home_port_priority_multiplier(
                    sell_h_after,
                    ret_goods,
                    urgent_voyage_days=ret_v_days_exact,
                    arrival_voyage_days=Fraction(ret_proj_t_exact, tpd),
                )
                rt_ticks = t_hb + stay + lt_ext_hb + t_bh + stay + lt_ext_bh
                rank_score = (
                    Money(raw=ret_eff_raw, scale=money_scale).to_fraction()
                    * conf_ret_b
                    * mult
                    * burn_ret_ex
                    - Money(raw=lt_fee_hb_raw, scale=money_scale).to_fraction()
                ) / Fraction(rt_ticks, 1)
                if rank_score <= 0:
                    continue
                is_empty_fetch = True
            else:
                continue

            key = (rank_score, total_net_raw, -rt_ticks)
            candidates.append(
                (key, dest_id, out_plan, ret_plan, is_empty_fetch, is_prev_restock)
            )

        if not candidates:
            return False

        candidates.sort(key=lambda c: c[0], reverse=True)
        chosen_idx, was_dispersed = self._select_dispersed_candidate_index(
            fleet_id=fid,
            port_id=home_id,
            current_tick=current_tick,
            salt="home_rt",
            scores=[c[0][0] for c in candidates],
        )
        _, chosen_dest, chosen_out, chosen_ret, is_empty_fetch, chosen_prev_restock = (
            candidates[chosen_idx]
        )
        if chosen_ret is not None and chosen_ret.buy_quantities:
            self._planned_returns[fid] = (
                home_id,
                chosen_dest,
                dict(chosen_ret.buy_quantities),
            )
        if is_empty_fetch:
            self._depart_fleet_tracked(
                world=world,
                fleet=fleet,
                destination_port_id=chosen_dest,
                current_tick=current_tick,
                dispatch_kind="reposition",
                was_top_k_dispersed=was_dispersed,
                was_preventive_restock=chosen_prev_restock,
            )
            return True

        dispatched = self._execute_outbound_plan(
            world=world,
            fleet=fleet,
            port_id=home_id,
            current_tick=current_tick,
            plan=chosen_out,
            was_top_k_dispersed=was_dispersed,
            was_preventive_restock=chosen_prev_restock,
        )
        if not dispatched:
            self._planned_returns.pop(fid, None)
        return dispatched

    def _try_dispatch_forced_2hop_return(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        home_id: str,
        current_tick: int,
        raw_intel: Mapping[str, CityMarketIntel],
        sell_intel: Mapping[str, CityMarketIntel],
        future_buy_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        """達遠航上限且無法直返母港賺錢時，尋找可賺錢的 A -> X -> H 兩段返家路徑。"""
        max_goods = self._max_goods_per_dispatch_for_fleet(world, fleet)
        fid = fleet.fleet_id
        if port_id not in raw_intel or home_id not in sell_intel:
            return False
        leftovers = self._leftover_snapshot(fleet)
        max_leftover_age = self._max_leftover_age_ticks(leftovers, current_tick)
        is_hold_empty = not leftovers
        remaining_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        total_capacity = fleet.total_cargo_capacity
        unlimited_cash = world.ledger.trader_allow_negative_buy
        available_cash = world.ledger.balance_of(fleet.owner_account)
        stay = self._score_stay_ticks(world)
        tpd = world.config.ticks_per_day
        proj_ratio_f = self._config._voyage_proj_ratio_f  # noqa: SLF001
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale

        rem_f = float(remaining_space)
        cap_f = float(total_capacity)
        cash_f = float(available_cash.to_fraction())
        per_good_f = self._get_per_good_spaces_float(world)
        def_sp_f = float(world.config.default_good_cargo_space)
        conf_h = self._freshness_confidence_multiplier(
            sell_intel[home_id], current_tick, tpd
        )
        eff_speed = world.fleet_effective_speed(fleet)

        scored_x: list[tuple[float, int, str, int, int]] = []
        for x_id in world.list_city_ids():
            if (
                x_id == port_id
                or x_id == home_id
                or x_id not in sell_intel
                or x_id not in future_buy_intel
            ):
                continue
            try:
                r_ax = world.sea_chart.shortest_route(port_id, x_id)
                r_xh = world.sea_chart.shortest_route(x_id, home_id)
            except RouteNotFoundError:
                continue
            t_ax = compute_voyage_ticks(
                r_ax.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            if self._leftover_would_expire_en_route(max_leftover_age, t_ax):
                continue
            t_xh = compute_voyage_ticks(
                r_xh.total_distance_cells,
                eff_speed,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            lt_ext_ax, lt_fee_ax_raw = self._lighterage_penalty_for(world, fleet, x_id)
            lt_ext_xh, lt_fee_xh_raw = self._lighterage_penalty_for(world, fleet, home_id)
            lt_fee_ax_f = lt_fee_ax_raw / float(money_scale)
            lt_fee_xh_f = lt_fee_xh_raw / float(money_scale)
            v_ax_f = (t_ax / float(tpd)) * proj_ratio_f if proj_ratio_f > 0.0 else 0.0
            est_ax, qr1, _, _ = _fast_screen_route_float_detail(
                origin_intel=raw_intel[port_id],
                dest_intel=sell_intel[x_id],
                remaining_cargo_space=rem_f,
                available_cash_float=cash_f,
                unlimited_cash=unlimited_cash,
                per_good_spaces_float=per_good_f,
                default_space_float=def_sp_f,
                leftover_goods=leftovers,
                config=self._config,
                voyage_days_float=v_ax_f,
                max_goods_per_dispatch=max_goods,
            )
            self._quick_reject_skips += qr1
            est_ax_eff = est_ax - lt_fee_ax_f
            ax_ok = est_ax_eff > 0.0
            if not ax_ok and not is_hold_empty:
                continue
            v_xh_f = (
                ((t_ax + stay + lt_ext_ax + t_xh) / float(tpd)) * proj_ratio_f
                if proj_ratio_f > 0.0
                else 0.0
            )
            est_xh, qr2, _, _ = _fast_screen_route_float_detail(
                origin_intel=future_buy_intel[x_id],
                dest_intel=sell_intel[home_id],
                remaining_cargo_space=cap_f,
                available_cash_float=max(
                    0.0, cash_f + (est_ax_eff if ax_ok else -lt_fee_ax_f)
                ),
                unlimited_cash=unlimited_cash,
                per_good_spaces_float=per_good_f,
                default_space_float=def_sp_f,
                leftover_goods=None,
                config=self._config,
                voyage_days_float=v_xh_f,
                max_goods_per_dispatch=max_goods,
            )
            self._quick_reject_skips += qr2
            est_xh_eff = est_xh - lt_fee_xh_f
            if est_xh_eff > 0.0:
                tot_t = t_ax + stay + lt_ext_ax + t_xh + stay + lt_ext_xh
                conf_ax_f = float(
                    self._freshness_confidence_multiplier(
                        sell_intel[x_id], current_tick, tpd
                    )
                )
                conf_xh_f = float(
                    min(
                        conf_h,
                        self._freshness_confidence_multiplier(
                            future_buy_intel[x_id], current_tick, tpd
                        ),
                    )
                )
                net_f = (
                    (est_ax_eff * conf_ax_f if ax_ok else -lt_fee_ax_f)
                    + est_xh_eff * conf_xh_f
                )
                if net_f > 0.0:
                    rank_f = net_f / float(tot_t)
                    scored_x.append((-rank_f, tot_t, x_id, t_ax, t_xh))

        if not scored_x:
            return False

        scored_x.sort()
        best: tuple[
            tuple[Fraction, int, int],
            str,
            PlannedTradeRoute | None,
            PlannedTradeRoute,
        ] | None = None
        for _, _, x_id, t_ax, t_xh in scored_x[:ROUND_TRIP_SHORTLIST_SIZE]:
            lt_ext_ax, lt_fee_ax_raw = self._lighterage_penalty_for(world, fleet, x_id)
            lt_ext_xh, lt_fee_xh_raw = self._lighterage_penalty_for(world, fleet, home_id)
            plan_ax = plan_trade_route(
                origin_intel=raw_intel[port_id],
                dest_intel=sell_intel[x_id],
                travel_ticks=t_ax,
                remaining_cargo_space=remaining_space,
                available_cash=available_cash,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=leftovers,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                dest_lighterage_extra_ticks=lt_ext_ax,
                dest_lighterage_fee_raw=lt_fee_ax_raw,
                max_goods_per_dispatch=max_goods,
            )
            if not plan_ax.qualifies and not is_hold_empty:
                continue

            if plan_ax.qualifies:
                x_deltas = {g: q.raw for g, q in plan_ax.buy_quantities}
                for g, q in plan_ax.dest_leftover_sold:
                    x_deltas[g] = x_deltas.get(g, 0) + q.raw
                x_after = _clone_intel_with_stock_deltas(future_buy_intel[x_id], x_deltas)
                cash_at_x = Money(
                    raw=max(
                        0,
                        available_cash.raw
                        + plan_ax.expected_new_profit.raw
                        + plan_ax.expected_leftover_sell_net_raw
                        - lt_fee_ax_raw,
                    ),
                    scale=money_scale,
                )
                sold_left = dict(plan_ax.dest_leftover_sold)
                unsold_sp = Fraction(0)
                for gid, (q_l, _, _) in leftovers.items():
                    sold_q = sold_left.get(gid, Quantity.zero(qty_scale))
                    rem_raw = max(0, q_l.raw - sold_q.raw)
                    if rem_raw > 0:
                        u_sp = resolve_good_cargo_space(
                            gid,
                            per_good_spaces=world.config.per_good_cargo_spaces,
                            default_space=world.config.default_good_cargo_space,
                        )
                        unsold_sp += (
                            Quantity(raw=rem_raw, scale=qty_scale).to_fraction() * u_sp
                        )
                xh_space = max(Fraction(0), total_capacity - unsold_sp)
            else:
                x_after = future_buy_intel[x_id]
                cash_at_x = Money(
                    raw=max(0, available_cash.raw - lt_fee_ax_raw), scale=money_scale
                )
                xh_space = total_capacity

            plan_xh = plan_trade_route(
                origin_intel=x_after,
                dest_intel=sell_intel[home_id],
                travel_ticks=t_xh,
                remaining_cargo_space=xh_space,
                available_cash=cash_at_x,
                unlimited_cash=unlimited_cash,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_good_cargo_space=world.config.default_good_cargo_space,
                leftover_goods=None,
                config=self._config,
                port_min_stay_ticks=stay,
                ticks_per_day=tpd,
                projection_ticks=t_ax + stay + lt_ext_ax + t_xh,
                dest_lighterage_extra_ticks=lt_ext_xh,
                dest_lighterage_fee_raw=lt_fee_xh_raw,
                max_goods_per_dispatch=max_goods,
            )
            if not plan_xh.qualifies:
                continue

            tot_ticks = t_ax + stay + lt_ext_ax + t_xh + stay + lt_ext_xh
            conf_ax = self._freshness_confidence_multiplier(
                sell_intel[x_id], current_tick, tpd
            )
            conf_xh = min(
                conf_h,
                self._freshness_confidence_multiplier(
                    future_buy_intel[x_id], current_tick, tpd
                ),
            )
            ax_eff_raw = (
                plan_ax.expected_net_profit.raw - lt_fee_ax_raw
                if plan_ax.qualifies
                else -lt_fee_ax_raw
            )
            xh_eff_raw = plan_xh.expected_net_profit.raw - lt_fee_xh_raw
            net_raw = ax_eff_raw + xh_eff_raw
            if net_raw <= 0:
                continue
            net_frac = (
                (
                    Money(raw=ax_eff_raw, scale=money_scale).to_fraction()
                    * (conf_ax if plan_ax.qualifies else Fraction(1, 1))
                )
                + Money(raw=xh_eff_raw, scale=money_scale).to_fraction() * conf_xh
            )
            if net_frac <= 0:
                continue
            key = (net_frac / Fraction(tot_ticks, 1), net_raw, -tot_ticks)
            if best is None or key > best[0]:
                best = (key, x_id, plan_ax if plan_ax.qualifies else None, plan_xh)

        if best is None:
            return False

        _, chosen_x, chosen_ax, chosen_xh = best
        if chosen_xh.buy_quantities:
            self._planned_returns[fid] = (
                home_id,
                chosen_x,
                dict(chosen_xh.buy_quantities),
            )
        if chosen_ax is not None:
            dispatched = self._execute_outbound_plan(
                world=world,
                fleet=fleet,
                port_id=port_id,
                current_tick=current_tick,
                plan=chosen_ax,
            )
            if not dispatched:
                self._planned_returns.pop(fid, None)
            return dispatched

        self._depart_fleet_tracked(
            world=world,
            fleet=fleet,
            destination_port_id=chosen_x,
            current_tick=current_tick,
            dispatch_kind="reposition",
        )
        return True

    def _try_dispatch_upgraded(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        raw_intel: Mapping[str, CityMarketIntel],
        allow_reposition: bool,
    ) -> bool:
        """升級版綜合出發決策（母港往返／防撞單／防扎堆／外港優先返家／空船安全倍率與順路帶貨）。"""
        fid = fleet.fleet_id
        self._planned_returns.pop(fid, None)
        self._planned_reposition_buys.pop(fid, None)
        sell_intel, future_buy_intel = _build_projected_intel_maps(
            world=world,
            raw_intel=raw_intel,
            exclude_fleet_id=fid,
            config=self._config,
            planned_returns=self._planned_returns,
            planned_reposition_buys=self._planned_reposition_buys,
            owner_account=fleet.owner_account,
        )

        home_id = fleet.home_port_id
        is_hold_empty = not fleet.cargo_hold.list_active_goods()

        # 1. 母港歸屬商隊停在母港：先進行往返綜合決策（含空船去產地拉缺貨回家）
        if home_id is not None and port_id == home_id:
            if self._try_dispatch_home_port(
                world=world,
                fleet=fleet,
                home_id=home_id,
                current_tick=current_tick,
                raw_intel=raw_intel,
                sell_intel=sell_intel,
                future_buy_intel=future_buy_intel,
            ):
                return True
            if allow_reposition and is_hold_empty:
                repo = self._find_best_reposition_candidate(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    buy_intel_map=future_buy_intel,
                    sell_intel_map=sell_intel,
                    apply_home_priority=True,
                )
                if repo is not None:
                    return self._execute_reposition_plan(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        raw_intel=raw_intel,
                        sell_intel=sell_intel,
                        repo_res=repo,
                    )
            return False

        # 2. 母港歸屬商隊停在外港且已達最大離家站數：優先直接返家或兩段賺錢返家
        if home_id is not None and port_id != home_id:
            away_hops = self._away_hops.get(fid, 0)
            force_home = (
                self._config.home_port_max_away_hops > 0
                and away_hops >= self._config.home_port_max_away_hops
            )
            if force_home:
                stay = self._score_stay_ticks(world)
                try:
                    r_home = world.sea_chart.shortest_route(port_id, home_id)
                except RouteNotFoundError:
                    r_home = None
                if (
                    r_home is not None
                    and port_id in raw_intel
                    and home_id in sell_intel
                ):
                    t_ah = compute_voyage_ticks(
                        r_home.total_distance_cells,
                        world.fleet_effective_speed(fleet),
                        min_voyage_ticks=world.config.min_voyage_ticks,
                    )
                    home_leftovers = self._leftover_snapshot(fleet)
                    home_max_leftover_age = self._max_leftover_age_ticks(
                        home_leftovers, current_tick
                    )
                    if not self._leftover_would_expire_en_route(
                        home_max_leftover_age, t_ah
                    ):
                        lt_ext_ah, lt_fee_ah = self._lighterage_penalty_for(
                            world, fleet, home_id
                        )
                        home_plan = plan_trade_route(
                            origin_intel=raw_intel[port_id],
                            dest_intel=sell_intel[home_id],
                            travel_ticks=t_ah,
                            remaining_cargo_space=fleet.remaining_cargo_space(
                                per_good_spaces=world.config.per_good_cargo_spaces,
                                default_space=world.config.default_good_cargo_space,
                            ),
                            available_cash=world.ledger.balance_of(fleet.owner_account),
                            unlimited_cash=world.ledger.trader_allow_negative_buy,
                            per_good_spaces=world.config.per_good_cargo_spaces,
                            default_good_cargo_space=world.config.default_good_cargo_space,
                            leftover_goods=home_leftovers,
                            config=self._config,
                            port_min_stay_ticks=stay,
                            ticks_per_day=world.config.ticks_per_day,
                            dest_lighterage_extra_ticks=lt_ext_ah,
                            dest_lighterage_fee_raw=lt_fee_ah,
                            max_goods_per_dispatch=self._max_goods_per_dispatch_for_fleet(world, fleet),
                        )
                        if home_plan.qualifies:
                            home_goods = {g for g, _ in home_plan.buy_quantities} | {
                                g for g, _ in home_plan.dest_leftover_sold
                            }
                            _, forced_prev_restock = self._home_port_priority_multiplier(
                                sell_intel[home_id],
                                home_goods,
                                urgent_voyage_days=(
                                    Fraction(t_ah, world.config.ticks_per_day)
                                    * self._config.voyage_consumption_projection_ratio
                                    if self._config.voyage_consumption_projection_ratio > 0
                                    else Fraction(0)
                                ),
                                arrival_voyage_days=Fraction(
                                    t_ah, world.config.ticks_per_day
                                ),
                            )
                            if self._execute_outbound_plan(
                                world=world,
                                fleet=fleet,
                                port_id=port_id,
                                current_tick=current_tick,
                                plan=home_plan,
                                was_preventive_restock=forced_prev_restock,
                            ):
                                return True
                if self._try_dispatch_forced_2hop_return(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    home_id=home_id,
                    current_tick=current_tick,
                    raw_intel=raw_intel,
                    sell_intel=sell_intel,
                    future_buy_intel=future_buy_intel,
                ):
                    return True

        # 3. 外港或自由海商一般比較（含空船安全倍率比價＋順路帶貨＋產地避撞）
        local_res = self._find_best_outbound_plan_with_rank(
            world=world,
            fleet=fleet,
            port_id=port_id,
            current_tick=current_tick,
            origin_intel_map=raw_intel,
            dest_intel_map=sell_intel,
            apply_home_priority=(home_id is not None),
        )
        best_local_plan = local_res[0] if local_res is not None else None
        best_local_rank = local_res[1] if local_res is not None else Fraction(0)
        best_local_dispersed = local_res[2] if local_res is not None else False
        best_local_prev_restock = local_res[3] if local_res is not None else False

        should_check_repo = allow_reposition and is_hold_empty and (
            self._config.compare_empty_reposition_against_local
            or best_local_plan is None
        )
        repo_res = (
            self._find_best_reposition_candidate(
                world=world,
                fleet=fleet,
                port_id=port_id,
                current_tick=current_tick,
                buy_intel_map=future_buy_intel,
                sell_intel_map=sell_intel,
                apply_home_priority=(home_id is not None),
            )
            if should_check_repo
            else None
        )

        min_ratio = (
            self._config.empty_reposition_vs_local_min_ratio
            if best_local_plan is not None
            else Fraction(1)
        )
        if repo_res is not None and (
            best_local_plan is None
            or repo_res[3] > best_local_rank * min_ratio
        ):
            return self._execute_reposition_plan(
                world=world,
                fleet=fleet,
                port_id=port_id,
                current_tick=current_tick,
                raw_intel=raw_intel,
                sell_intel=sell_intel,
                repo_res=repo_res,
            )

        if best_local_plan is not None and self._execute_outbound_plan(
            world=world,
            fleet=fleet,
            port_id=port_id,
            current_tick=current_tick,
            plan=best_local_plan,
            was_top_k_dispersed=best_local_dispersed,
            was_preventive_restock=best_local_prev_restock,
        ):
            return True

        return False

    def _execute_stop_loss(
        self,
        *,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
        target_goods: tuple[str, ...],
        all_intel: Mapping[str, CityMarketIntel],
    ) -> bool:
        """執行 7A 強制斬倉；若須離港前往更高價有需求港清倉並已觸發離港（或待命等停泊）則回傳 True。"""
        local_intel = all_intel[port_id]
        stats = self._get_fleet_stats(fleet)
        force_local_only = world.fleet_requires_mandatory_repair(fleet)

        liquidate_locally: list[str] = []
        off_port_local_nets: dict[str, Money] = {}

        small_cargo_cap = (
            fleet.total_cargo_capacity
            * self._config.stop_loss_local_small_cargo_ratio
        )
        for gid in target_goods:
            qty = fleet.cargo_hold.quantity_of(gid)
            if qty.raw <= 0:
                continue
            good_space = qty.to_fraction() * resolve_good_cargo_space(
                gid,
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_space=world.config.default_good_cargo_space,
            )
            if (
                force_local_only
                or good_space <= small_cargo_cap
                or local_intel.consumption_of(gid) > 0
                or local_intel.buy_orders_of(gid)
            ):
                liquidate_locally.append(gid)
                continue

            local_net = local_intel.quote_sell_net(gid, qty)[2]
            found_better_demand_port = False
            for dest_id in world.list_city_ids():
                if dest_id == port_id or dest_id not in all_intel:
                    continue
                dest_intel = all_intel[dest_id]
                if dest_intel.consumption_of(gid) <= 0 and not dest_intel.buy_orders_of(gid):
                    continue
                try:
                    world.sea_chart.shortest_route(port_id, dest_id)
                except RouteNotFoundError:
                    continue
                dest_net = dest_intel.quote_sell_net(gid, qty)[2]
                if dest_net.raw > local_net.raw:
                    found_better_demand_port = True
                    break

            if found_better_demand_port:
                off_port_local_nets[gid] = local_net
            else:
                liquidate_locally.append(gid)

        for gid in liquidate_locally:
            rem_qty = fleet.cargo_hold.quantity_of(gid)
            if rem_qty.raw > 0:
                sold = self._sell_fleet_cargo_at_port(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    good_id=gid,
                    max_qty=rem_qty,
                    min_mkt_price=Fraction(0),
                    min_net_unit_price=Fraction(0),
                )
                if sold.raw > 0:
                    self._record_stop_loss_local_liquidation(
                        fleet=fleet,
                        stats=stats,
                        sold_qty_raw=sold.raw,
                    )

        if not off_port_local_nets:
            return False

        if current_tick < fleet.earliest_departure_tick(
            world.config.port_min_stay_ticks
        ):
            return True

        best_dest: str | None = None
        best_key: tuple[int, int] | None = None
        for dest_id in world.list_city_ids():
            if dest_id == port_id or dest_id not in all_intel:
                continue
            dest_intel = all_intel[dest_id]
            try:
                route = world.sea_chart.shortest_route(port_id, dest_id)
            except RouteNotFoundError:
                continue
            travel_ticks = compute_voyage_ticks(
                route.total_distance_cells,
                world.fleet_effective_speed(fleet),
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            if (
                self._config.stop_loss_max_relocation_voyage_ticks > 0
                and travel_ticks > self._config.stop_loss_max_relocation_voyage_ticks
            ):
                continue
            has_better_good = False
            total_gain_raw = 0
            for gid, local_net in off_port_local_nets.items():
                qty = fleet.cargo_hold.quantity_of(gid)
                dest_net = dest_intel.quote_sell_net(gid, qty)[2]
                total_gain_raw += dest_net.raw - local_net.raw
                if (
                    dest_intel.consumption_of(gid) > 0
                    or dest_intel.buy_orders_of(gid)
                ) and dest_net.raw > local_net.raw:
                    has_better_good = True
            if not has_better_good or total_gain_raw <= 0:
                continue
            if self._config.stop_loss_relocation_require_gain_above_wages:
                est_voyage_wages_raw = Money.from_fraction(
                    fleet.crew_wage_per_day
                    * Fraction(travel_ticks, world.config.ticks_per_day),
                    world.config.money_scale,
                    rounding=MoneyRounding.CITY_RECEIVES,
                ).raw
                net_gain_raw = total_gain_raw - est_voyage_wages_raw
                if net_gain_raw <= 0:
                    continue
                cand_key = (net_gain_raw, -travel_ticks)
            else:
                cand_key = (total_gain_raw, -travel_ticks)
            if best_dest is None or best_key is None or cand_key > best_key:
                best_dest = dest_id
                best_key = cand_key

        if best_dest is None:
            for gid in sorted(off_port_local_nets.keys()):
                rem_qty = fleet.cargo_hold.quantity_of(gid)
                if rem_qty.raw > 0:
                    sold = self._sell_fleet_cargo_at_port(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        good_id=gid,
                        max_qty=rem_qty,
                        min_mkt_price=Fraction(0),
                        min_net_unit_price=Fraction(0),
                    )
                    if sold.raw > 0:
                        self._record_stop_loss_local_liquidation(
                            fleet=fleet,
                            stats=stats,
                            sold_qty_raw=sold.raw,
                        )
            return False

        reloc_qty_raw = sum(
            fleet.cargo_hold.quantity_of(gid).raw for gid in off_port_local_nets
        )
        self._stop_loss_relocation_qty_raw += reloc_qty_raw
        stats.stop_loss_relocation_qty_raw += reloc_qty_raw

        self._planned_returns.pop(fleet.fleet_id, None)
        self._planned_reposition_buys.pop(fleet.fleet_id, None)
        self._forced_liquidation_goods[fleet.fleet_id] = set(
            off_port_local_nets.keys()
        )
        self._depart_fleet_tracked(
            world=world,
            fleet=fleet,
            destination_port_id=best_dest,
            current_tick=current_tick,
            dispatch_kind="stop_loss_relocation",
        )
        return True

    def handle_docked_trader_fleet(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> None:
        if fleet.owner_account.account_type is not AccountType.TRADER:
            raise FleetOwnershipError(
                f"TrampTraderAI only handles TRADER fleets, got {fleet.owner_account}"
            )
        if fleet.in_combat or fleet.status is not FleetStatus.DOCKED or fleet.current_port_id != port_id:
            return

        timings = self._phase_timings
        t_phase = time.perf_counter() if timings is not None else 0.0
        acct_phase_base = (
            timings.get("accounting_pnl_aggregation", 0.0)
            if timings is not None
            else 0.0
        )
        active_phase = "tick_trader_arrival_sell"

        def _switch_phase(next_phase: str) -> None:
            nonlocal t_phase, acct_phase_base, active_phase
            if timings is not None:
                now_t = time.perf_counter()
                acct_now = timings.get("accounting_pnl_aggregation", 0.0)
                acct_delta = max(0.0, acct_now - acct_phase_base)
                timings[active_phase] = timings.get(active_phase, 0.0) + max(
                    0.0, (now_t - t_phase) - acct_delta
                )
                t_phase = now_t
                acct_phase_base = acct_now
                active_phase = next_phase

        roamer_dispatch_base: int | None = None
        try:
            fid = fleet.fleet_id
            stats = self._get_fleet_stats(fleet)
            if not self._initial_stagger_initialized:
                self._ensure_initial_stagger_schedule(world, current_tick)
            start_tick = self._initial_start_tick.get(fid)
            if start_tick is not None and current_tick < start_tick:
                return

            hull_mgr_early = world.hull_repair_manager
            if (
                hull_mgr_early is not None
                and hull_mgr_early.enabled
                and fleet.is_repairing(current_tick)
            ):
                return

            city_obj = world.get_city(port_id)
            local_market = city_obj.market
            all_intel: dict[str, CityMarketIntel] | None = None
            liner_check_intel: dict[str, CityMarketIntel] | None = None
            local_intel_dirty = False
            adv_cfg = self._advisor_config
            track_burn = (
                adv_cfg is not None
                and adv_cfg.enabled
                and adv_cfg.enable_burn_memory
            )

            # === Step 1：到港處理（每次靠港僅執行一次）：強制斬倉來貨清倉 ＋ 7A 漸進讓價保本先賣 ＋ 踩坑私帳核對 ===
            if self._last_arrival_processed_tick.get(fid) != fleet.arrived_tick:
                self._last_arrival_processed_tick[fid] = fleet.arrived_tick
                self._idle_next_check_tick.pop(fid, None)

                if fleet.arrived_tick > 0 and fleet.home_port_id is not None:
                    if port_id == fleet.home_port_id:
                        self._away_hops[fid] = 0
                        stats.home_arrivals += 1
                    else:
                        self._away_hops[fid] = self._away_hops.get(fid, 0) + 1

                planned_ret = self._planned_returns.get(fid)
                if planned_ret is not None and port_id != planned_ret[1]:
                    self._planned_returns.pop(fid, None)
                planned_repo = self._planned_reposition_buys.get(fid)
                if planned_repo is not None and port_id != planned_repo[1]:
                    self._planned_reposition_buys.pop(fid, None)

                pending_exp = (
                    self._pending_leg_expectations.pop(fid, None)
                    if track_burn
                    else None
                )
                if pending_exp is not None and pending_exp[0] != port_id:
                    pending_exp = None

                if track_burn:
                    tau_open = local_market.effective_trade_tax_rate(fleet.owner_account)
                    if tau_open < Fraction(1, 1):
                        for gid in fleet.cargo_hold.list_active_goods():
                            age = fleet.cargo_hold.lot_age_of(gid)
                            if age is None or age.hops_held == 0:
                                continue
                            avg_cost = fleet.cargo_hold.avg_unit_cost_of(gid)
                            if avg_cost <= 0:
                                continue
                            top_px = local_market.current_price(gid)
                            if city_obj.buy_order_book.has_orders_for_good(gid):
                                orders = city_obj.buy_order_book.active_orders_for_good(
                                    gid,
                                    local_market,
                                    exclude_owner=fleet.owner_account,
                                )
                                if orders:
                                    top_ord = effective_buy_order_unit_price(
                                        orders[0], local_market
                                    )
                                    if top_ord > top_px:
                                        top_px = top_ord
                            if top_px * (Fraction(1, 1) - tau_open) < avg_cost:
                                self._record_burn_event(
                                    owner_account=fleet.owner_account,
                                    port_id=port_id,
                                    good_id=gid,
                                    current_tick=current_tick,
                                )

                forced_set = self._forced_liquidation_goods.pop(fid, set())
                for gid in sorted(forced_set):
                    qty = fleet.cargo_hold.quantity_of(gid)
                    if qty.raw > 0:
                        sold = self._sell_fleet_cargo_at_port(
                            world=world,
                            fleet=fleet,
                            port_id=port_id,
                            good_id=gid,
                            max_qty=qty,
                            min_mkt_price=Fraction(0),
                            min_net_unit_price=Fraction(0),
                        )
                        if sold.raw > 0:
                            self._record_stop_loss_local_liquidation(
                                fleet=fleet,
                                stats=stats,
                                sold_qty_raw=sold.raw,
                            )
                            local_intel_dirty = True

                sold_qty_step1: dict[str, int] = {}
                proceeds_step1_raw: dict[str, int] = {}
                for gid in fleet.cargo_hold.list_active_goods():
                    age = fleet.cargo_hold.lot_age_of(gid)
                    qty_held = fleet.cargo_hold.quantity_of(gid)
                    if age is None or qty_held.raw <= 0:
                        continue
                    if age.hops_held == 0 or self._is_cargo_overdue(age, current_tick):
                        continue

                    discount = (
                        Fraction(max(0, age.hops_held - 1), 1)
                        * self._config.hop_discount_step
                    )
                    floor_ratio = max(
                        self._config.min_discount_floor_ratio,
                        Fraction(1, 1) - discount,
                    )
                    if floor_ratio < Fraction(1, 1):
                        step1_liner = self._active_liner_mandate(fid)
                        if step1_liner is not None and all_intel is None:
                            if liner_check_intel is None:
                                _switch_phase("tick_trader_intel_fetch")
                                step1_targets = self._liner_target_ports(
                                    world=world,
                                    port_id=port_id,
                                    mandate=step1_liner,
                                )
                                liner_check_intel = self._fetch_liner_intel_subset(
                                    world,
                                    fleet=fleet,
                                    port_id=port_id,
                                    target_port_ids=(
                                        step1_targets[:2]
                                        if step1_targets is not None
                                        else ()
                                    ),
                                    current_tick=current_tick,
                                )
                                _switch_phase("tick_trader_arrival_sell")
                                local_intel_dirty = False
                            elif local_intel_dirty:
                                _switch_phase("tick_trader_intel_fetch")
                                liner_check_intel[port_id] = self._fetch_city_intel(
                                    world,
                                    port_id,
                                    fleet=fleet,
                                    port_id=port_id,
                                    current_tick=current_tick,
                                )
                                _switch_phase("tick_trader_arrival_sell")
                                local_intel_dirty = False
                            export_check_map: Mapping[str, CityMarketIntel] = (
                                liner_check_intel
                            )
                        else:
                            if all_intel is None:
                                _switch_phase("tick_trader_intel_fetch")
                                all_intel = self._fetch_all_intel(
                                    world,
                                    fleet=fleet,
                                    port_id=port_id,
                                    current_tick=current_tick,
                                )
                                _switch_phase("tick_trader_arrival_sell")
                                local_intel_dirty = False
                            elif local_intel_dirty:
                                _switch_phase("tick_trader_intel_fetch")
                                all_intel[port_id] = self._fetch_city_intel(
                                    world,
                                    port_id,
                                    fleet=fleet,
                                    port_id=port_id,
                                    current_tick=current_tick,
                                )
                                _switch_phase("tick_trader_arrival_sell")
                                local_intel_dirty = False
                            export_check_map = all_intel
                        if self._has_profitable_export_from_port(
                            world=world,
                            port_id=port_id,
                            good_id=gid,
                            all_intel=export_check_map,
                        ):
                            floor_ratio = Fraction(1, 1)

                    min_net_unit_price = (
                        fleet.cargo_hold.avg_unit_cost_of(gid) * floor_ratio
                    )
                    eff_tau_sell = local_market.effective_trade_tax_rate(fleet.owner_account)
                    if eff_tau_sell >= Fraction(1, 1):
                        continue
                    min_mkt_price = min_net_unit_price / (
                        Fraction(1, 1) - eff_tau_sell
                    )
                    c_before = (
                        world.ledger.balance_of(fleet.owner_account).raw
                        if pending_exp is not None
                        else 0
                    )
                    sold = self._sell_fleet_cargo_at_port(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        good_id=gid,
                        max_qty=qty_held,
                        min_mkt_price=min_mkt_price,
                        min_net_unit_price=min_net_unit_price,
                    )
                    if pending_exp is not None and sold.raw > 0:
                        c_after = world.ledger.balance_of(fleet.owner_account).raw
                        sold_qty_step1[gid] = sold_qty_step1.get(gid, 0) + sold.raw
                        proceeds_step1_raw[gid] = proceeds_step1_raw.get(gid, 0) + (
                            c_after - c_before
                        )
                    if sold.raw > 0:
                        local_intel_dirty = True

                if pending_exp is not None and adv_cfg is not None:
                    _, expected_new_raw, bought_entries = pending_exp
                    if expected_new_raw > 0 and bought_entries:
                        q_scale = world.config.qty_scale
                        m_scale = world.config.money_scale
                        realized_total = Fraction(0)
                        underperformed: list[str] = []
                        for gid, bought_raw, unit_cost_frac in bought_entries:
                            tot_sold_g = sold_qty_step1.get(gid, 0)
                            bought_sold = min(bought_raw, tot_sold_g)
                            if bought_sold > 0:
                                rev_frac = Fraction(
                                    proceeds_step1_raw.get(gid, 0) * bought_sold,
                                    tot_sold_g,
                                )
                                cost_frac = (
                                    Fraction(bought_sold, q_scale)
                                    * unit_cost_frac
                                    * Fraction(m_scale, 1)
                                )
                                g_realized = rev_frac - cost_frac
                            else:
                                g_realized = Fraction(0)
                            realized_total += g_realized
                            if bought_sold < bought_raw or g_realized <= 0:
                                underperformed.append(gid)
                        if (
                            realized_total
                            < Fraction(expected_new_raw, 1)
                            * adv_cfg.burn_realization_threshold
                        ):
                            for gid in (
                                underperformed
                                if underperformed
                                else [e[0] for e in bought_entries]
                            ):
                                self._record_burn_event(
                                    owner_account=fleet.owner_account,
                                    port_id=port_id,
                                    good_id=gid,
                                    current_tick=current_tick,
                                )

            # === Step 1.5：碎尾殘貨就地隨行出清（避免極少量零頭長期滯留觸發僵屍/遷航） ===
            if self._config.stop_loss_dust_clear_ratio > 0:
                dust_cap = (
                    fleet.total_cargo_capacity
                    * self._config.stop_loss_dust_clear_ratio
                )
                for gid in fleet.cargo_hold.list_active_goods():
                    age = fleet.cargo_hold.lot_age_of(gid)
                    qty_held = fleet.cargo_hold.quantity_of(gid)
                    if age is None or qty_held.raw <= 0:
                        continue
                    if age.hops_held == 0 or self._is_cargo_overdue(age, current_tick):
                        continue
                    good_space = qty_held.to_fraction() * resolve_good_cargo_space(
                        gid,
                        per_good_spaces=world.config.per_good_cargo_spaces,
                        default_space=world.config.default_good_cargo_space,
                    )
                    if good_space <= dust_cap and (
                        local_market.daily_consumption.consumption_of(gid) > 0
                        or city_obj.buy_order_book.has_orders_for_good(gid)
                        or age.hops_held >= 2
                    ):
                        sold = self._sell_fleet_cargo_at_port(
                            world=world,
                            fleet=fleet,
                            port_id=port_id,
                            good_id=gid,
                            max_qty=qty_held,
                            min_mkt_price=Fraction(0),
                            min_net_unit_price=Fraction(0),
                        )
                        if sold.raw > 0:
                            self._record_stop_loss_local_liquidation(
                                fleet=fleet,
                                stats=stats,
                                sold_qty_raw=sold.raw,
                            )
                            local_intel_dirty = True

            # === Step 2：7A 強制斬倉條件（1）超過最大跳港次數或最長持有 tick 數 ===
            overdue_goods = tuple(
                gid
                for gid in fleet.cargo_hold.list_active_goods()
                if (age := fleet.cargo_hold.lot_age_of(gid)) is not None
                and self._is_cargo_overdue(age, current_tick)
            )
            if overdue_goods:
                if all_intel is None:
                    _switch_phase("tick_trader_intel_fetch")
                    all_intel = self._fetch_all_intel(
                        world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                    )
                    _switch_phase("tick_trader_arrival_sell")
                    local_intel_dirty = False
                elif local_intel_dirty:
                    _switch_phase("tick_trader_intel_fetch")
                    all_intel[port_id] = self._fetch_city_intel(
                        world,
                        port_id,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                    )
                    _switch_phase("tick_trader_arrival_sell")
                    local_intel_dirty = False
                relocated_or_waiting = self._execute_stop_loss(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    target_goods=overdue_goods,
                    all_intel=all_intel,
                )
                if relocated_or_waiting:
                    return
                local_intel_dirty = True

            # === Step 2.2：L4B 船體紅線（<= 20%）本港清倉強制進塢 ＋ 常規保養（<= 70% 空艙＋留存周轉金） ===
            hull_mgr = world.hull_repair_manager
            has_cargo = fleet.cargo_hold.has_active_cargo()
            if (
                hull_mgr is not None
                and hull_mgr.enabled
                and hull_mgr.needs_auto_repair_evaluation(
                    fleet,
                    port_id,
                    balance_raw=world.ledger.balance_of(fleet.owner_account).raw,
                    allow_negative_buy=world.ledger.trader_allow_negative_buy,
                    has_cargo=has_cargo,
                )
            ):
                _switch_phase("tick_hull_wear_and_repair")
                if world.fleet_requires_mandatory_repair(fleet):
                    for gid in fleet.cargo_hold.list_active_goods():
                        rem_qty = fleet.cargo_hold.quantity_of(gid)
                        if rem_qty.raw <= 0:
                            continue
                        age = fleet.cargo_hold.lot_age_of(gid)
                        was_overdue = age is not None and self._is_cargo_overdue(
                            age, current_tick
                        )
                        sold = self._sell_fleet_cargo_at_port(
                            world=world,
                            fleet=fleet,
                            port_id=port_id,
                            good_id=gid,
                            max_qty=rem_qty,
                            min_mkt_price=Fraction(0),
                            min_net_unit_price=Fraction(0),
                        )
                        if sold.raw > 0:
                            local_intel_dirty = True
                            if was_overdue:
                                self._record_stop_loss_local_liquidation(
                                    fleet=fleet,
                                    stats=stats,
                                    sold_qty_raw=sold.raw,
                                )
                    hull_mgr.try_auto_repair_fleet(
                        fleet,
                        port_id,
                        ledger=world.ledger,
                        round_index=world.active_round_index,
                        current_tick=current_tick,
                        port_min_stay_ticks=world.config.port_min_stay_ticks,
                        allow_negative_buy=world.ledger.trader_allow_negative_buy,
                        mandatory_only=False,
                    )
                    if (
                        fleet.is_repairing(current_tick)
                        or world.fleet_requires_mandatory_repair(fleet)
                    ):
                        return
                    has_cargo = fleet.cargo_hold.has_active_cargo()
                elif not has_cargo:
                    hull_mgr.try_auto_repair_fleet(
                        fleet,
                        port_id,
                        ledger=world.ledger,
                        round_index=world.active_round_index,
                        current_tick=current_tick,
                        port_min_stay_ticks=world.config.port_min_stay_ticks,
                        allow_negative_buy=world.ledger.trader_allow_negative_buy,
                        mandatory_only=False,
                    )
                    if fleet.is_repairing(current_tick):
                        return
                _switch_phase("tick_trader_arrival_sell")

            # === Step 2.4：L4C 靠泊造船港領取 READY_FOR_PICKUP 完工新船並保留船隊損益 ===
            sbm_port = world.shipbuilding_manager
            if sbm_port is not None and sbm_port.enabled:
                for ready_ord in sbm_port.ready_orders_for_fleet(fid):
                    if ready_ord.port_id != port_id:
                        continue
                    if fleet.is_repairing(current_tick):
                        break
                    claim_receipt = sbm_port.claim_order(
                        world=world,
                        order_id=ready_ord.order_id,
                        claimant_account=fleet.owner_account,
                        target_fleet_id=fid,
                        current_day=world.active_round_index,
                        current_tick=current_tick,
                    )
                    self._added_ship_crews[claim_receipt.ship_id] = (
                        claim_receipt.crew_assigned
                    )
                    self._exp_window_trade_dispatches[fid] = 0
                    self._exp_window_trade_load_sum[fid] = Fraction(0)
                    stats.ships_added += 1
                    stats.crew_added += claim_receipt.crew_assigned
                    self._ships_added += 1
                    self._crew_added += claim_receipt.crew_assigned

            # === Step 2.2：抵港變現後檢查最低開船水手編制，避免窮商無法賣貨籌資募兵之死鎖 ===
            if not fleet.has_min_crew_to_depart:
                if world.tavern_manager is not None and world.tavern_manager.enabled:
                    world.tavern_manager.auto_resupply_docked_fleet(
                        world, fleet, port_id, world.active_round_index
                    )
                if not fleet.has_min_crew_to_depart:
                    return

            # === Step 2.5：若本隊已排入極簡動態擴編名單，於變現後、規劃下趟航線前原地扣款加掛或下單造船 ===
            if fid in self._pending_ship_expansion:
                self._try_execute_pending_ship_expansion(
                    world=world,
                    fleet=fleet,
                    round_index=world.active_round_index,
                )
                has_cargo = fleet.cargo_hold.has_active_cargo()

            _switch_phase("tick_trader_route_eval_buy")

            # === Step 3：靠港最低停泊與出塢時刻檢查 ＋ 造船領船／下單逾期導航 ＋ 空船待機冷卻閘門 ===
            if current_tick < fleet.earliest_departure_tick(
                world.config.port_min_stay_ticks
            ):
                return

            # === Step 3.5：L4C 逾期導航領船（>= 14 天全船隊通用）與逾期尋港下單（>= 30 天空船） ===
            if sbm_port is not None and sbm_port.enabled:
                clean_existing = (
                    all_intel
                    if (all_intel is not None and not local_intel_dirty)
                    else (
                        liner_check_intel
                        if (liner_check_intel is not None and not local_intel_dirty)
                        else None
                    )
                )
                cur_round = world.active_round_index
                overdue_ready = next(
                    (
                        o
                        for o in sbm_port.ready_orders_for_fleet(fid)
                        if o.port_id != port_id
                        and o.ready_day is not None
                        and (cur_round - o.ready_day)
                        >= sbm_port.config.pickup_overdue_redirect_days
                    ),
                    None,
                )
                if overdue_ready is not None:
                    if self._try_redirect_fleet_to_port(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        dest_port_id=overdue_ready.port_id,
                        current_tick=current_tick,
                        existing_intel=clean_existing,
                    ):
                        sbm_port.telemetry.overdue_pickup_redirects += 1
                        return

                if fid in self._pending_ship_expansion and not has_cargo:
                    approved_day = self._pending_expansion_approved_day.get(fid)
                    if (
                        approved_day is not None
                        and (cur_round - approved_day)
                        >= sbm_port.config.order_seek_redirect_days
                    ):
                        primary_st = fleet.ships[0].ship_type
                        lt_mgr = world.harbor_lighterage_manager
                        seek_cands: list[tuple[Fraction, str]] = []
                        if primary_st.is_ai_trade_ship:
                            for cand_port in world.list_city_ids():
                                if cand_port == port_id:
                                    continue
                                cand_depth = (
                                    lt_mgr.harbor_depth_of(cand_port)
                                    if lt_mgr is not None
                                    else HarborDepth.DEEP
                                )
                                cand_ok, _ = sbm_port.check_eligibility(
                                    cand_port,
                                    primary_st.ship_type_id,
                                    harbor_depth=cand_depth,
                                )
                                if not cand_ok or not sbm_port.has_free_order_slot(cand_port):
                                    continue
                                cand_quote = sbm_port.quote_order(
                                    cand_port,
                                    primary_st.ship_type_id,
                                    harbor_depth=cand_depth,
                                )
                                if not self._can_afford_shipbuilding_order(
                                    world=world,
                                    fleet=fleet,
                                    cost_raw=cand_quote.prepaid_price.raw,
                                ):
                                    continue
                                try:
                                    s_route = world.sea_chart.shortest_route(
                                        port_id, cand_port
                                    )
                                except RouteNotFoundError:
                                    continue
                                seek_cands.append((s_route.total_distance_cells, cand_port))
                        seek_cands.sort(key=lambda item: (item[0], item[1]))
                        for _, dest_cand in seek_cands:
                            if self._try_redirect_fleet_to_port(
                                world=world,
                                fleet=fleet,
                                port_id=port_id,
                                dest_port_id=dest_cand,
                                current_tick=current_tick,
                                existing_intel=clean_existing,
                            ):
                                sbm_port.telemetry.seek_order_redirects += 1
                                return

            if (
                not has_cargo
                and self._idle_next_check_tick.get(fid, -1) > current_tick
            ):
                self._idle_cooldown_skips += 1
                return

            # === Step 4：優先走 L1 班輪 O(1) 執行，機動船或退回者走現行全圖掃描 ===
            self._decision_evaluations += 1
            liner_mandate = self._active_liner_mandate(fid)
            if liner_mandate is not None:
                if local_intel_dirty:
                    liner_check_intel = None
                existing_sub: dict[str, CityMarketIntel] | None = None
                if all_intel is not None and not local_intel_dirty:
                    existing_sub = all_intel
                elif liner_check_intel is not None:
                    existing_sub = liner_check_intel

                if self._try_dispatch_liner(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    mandate=liner_mandate,
                    existing_intel=existing_sub,
                ):
                    return

                remaining_goods_liner = fleet.cargo_hold.list_active_goods()
                if remaining_goods_liner:
                    if all_intel is not None and not local_intel_dirty:
                        local_intel_sl = all_intel[port_id]
                    else:
                        _switch_phase("tick_trader_intel_fetch")
                        local_intel_sl = self._fetch_city_intel(
                            world,
                            port_id,
                            fleet=fleet,
                            port_id=port_id,
                            current_tick=current_tick,
                        )
                        if all_intel is not None:
                            all_intel[port_id] = local_intel_sl
                        _switch_phase("tick_trader_route_eval_buy")
                    needs_all_for_sl = any(
                        local_intel_sl.consumption_of(gid) <= 0
                        and not local_intel_sl.buy_orders_of(gid)
                        for gid in remaining_goods_liner
                    )
                    if needs_all_for_sl and all_intel is None:
                        _switch_phase("tick_trader_intel_fetch")
                        all_intel = self._fetch_all_intel(
                            world,
                            fleet=fleet,
                            port_id=port_id,
                            current_tick=current_tick,
                        )
                        _switch_phase("tick_trader_route_eval_buy")
                        local_intel_dirty = False
                    intel_for_sl: Mapping[str, CityMarketIntel] = (
                        all_intel
                        if all_intel is not None
                        else {port_id: local_intel_sl}
                    )
                    relocated_or_waiting = self._execute_stop_loss(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        target_goods=remaining_goods_liner,
                        all_intel=intel_for_sl,
                    )
                    if relocated_or_waiting:
                        return
                    _switch_phase("tick_trader_intel_fetch")
                    fresh_local = self._fetch_city_intel(
                        world,
                        port_id,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                    )
                    if all_intel is not None:
                        all_intel[port_id] = fresh_local
                        local_intel_dirty = False
                    elif liner_check_intel is not None:
                        liner_check_intel[port_id] = fresh_local
                    _switch_phase("tick_trader_route_eval_buy")
                    if self._try_dispatch_liner(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        mandate=liner_mandate,
                        existing_intel=(
                            all_intel if all_intel is not None else liner_check_intel
                        ),
                    ):
                        return

                if not fleet.cargo_hold.list_active_goods():
                    replanned, wake_tick = self._record_liner_failure_and_maybe_replan(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                    )
                    if replanned:
                        new_mandate = self._active_liner_mandate(fid)
                        if new_mandate is not None:
                            if self._try_dispatch_liner(
                                world=world,
                                fleet=fleet,
                                port_id=port_id,
                                current_tick=current_tick,
                                mandate=new_mandate,
                            ):
                                return
                            self._idle_next_check_tick[fid] = (
                                current_tick + self._effective_idle_recheck_ticks()
                            )
                            return
                        # 緊急重簽降轉為 OPPORTUNIST_ROAMER 時，平滑交棒給下方機動船全圖比價
                    else:
                        self._idle_next_check_tick[fid] = (
                            wake_tick
                            if wake_tick is not None
                            else (current_tick + self._effective_idle_recheck_ticks())
                        )
                        return
                else:
                    self._idle_next_check_tick[fid] = (
                        current_tick + self._effective_idle_recheck_ticks()
                    )
                    return

            max_evals = self._effective_max_fleet_evals_per_tick()
            if max_evals > 0:
                if self._tick_eval_cursor_tick != current_tick:
                    self._tick_eval_cursor_tick = current_tick
                    self._tick_eval_count = 0
                if self._tick_eval_count >= max_evals:
                    self._idle_cooldown_skips += 1
                    return
                self._tick_eval_count += 1

            if self._advisor_enabled():
                roamer_dispatch_base = stats.trade_dispatches

            if all_intel is None:
                _switch_phase("tick_trader_intel_fetch")
                all_intel = self._fetch_all_intel(
                    world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                )
                _switch_phase("tick_trader_route_eval_buy")
            elif local_intel_dirty:
                _switch_phase("tick_trader_intel_fetch")
                all_intel[port_id] = self._fetch_city_intel(
                    world,
                    port_id,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                )
                _switch_phase("tick_trader_route_eval_buy")

            upgraded = self._is_upgraded_mode(fleet)
            if upgraded:
                if self._try_dispatch_upgraded(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    raw_intel=all_intel,
                    allow_reposition=True,
                ):
                    return
            else:
                out_res = self._find_best_outbound_plan_with_rank(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    origin_intel_map=all_intel,
                    dest_intel_map=all_intel,
                    apply_home_priority=False,
                )
                if out_res is not None and self._execute_outbound_plan(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    plan=out_res[0],
                    was_top_k_dispersed=out_res[2],
                    was_preventive_restock=out_res[3],
                ):
                    return

            # === Step 5：7A 強制斬倉條件（2）剩貨佔艙導致找不到任何可行航線（防僵屍船卡死） ===
            remaining_goods = fleet.cargo_hold.list_active_goods()
            if remaining_goods:
                relocated_or_waiting = self._execute_stop_loss(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    target_goods=remaining_goods,
                    all_intel=all_intel,
                )
                if relocated_or_waiting:
                    return

                # 就地清倉後更新本地情報，立即嘗試一次空船直發或接續空船調度
                _switch_phase("tick_trader_intel_fetch")
                all_intel[port_id] = self._fetch_city_intel(
                    world,
                    port_id,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                )
                _switch_phase("tick_trader_route_eval_buy")
                if upgraded:
                    if self._try_dispatch_upgraded(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        raw_intel=all_intel,
                        allow_reposition=True,
                    ):
                        return
                else:
                    after_res = self._find_best_outbound_plan_with_rank(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        origin_intel_map=all_intel,
                        dest_intel_map=all_intel,
                        apply_home_priority=False,
                    )
                    if after_res is not None and self._execute_outbound_plan(
                        world=world,
                        fleet=fleet,
                        port_id=port_id,
                        current_tick=current_tick,
                        plan=after_res[0],
                        was_top_k_dispersed=after_res[2],
                        was_preventive_restock=after_res[3],
                    ):
                        return

            # === Step 6：7B 空船調度 (H -> X -> Y) 或進入待機冷卻 ===
            if not fleet.cargo_hold.list_active_goods() and not upgraded:
                repo_res = self._find_best_reposition_candidate(
                    world=world,
                    fleet=fleet,
                    port_id=port_id,
                    current_tick=current_tick,
                    buy_intel_map=all_intel,
                    sell_intel_map=all_intel,
                    apply_home_priority=False,
                )
                if repo_res is not None:
                    best_repo_x = repo_res[0]
                    self._depart_fleet_tracked(
                        world=world,
                        fleet=fleet,
                        destination_port_id=best_repo_x,
                        current_tick=current_tick,
                        dispatch_kind="reposition",
                        was_preventive_restock=repo_res[4],
                    )
                    return

            self._idle_next_check_tick[fid] = (
                current_tick + self._effective_idle_recheck_ticks()
            )
        finally:
            if roamer_dispatch_base is not None and self._advisor_enabled():
                roamer_delta = stats.trade_dispatches - roamer_dispatch_base
                if roamer_delta > 0:
                    self._roamer_trade_dispatches += roamer_delta
                    stats.roamer_trade_dispatches += roamer_delta
            if timings is not None:
                acct_now = timings.get("accounting_pnl_aggregation", 0.0)
                acct_delta = max(0.0, acct_now - acct_phase_base)
                timings[active_phase] = timings.get(active_phase, 0.0) + max(
                    0.0, (time.perf_counter() - t_phase) - acct_delta
                )
