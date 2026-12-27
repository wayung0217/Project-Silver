"""Godot 移植專項 M4B 批次一黃金檔產生器：散商情報與混裝路線規劃器（trader_intel + trader_route_planner）。

雙層驗證架構（零浮點）：
- 第一層（0 誤差逐欄對齊 `trader_intel.gd` 與 `trader_route_planner.gd`）：
  以冷凍版 `silver_sim.trader_ai`（`CityMarketIntel`、`build_good_marginal_segments`、
  `_waterfill_space_trajectory`、`plan_trade_route`、在途投射與急單合併）及純 int64
  確定性 PRNG／`fast_screen_route_int` 參考實作，產出緊湊 JSON `godot/tests/golden/m4b_trader_planner.json`。
- 第二層（`--cross-check` 實盤交叉檢核）：
  對真實 16 城（第 3 天快照）全圖 240 組有向航線，統計純 int64 `fast_screen_route_int` 與冷凍版 Python
  `_fast_screen_route_float_detail` 在 Top-1／Top-3 短名單的吻合度與最大分差。
"""

from __future__ import annotations

import argparse
from dataclasses import replace
from fractions import Fraction
import json
from pathlib import Path
import sys
from typing import Any, Callable, Mapping, Sequence, cast

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))
if str(REPO_ROOT / "src") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "src"))

from scripts.godot_golden_m2 import _decimal, aid, load_pricing_inputs, profile_for
from scripts.godot_golden_m3b_trader_advisor import profile_to_json
from silver_sim.buy_orders import BuyOrderPurpose, PortBuyOrderBook
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import CargoLotAge, DraftClass, Fleet, FleetRegistry, Ship, ShipTypeSpec
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel, GoodPriceProfile
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType, VoyageState, compute_voyage_ticks
from silver_sim.trader_ai import (
    BuyOrderIntelEntry,
    CityMarketIntel,
    FleetExpansionConfig,
    PlannedTradeRoute,
    TraderAIConfig,
    _build_projected_intel_maps,
    _clone_intel_with_stock_deltas,
    _fast_screen_route_float_detail,
    _has_urgent_band_at_dest,
    _merge_buy_orders_with_market_frac,
    _project_dest_intel_for_voyage,
    _waterfill_space_trajectory,
    build_good_marginal_segments,
    capture_live_city_intel,
    max_affordable_buy_qty_for_intel,
    max_sell_qty_for_intel,
    plan_trade_route,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4b_trader_planner.json"
SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1

MONEY_SCALE = 100
QTY_SCALE = 100

# 純 int64 快篩與確定性 PRNG 常數（與 trader_intel.gd / trader_route_planner.gd 一致）
SCREEN_PRICE_SCALE = 1_000_000
SCREEN_DAYS_SCALE = 1_000
SCREEN_SPACE_SCALE = 1_000_000
SCREEN_RATE_EXTRA = 1_000
TRAPEZOID_DIVISOR = 2

MASK16 = 0xFFFF
MASK30 = 0x3FFFFFFF
MASK32 = 0xFFFFFFFF
SHIFT7 = 7
SHIFT14 = 14
SHIFT15 = 15
SHIFT16 = 16
SHIFT30 = 30
SHIFT32 = 32
U62_COUNT = 1 << 62
FNV32_PRIME = 16777619
FNV32_OFFSET_A = 2166136261
FNV32_OFFSET_B = 1236136722
FNV32_SALT_BYTE = 0xA5
WEYL32_STEP = 0x6D2B79F5
MIX32_MUL_A = 0x85EBCA6B
MULBERRY_ODD_OR_1 = 1
MULBERRY_ODD_OR_61 = 61
CHUNK30_BASE = 1073741824


# ================================================================ 序列化輔助

def bf_pair(f: Fraction) -> list[str]:
    return [str(f.numerator), str(f.denominator)]


def bf_from_pair(pair: Sequence[str]) -> Fraction:
    return Fraction(int(pair[0]), int(pair[1]))


def _good_profile(
    base: int,
    elasticity: Fraction = Fraction(1, 2),
    floor_ratio: Fraction = Fraction(1, 5),
    ceiling_ratio: Fraction = Fraction(5, 1),
) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 1) * floor_ratio,
        price_ceiling=Fraction(base, 1) * ceiling_ratio,
        elasticity=elasticity,
        band0_width_days=Fraction(1, 1),
        band1_width_days=Fraction(3, 1),
        band2_base_width_days=Fraction(7, 1),
        specialty_band2_multiplier=Fraction(1, 1),
        band2_half_swing_ratio=Fraction(3, 10),
        band1_swing_ratio=Fraction(3, 10),
    )


def intel_to_json(it: CityMarketIntel) -> dict[str, Any]:
    bo_out: dict[str, list[dict[str, Any]]] = {}
    for gid, entries in sorted(it.buy_orders_by_good.items()):
        bo_out[gid] = [
            {
                "remaining_qty_raw": e.remaining_qty.raw,
                "effective_unit_price": bf_pair(e.effective_unit_price),
            }
            for e in entries
        ]
    true_dc: dict[str, list[str]] | None = None
    if it.true_daily_consumption is not None:
        true_dc = {
            gid: bf_pair(it.true_daily_consumption.consumption_of(gid))
            for gid in sorted(it.true_daily_consumption.list_goods())
        }
    local_prod: dict[str, list[str]] | None = None
    if it.local_daily_production is not None:
        local_prod = {
            gid: bf_pair(val)
            for gid, val in sorted(it.local_daily_production.items())
        }
    ws_counts: dict[str, int] | None = None
    if it.active_workshop_counts_by_good is not None:
        ws_counts = {
            gid: cnt
            for gid, cnt in sorted(it.active_workshop_counts_by_good.items())
        }
    return {
        "city_id": it.city_id,
        "qty_scale": it.qty_scale,
        "money_scale": it.money_scale,
        "observed_tick": it.observed_tick,
        "trade_tax_rate": bf_pair(it.trade_tax_rate),
        "daily_consumption": {
            gid: bf_pair(it.daily_consumption.consumption_of(gid))
            for gid in sorted(it.daily_consumption.list_goods())
        },
        "specialty_goods": sorted(it.specialty_goods),
        "stocks_by_good": {
            gid: qty.raw for gid, qty in sorted(it.stocks_by_good.items())
        },
        "buy_orders_by_good": bo_out,
        "true_daily_consumption": true_dc,
        "local_daily_production": local_prod,
        "total_population": it.total_population,
        "active_workshop_counts_by_good": ws_counts,
        "is_unknown_fallback": it.is_unknown_fallback,
    }


def plan_to_json(p: PlannedTradeRoute) -> dict[str, Any]:
    return {
        "origin_port_id": p.origin_port_id,
        "destination_port_id": p.destination_port_id,
        "travel_ticks": p.travel_ticks,
        "buy_quantities": [[gid, q.raw] for gid, q in p.buy_quantities],
        "expected_new_buy_cost_raw": p.expected_new_buy_cost.raw,
        "expected_new_profit_raw": p.expected_new_profit.raw,
        "expected_leftover_gain_raw": p.expected_leftover_gain.raw,
        "expected_net_profit_raw": p.expected_net_profit.raw,
        "score_per_tick": bf_pair(p.score_per_tick),
        "qualifies": p.qualifies,
        "quick_rejects": p.quick_rejects,
        "dest_leftover_sold": [[gid, q.raw] for gid, q in p.dest_leftover_sold],
        "expected_leftover_sell_net_raw": p.expected_leftover_sell_net_raw,
        "expected_lighterage_fee_raw": (
            p.expected_lighterage_fee.raw if p.expected_lighterage_fee is not None else 0
        ),
        "expected_lighterage_extra_ticks": p.expected_lighterage_extra_ticks,
    }


# ================================================================ 方案 2R-1：純 int64 PRNG 參考實作

def _u32_mul(a: int, b: int) -> int:
    ua = a & MASK32
    ub = b & MASK32
    a_lo = ua & MASK16
    a_hi = ua >> SHIFT16
    b_lo = ub & MASK16
    b_hi = ub >> SHIFT16
    mid = ((a_lo * b_hi) + (a_hi * b_lo)) & MASK16
    return ((a_lo * b_lo) + (mid << SHIFT16)) & MASK32


def hash_seed_u62(text: str) -> int:
    h0 = FNV32_OFFSET_A
    h1 = FNV32_OFFSET_B
    for b in text.encode("utf-8"):
        h0 = _u32_mul(h0 ^ b, FNV32_PRIME)
        h1 = _u32_mul(h1 ^ (b ^ FNV32_SALT_BYTE), FNV32_PRIME)
    return ((h1 & MASK30) << SHIFT32) | h0


def make_rng(seed_int: int) -> dict[str, int]:
    lo = seed_int & MASK32
    hi = (seed_int >> SHIFT32) & MASK32
    s = _u32_mul(lo ^ hi ^ WEYL32_STEP, MIX32_MUL_A)
    return {"state": s}


def rng_next_u32(rng: dict[str, int]) -> int:
    s = (rng["state"] + WEYL32_STEP) & MASK32
    rng["state"] = s
    z = s
    z = _u32_mul(z ^ (z >> SHIFT15), z | MULBERRY_ODD_OR_1)
    z2 = _u32_mul(z ^ (z >> SHIFT7), z | MULBERRY_ODD_OR_61)
    z = (z ^ ((z + z2) & MASK32)) & MASK32
    return (z ^ (z >> SHIFT14)) & MASK32


def rng_next_u62(rng: dict[str, int]) -> int:
    hi = rng_next_u32(rng) & MASK30
    lo = rng_next_u32(rng)
    return (hi << SHIFT32) | lo


def rng_rand_below(rng: dict[str, int], bound: int) -> int:
    if bound <= 1:
        return 0
    if bound <= (1 << SHIFT30):
        pow2 = 1
        while pow2 < bound:
            pow2 <<= 1
        top_mask = pow2 - 1
        while True:
            r32 = rng_next_u32(rng) & top_mask
            if r32 < bound:
                return r32
    limit = U62_COUNT - (U62_COUNT % bound)
    while True:
        r62 = rng_next_u62(rng)
        if r62 < limit:
            return r62 % bound


def rng_shuffle_inplace(rng: dict[str, int], arr: list[Any]) -> None:
    i = len(arr) - 1
    while i > 0:
        j = rng_rand_below(rng, i + 1)
        if i != j:
            arr[i], arr[j] = arr[j], arr[i]
        i -= 1


def rng_rand_below_big(rng: dict[str, int], bound_bi: int) -> int:
    if bound_bi <= 1:
        return 0
    bits = bound_bi.bit_length()
    chunks = (bits + SHIFT30 - 1) // SHIFT30
    top_bits = bits - (chunks - 1) * SHIFT30
    top_mask = (1 << top_bits) - 1
    while True:
        cand = rng_next_u32(rng) & top_mask
        for _ in range(chunks - 1):
            cand = cand * CHUNK30_BASE + (rng_next_u32(rng) & MASK30)
        if cand < bound_bi:
            return cand


def pick_weighted_index_bigfrac(
    rng: dict[str, int],
    scores_bf: Sequence[Fraction],
    eligible_indices: Sequence[int],
) -> int:
    prod_den = 1
    for idx in eligible_indices:
        s_bf = scores_bf[idx]
        if s_bf > 0:
            prod_den *= s_bf.denominator
    scaled_weights: list[int] = []
    total_w = 0
    for idx in eligible_indices:
        s_bf = scores_bf[idx]
        w = s_bf.numerator * (prod_den // s_bf.denominator) if s_bf > 0 else 0
        scaled_weights.append(w)
        total_w += w
    if total_w <= 0:
        return eligible_indices[0]
    pick = rng_rand_below_big(rng, total_w)
    acc = 0
    for pos, w in enumerate(scaled_weights):
        acc += w
        if pick < acc:
            return eligible_indices[pos]
    return eligible_indices[-1]


# ================================================================ 純 int64 定點快篩參考實作

def _mul_div_floor(a: int, b: int, c: int) -> int:
    return (a * b) // c


def _eval_int_knots(knots_s: Sequence[tuple[int, int]], daily_sub: int, stock_raw: int) -> int:
    if not knots_s:
        return 0
    last_idx = len(knots_s) - 1
    if daily_sub <= 0:
        return knots_s[last_idx][1]
    days_s = _mul_div_floor(stock_raw, SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE, daily_sub)
    if days_s <= knots_s[0][0]:
        return knots_s[0][1]
    if days_s >= knots_s[last_idx][0]:
        return knots_s[last_idx][1]
    for idx in range(last_idx):
        x0, y0 = knots_s[idx]
        x1, y1 = knots_s[idx + 1]
        if days_s <= x1:
            if x1 <= x0:
                return y0
            return y0 + _mul_div_floor(y1 - y0, days_s - x0, x1 - x0)
    return knots_s[last_idx][1]


def _integrate_int_knots(
    knots_s: Sequence[tuple[int, int]],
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
        silver_s = _mul_div_floor(q_hi_raw - q_lo_raw, floor_p_s, qty_scale)
        return _mul_div_floor(silver_s, money_scale, SCREEN_PRICE_SCALE)
    days_mul = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
    d_lo = _mul_div_floor(q_lo_raw, days_mul, daily_sub)
    d_hi = _mul_div_floor(q_hi_raw, days_mul, daily_sub)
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
                p_l = y0 + _mul_div_floor(dy_k, l_d - x0, dx_k)
            if r_d < x1:
                p_r = y0 + _mul_div_floor(dy_k, r_d - x0, dx_k)
        area_sum += _mul_div_floor(p_l + p_r, w_d, TRAPEZOID_DIVISOR)
    last_x = knots_s[last_idx][0]
    if d_hi > last_x:
        tl = last_x if d_lo <= last_x else d_lo
        tw = d_hi - tl
        if tw > 0:
            area_sum += floor_p_s * tw
    if area_sum <= 0:
        return 0
    silver_scaled = _mul_div_floor(
        area_sum, daily_sub, SCREEN_DAYS_SCALE * SCREEN_RATE_EXTRA * qty_scale
    )
    return _mul_div_floor(silver_scaled, money_scale, SCREEN_PRICE_SCALE)


class _IntIntelCache:
    def __init__(self, it: CityMarketIntel) -> None:
        self.intel = it
        self.qty_scale = it.qty_scale
        self.money_scale = it.money_scale
        self.k_buy_s = (it._k_buy.numerator * SCREEN_PRICE_SCALE) // it._k_buy.denominator
        self.k_sell_s = (it._k_sell.numerator * SCREEN_PRICE_SCALE) // it._k_sell.denominator
        self.is_fb = isinstance(it.price_model, FiveBandPriceModel)
        self.knots: dict[str, list[tuple[int, int]]] = {}
        self.daily_sub: dict[str, int] = {}
        self.dd_sub: dict[str, int] = {}
        self.spot_s: dict[str, int] = {}
        self.orders_s: dict[str, list[tuple[int, int]]] = {}

    def knots_of(self, gid: str) -> list[tuple[int, int]]:
        if gid not in self.knots:
            if not self.is_fb:
                self.knots[gid] = []
            else:
                pm = cast(FiveBandPriceModel, self.intel.price_model)
                raw_k = pm.clamped_days_knots(gid, is_specialty=self.intel.is_specialty(gid))
                self.knots[gid] = [
                    (
                        (x.numerator * SCREEN_DAYS_SCALE) // x.denominator,
                        (y.numerator * SCREEN_PRICE_SCALE) // y.denominator,
                    )
                    for x, y in raw_k
                ]
        return self.knots[gid]

    def daily_sub_of(self, gid: str) -> int:
        if gid not in self.daily_sub:
            d = self.intel.consumption_of(gid)
            self.daily_sub[gid] = (d.numerator * self.qty_scale * SCREEN_RATE_EXTRA) // d.denominator
        return self.daily_sub[gid]

    def dd_sub_of(self, gid: str) -> int:
        if gid not in self.dd_sub:
            d = self.intel.net_daily_drawdown_of(gid)
            self.dd_sub[gid] = (d.numerator * self.qty_scale * SCREEN_RATE_EXTRA) // d.denominator
        return self.dd_sub[gid]

    def spot_of(self, gid: str) -> int:
        if gid not in self.spot_s:
            if self.is_fb:
                self.spot_s[gid] = _eval_int_knots(
                    self.knots_of(gid), self.daily_sub_of(gid), self.intel.stock_of(gid).raw
                )
            else:
                px = self.intel.current_price(gid)
                self.spot_s[gid] = (px.numerator * SCREEN_PRICE_SCALE) // px.denominator
        return self.spot_s[gid]

    def orders_of(self, gid: str) -> list[tuple[int, int]]:
        if gid not in self.orders_s:
            self.orders_s[gid] = [
                (
                    o.remaining_qty.raw,
                    (o.effective_unit_price.numerator * SCREEN_PRICE_SCALE)
                    // o.effective_unit_price.denominator,
                )
                for o in self.intel.buy_orders_of(gid)
            ]
        return self.orders_s[gid]


def _merge_buy_orders_with_market_int(
    knots_s: Sequence[tuple[int, int]],
    daily_sub: int,
    base_stock_raw: int,
    orders_s: Sequence[tuple[int, int]],
    max_total_q_raw: int,
) -> tuple[list[tuple[int, int, int, int]], int, int]:
    if max_total_q_raw <= 0 or not knots_s:
        return ([], 0, 0)
    last_idx = len(knots_s) - 1
    floor_p_s = knots_s[last_idx][1]
    pieces: list[tuple[int, int, int]] = []
    if daily_sub <= 0:
        pieces.append((-1, floor_p_s, floor_p_s))
    else:
        days_mul = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE
        d_start = _mul_div_floor(base_stock_raw, days_mul, daily_sub)
        for idx in range(last_idx):
            xa, ya = knots_s[idx]
            xb, yb = knots_s[idx + 1]
            if xb <= d_start:
                continue
            left_d = xa if d_start <= xa else d_start
            left_p = ya
            if left_d != xa and xb > xa:
                left_p = ya + _mul_div_floor(yb - ya, left_d - xa, xb - xa)
            dx_raw = _mul_div_floor(xb - left_d, daily_sub, days_mul)
            if dx_raw > 0:
                pieces.append((dx_raw, left_p, yb))
        pieces.append((-1, floor_p_s, floor_p_s))

    segments: list[tuple[int, int, int, int]] = []
    q_cur = 0
    ord_consumed = 0
    mkt_added = 0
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
                ord_consumed += take_q
            ord_idx += 1
            continue
        if rem_dx < 0:
            segments.append((q_cur, max_total_q_raw, mkt_p0, mkt_p0))
            mkt_added += need
            q_cur = max_total_q_raw
            break
        if has_ord and mkt_p1 < ord_px < mkt_p0:
            split_dx = _mul_div_floor(rem_dx, mkt_p0 - ord_px, mkt_p0 - mkt_p1)
            take_q = split_dx if split_dx <= need else need
            if take_q > 0:
                end_p = (
                    ord_px
                    if take_q == split_dx
                    else mkt_p0 - _mul_div_floor(mkt_p0 - mkt_p1, take_q, rem_dx)
                )
                segments.append((q_cur, q_cur + take_q, mkt_p0, end_p))
                q_cur += take_q
                mkt_added += take_q
                rem_dx -= take_q
                mkt_p0 = end_p
            else:
                mkt_p0 = ord_px
            if rem_dx <= 0:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = pieces[mkt_idx]
        else:
            take_q = rem_dx if rem_dx <= need else need
            if take_q > 0:
                end_p = (
                    mkt_p1
                    if take_q == rem_dx
                    else mkt_p0 - _mul_div_floor(mkt_p0 - mkt_p1, take_q, rem_dx)
                )
                segments.append((q_cur, q_cur + take_q, mkt_p0, end_p))
                q_cur += take_q
                mkt_added += take_q
                rem_dx -= take_q
                if rem_dx <= 0:
                    mkt_idx += 1
                    rem_dx, mkt_p0, mkt_p1 = pieces[mkt_idx]
                else:
                    mkt_p0 = end_p
            else:
                mkt_idx += 1
                rem_dx, mkt_p0, mkt_p1 = pieces[mkt_idx]
    return (segments, ord_consumed, mkt_added)


def _max_sell_int(
    cache: _IntIntelCache,
    gid: str,
    min_mkt_price_s: int,
    max_qty_raw: int,
    stock_override_raw: int = -1,
) -> int:
    if max_qty_raw <= 0:
        return 0
    ord_cap_raw = 0
    for oq, op in cache.orders_of(gid):
        if op >= min_mkt_price_s:
            ord_cap_raw += oq
            if ord_cap_raw >= max_qty_raw:
                return max_qty_raw
    sb_raw = stock_override_raw if stock_override_raw >= 0 else cache.intel.stock_of(gid).raw
    daily_sub = cache.daily_sub_of(gid)
    if not cache.is_fb:
        cur_s = cache.spot_of(gid)
        return max_qty_raw if cur_s >= min_mkt_price_s else min(max_qty_raw, ord_cap_raw)
    knots_s = cache.knots_of(gid)
    last_idx = len(knots_s) - 1
    y_ceil = knots_s[0][1]
    y_floor = knots_s[last_idx][1]
    if daily_sub <= 0:
        return max_qty_raw if y_floor >= min_mkt_price_s else min(max_qty_raw, ord_cap_raw)
    if min_mkt_price_s > y_ceil:
        return min(max_qty_raw, ord_cap_raw)
    if min_mkt_price_s <= y_floor:
        return max_qty_raw
    d_max_s = 0
    for idx in range(last_idx - 1, -1, -1):
        xa, ya = knots_s[idx]
        xb, yb = knots_s[idx + 1]
        if yb >= min_mkt_price_s:
            d_max_s = xb
            break
        if ya >= min_mkt_price_s:
            d_max_s = xa + _mul_div_floor(xb - xa, ya - min_mkt_price_s, ya - yb)
            break
    max_stock_raw = _mul_div_floor(d_max_s, daily_sub, SCREEN_DAYS_SCALE * SCREEN_RATE_EXTRA)
    mkt_cap_raw = max(0, max_stock_raw - sb_raw)
    return min(max_qty_raw, ord_cap_raw + mkt_cap_raw)


def _integrate_int_intel(
    cache: _IntIntelCache, gid: str, q_lo_raw: int, q_hi_raw: int
) -> int:
    if q_hi_raw <= q_lo_raw:
        return 0
    if cache.is_fb:
        return _integrate_int_knots(
            cache.knots_of(gid),
            cache.daily_sub_of(gid),
            q_lo_raw,
            q_hi_raw,
            cache.qty_scale,
            cache.money_scale,
        )
    mid_px_s = cache.spot_of(gid)
    silver_s = _mul_div_floor(q_hi_raw - q_lo_raw, mid_px_s, cache.qty_scale)
    return _mul_div_floor(silver_s, cache.money_scale, SCREEN_PRICE_SCALE)


def _integrate_merged_int_money(
    segs: Sequence[tuple[int, int, int, int]], qty_scale: int, money_scale: int
) -> int:
    silver_s = 0
    for q0, q1, p0, p1 in segs:
        if q1 > q0:
            mid_p = (p0 + p1) // TRAPEZOID_DIVISOR
            silver_s += _mul_div_floor(q1 - q0, mid_p, qty_scale)
    return _mul_div_floor(silver_s, money_scale, SCREEN_PRICE_SCALE)


def fast_screen_route_int(
    *,
    origin_cache: _IntIntelCache,
    dest_cache: _IntIntelCache,
    remaining_space_micro: int,
    available_cash_raw: int,
    unlimited_cash: bool,
    per_good_spaces_micro: Mapping[str, int],
    default_space_micro: int,
    leftover_goods: Mapping[str, tuple[Quantity, Fraction, CargoLotAge]] | None,
    config: TraderAIConfig,
    voyage_days_scaled: int = 0,
) -> tuple[int, int, dict[str, int], dict[str, int]]:
    origin_intel = origin_cache.intel
    dest_intel = dest_cache.intel
    qty_scale = origin_cache.qty_scale
    money_scale = origin_cache.money_scale
    k_a = origin_cache.k_buy_s
    k_b = dest_cache.k_sell_s
    k_sell_a = origin_cache.k_sell_s
    both_five_band = origin_cache.is_fb and dest_cache.is_fb
    has_voyage_proj = voyage_days_scaled > 0
    days_mul = SCREEN_RATE_EXTRA * SCREEN_DAYS_SCALE

    leftover_gain_raw = 0
    leftover_base_raw = 0
    dest_offsets: dict[str, int] = {}
    dest_mkt_offsets: dict[str, int] = {}
    dest_rem_orders_s: dict[str, list[tuple[int, int]]] = {}

    if leftover_goods and k_b > 0:
        step_s = (
            config.hop_discount_step.numerator * SCREEN_PRICE_SCALE
        ) // config.hop_discount_step.denominator
        min_ratio_s = (
            config.min_discount_floor_ratio.numerator * SCREEN_PRICE_SCALE
        ) // config.min_discount_floor_ratio.denominator
        for gid in sorted(leftover_goods.keys()):
            qty_l, avg_cost, age = leftover_goods[gid]
            if qty_l.raw <= 0:
                continue
            avg_cost_s = (avg_cost.numerator * SCREEN_PRICE_SCALE) // avg_cost.denominator
            next_hops = age.hops_held + 1
            floor_ratio_s = max(
                min_ratio_s, SCREEN_PRICE_SCALE - max(0, next_hops - 1) * step_s
            )
            min_net_s = _mul_div_floor(avg_cost_s, floor_ratio_s, SCREEN_PRICE_SCALE)
            min_mkt_s = _mul_div_floor(min_net_s, SCREEN_PRICE_SCALE, k_b)
            sb_orig = dest_intel.stock_of(gid).raw
            sb = sb_orig
            if has_voyage_proj:
                dd_sub = dest_cache.dd_sub_of(gid)
                if dd_sub > 0:
                    sb = max(0, sb_orig - _mul_div_floor(dd_sub, voyage_days_scaled, days_mul))
            q_sell_raw = _max_sell_int(dest_cache, gid, min_mkt_s, qty_l.raw, sb)
            if q_sell_raw <= 0:
                continue
            orders_s = dest_cache.orders_of(gid)
            ord_cons_raw = 0
            mkt_add_raw = q_sell_raw
            if not orders_s:
                dest_gross_raw = _integrate_int_intel(dest_cache, gid, sb, sb + q_sell_raw)
            elif dest_cache.is_fb:
                mr_segs, ord_cons_raw, mkt_add_raw = _merge_buy_orders_with_market_int(
                    dest_cache.knots_of(gid),
                    dest_cache.daily_sub_of(gid),
                    sb,
                    orders_s,
                    q_sell_raw,
                )
                dest_gross_raw = _integrate_merged_int_money(
                    mr_segs, qty_scale, money_scale
                )
            else:
                dest_gross_raw = _integrate_int_intel(dest_cache, gid, sb, sb + q_sell_raw)
            dest_net_raw = _mul_div_floor(dest_gross_raw, k_b, SCREEN_PRICE_SCALE)
            min_req_silver_s = _mul_div_floor(q_sell_raw, min_net_s, qty_scale)
            min_req_raw = _mul_div_floor(min_req_silver_s, money_scale, SCREEN_PRICE_SCALE)
            if dest_net_raw < min_req_raw:
                continue
            sa = origin_intel.stock_of(gid).raw
            orig_gross_raw = _integrate_int_intel(origin_cache, gid, sa, sa + q_sell_raw)
            orig_net_raw = _mul_div_floor(orig_gross_raw, k_sell_a, SCREEN_PRICE_SCALE)
            if dest_net_raw > orig_net_raw:
                leftover_gain_raw += dest_net_raw - orig_net_raw
                leftover_base_raw += orig_net_raw
                dest_offsets[gid] = q_sell_raw
                dest_mkt_offsets[gid] = mkt_add_raw
                if orders_s:
                    rem_c = ord_cons_raw
                    rem_list: list[tuple[int, int]] = []
                    for oq, op in orders_s:
                        if rem_c <= 0:
                            rem_list.append((oq, op))
                        elif oq <= rem_c:
                            rem_c -= oq
                        else:
                            rem_list.append((oq - rem_c, op))
                            rem_c = 0
                    dest_rem_orders_s[gid] = rem_list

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
            unit_sp = per_good_spaces_micro.get(gid, default_space_micro)
            p_a = origin_cache.spot_of(gid)
            sb_orig = dest_intel.stock_of(gid).raw
            sb = sb_orig
            if has_voyage_proj:
                dd_sub2 = dest_cache.dd_sub_of(gid)
                if dd_sub2 > 0:
                    sb = max(0, sb_orig - _mul_div_floor(dd_sub2, voyage_days_scaled, days_mul))
            sb_eff = sb + dest_mkt_offsets.get(gid, 0)
            if sb_eff == sb_orig:
                p_b = dest_cache.spot_of(gid)
            elif dest_cache.is_fb:
                p_b = _eval_int_knots(dest_cache.knots_of(gid), dest_cache.daily_sub_of(gid), sb_eff)
            else:
                p_b = dest_cache.spot_of(gid)
            rem_ord = dest_rem_orders_s.get(gid, dest_cache.orders_of(gid))
            p_b_top = max(p_b, rem_ord[0][1]) if rem_ord else p_b
            if k_b <= 0 or (p_b_top * k_b) <= (p_a * k_a):
                quick_rejects += 1
                continue
            max_q_space = _mul_div_floor(remaining_space_micro, qty_scale, unit_sp)
            q_cap = min(sa, max_q_space)
            if q_cap <= 0:
                continue

            good_segs: list[tuple[int, int, int, int]] = []
            if both_five_band:
                fk_a = origin_cache.knots_of(gid)
                fk_b = dest_cache.knots_of(gid)
                da = origin_cache.daily_sub_of(gid)
                db = dest_cache.daily_sub_of(gid)
                if not rem_ord:
                    pts_set = {0, q_cap}
                    if da > 0:
                        for dk, _ in fk_a:
                            qp = sa - _mul_div_floor(dk, da, days_mul)
                            if 0 < qp < q_cap:
                                pts_set.add(qp)
                    if db > 0:
                        for dk, _ in fk_b:
                            qp2 = _mul_div_floor(dk, db, days_mul) - sb_eff
                            if 0 < qp2 < q_cap:
                                pts_set.add(qp2)
                    pts = sorted(pts_set)
                    qa = pts[0]
                    ma = (
                        _mul_div_floor(_eval_int_knots(fk_b, db, sb_eff + qa), k_b, SCREEN_PRICE_SCALE)
                        - _mul_div_floor(_eval_int_knots(fk_a, da, sa - qa), k_a, SCREEN_PRICE_SCALE)
                    )
                    for pidx in range(len(pts) - 1):
                        if ma <= 0:
                            break
                        qb = pts[pidx + 1]
                        mb = (
                            _mul_div_floor(_eval_int_knots(fk_b, db, sb_eff + qb), k_b, SCREEN_PRICE_SCALE)
                            - _mul_div_floor(_eval_int_knots(fk_a, da, sa - qb), k_a, SCREEN_PRICE_SCALE)
                        )
                        x0_m = _mul_div_floor(qa, unit_sp, qty_scale)
                        y0_s = _mul_div_floor(ma, SCREEN_SPACE_SCALE, unit_sp)
                        if mb >= 0:
                            x1_m = _mul_div_floor(qb, unit_sp, qty_scale)
                            y1_s = _mul_div_floor(mb, SCREEN_SPACE_SCALE, unit_sp)
                            if x1_m > x0_m:
                                good_segs.append((x0_m, x1_m, y0_s, y1_s))
                            if mb == 0:
                                break
                            qa = qb
                            ma = mb
                        else:
                            denom = ma - mb
                            q_star = qa + _mul_div_floor(qb - qa, ma, denom) if denom > 0 else qa
                            xs_m = _mul_div_floor(q_star, unit_sp, qty_scale)
                            if xs_m > x0_m:
                                good_segs.append((x0_m, xs_m, y0_s, 0))
                            break
                else:
                    d_segs, _, _ = _merge_buy_orders_with_market_int(fk_b, db, sb_eff, rem_ord, q_cap)
                    a_pts_set: set[int] = set()
                    if da > 0:
                        for dk, _ in fk_a:
                            qp3 = sa - _mul_div_floor(dk, da, days_mul)
                            if 0 < qp3 < q_cap:
                                a_pts_set.add(qp3)
                    a_pts = sorted(a_pts_set)
                    stopped = False
                    for bq0, bq1, bp0, bp1 in d_segs:
                        if stopped or bq1 <= bq0:
                            continue
                        sub_pts = [bq0] + [qp for qp in a_pts if bq0 < qp < bq1] + [bq1]
                        b_span = bq1 - bq0
                        for sidx in range(len(sub_pts) - 1):
                            qa2 = sub_pts[sidx]
                            qb2 = sub_pts[sidx + 1]
                            pa_qa = _eval_int_knots(fk_a, da, sa - qa2)
                            pb_qa = bp0 if bp0 == bp1 else bp0 + _mul_div_floor(bp1 - bp0, qa2 - bq0, b_span)
                            ma2 = _mul_div_floor(pb_qa, k_b, SCREEN_PRICE_SCALE) - _mul_div_floor(pa_qa, k_a, SCREEN_PRICE_SCALE)
                            if ma2 <= 0:
                                stopped = True
                                break
                            pa_qb = _eval_int_knots(fk_a, da, sa - qb2)
                            pb_qb = bp0 if bp0 == bp1 else bp0 + _mul_div_floor(bp1 - bp0, qb2 - bq0, b_span)
                            mb2 = _mul_div_floor(pb_qb, k_b, SCREEN_PRICE_SCALE) - _mul_div_floor(pa_qb, k_a, SCREEN_PRICE_SCALE)
                            x0_m2 = _mul_div_floor(qa2, unit_sp, qty_scale)
                            y0_s2 = _mul_div_floor(ma2, SCREEN_SPACE_SCALE, unit_sp)
                            if mb2 >= 0:
                                x1_m2 = _mul_div_floor(qb2, unit_sp, qty_scale)
                                y1_s2 = _mul_div_floor(mb2, SCREEN_SPACE_SCALE, unit_sp)
                                if x1_m2 > x0_m2:
                                    good_segs.append((x0_m2, x1_m2, y0_s2, y1_s2))
                                if mb2 == 0:
                                    stopped = True
                                    break
                            else:
                                denom2 = ma2 - mb2
                                q_star2 = qa2 + _mul_div_floor(qb2 - qa2, ma2, denom2) if denom2 > 0 else qa2
                                xs_m2 = _mul_div_floor(q_star2, unit_sp, qty_scale)
                                if xs_m2 > x0_m2:
                                    good_segs.append((x0_m2, xs_m2, y0_s2, 0))
                                stopped = True
                                break
                    good_rem_orders[gid] = list(rem_ord)
            else:
                m0 = _mul_div_floor(p_b_top, k_b, SCREEN_PRICE_SCALE) - _mul_div_floor(p_a, k_a, SCREEN_PRICE_SCALE)
                if m0 > 0:
                    qx1 = _mul_div_floor(q_cap, unit_sp, qty_scale)
                    if qx1 > 0:
                        good_segs.append((0, qx1, _mul_div_floor(m0, SCREEN_SPACE_SCALE, unit_sp), 0))
                    if rem_ord:
                        good_rem_orders[gid] = list(rem_ord)

            if good_segs:
                segs_by_good[gid] = good_segs
                unit_spaces[gid] = unit_sp
                good_curve_meta[gid] = (sa, sb_eff)

    est_buy_qty_raw: dict[str, int] = {}
    new_buy_cost_raw = 0
    new_profit_raw = 0

    if segs_by_good:
        gids = sorted(segs_by_good.keys())
        alloc_sp: dict[str, int] = {g: 0 for g in gids}
        snapshots: list[dict[str, int]] = [] if unlimited_cash else [dict(alloc_sp)]
        hset: set[int] = set()
        horiz_by_y: dict[int, list[tuple[str, int, int]]] = {}
        slope_entries: list[list[Any]] = []
        for g in gids:
            seg_list = segs_by_good[g]
            s_segs: list[tuple[int, int, int, int]] = []
            prev_y1: int | None = None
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
                    s_segs.append((y0, y1, x1 - x0, y0 - y1))
            slope_entries.append([g, s_segs, seg_list, len(s_segs), 0, is_mono])

        heights = sorted(hset, reverse=True)
        rem = remaining_space_micro
        n_h = len(heights)
        for hidx, hy in enumerate(heights):
            if rem <= 0:
                break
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
                sg: str = se[0]
                s_segs_e: list[tuple[int, int, int, int]] = se[1]
                n_s: int = se[3]
                if se[5]:
                    c: int = se[4]
                    while c < n_s and s_segs_e[c][1] >= hy:
                        c += 1
                    se[4] = c
                    if c < n_s:
                        sy0, sy1, s_dx, s_dy = s_segs_e[c]
                        if sy0 >= hy and sy1 <= ny:
                            need_g = _mul_div_floor(dy, s_dx, s_dy)
                            if need_g > 0:
                                active_needs.append((sg, need_g))
                                needed_space += need_g
                else:
                    for x0, x1, y0, y1 in se[2]:
                        if y0 > y1 and y0 >= hy and y1 <= ny:
                            need_g2 = _mul_div_floor(dy, x1 - x0, y0 - y1)
                            if need_g2 > 0:
                                active_needs.append((sg, need_g2))
                                needed_space += need_g2
                            break
            if needed_space <= 0:
                continue
            if needed_space <= rem:
                for ag, ng in active_needs:
                    alloc_sp[ag] += ng
                rem -= needed_space
                if not unlimited_cash:
                    snapshots.append(dict(alloc_sp))
            else:
                for ag, ng in active_needs:
                    alloc_sp[ag] += _mul_div_floor(rem, ng, needed_space)
                rem = 0
                if not unlimited_cash:
                    snapshots.append(dict(alloc_sp))
                break

        def _snap_cost(sp_map: Mapping[str, int]) -> int:
            c_tot = 0
            for g_c, sp_c in sp_map.items():
                if sp_c > 0:
                    sa_g = good_curve_meta[g_c][0]
                    q_c = min(sa_g, _mul_div_floor(sp_c, qty_scale, unit_spaces[g_c]))
                    if q_c > 0:
                        gross = _integrate_int_intel(origin_cache, g_c, sa_g - q_c, sa_g)
                        c_tot += _mul_div_floor(gross, k_a, SCREEN_PRICE_SCALE)
            return c_tot

        chosen_sp: Mapping[str, int] = alloc_sp
        if not unlimited_cash:
            full_c = _snap_cost(alloc_sp)
            if full_c > available_cash_raw and full_c > 0:
                lo_s = snapshots[0]
                hi_s = snapshots[-1]
                lo_c = 0
                hi_c = full_c
                for sidx in range(len(snapshots) - 1):
                    c_nxt = _snap_cost(snapshots[sidx + 1])
                    if c_nxt > available_cash_raw:
                        lo_s = snapshots[sidx]
                        hi_s = snapshots[sidx + 1]
                        hi_c = c_nxt
                        break
                    lo_c = c_nxt
                cash_span = hi_c - lo_c
                cash_rem = min(max(0, available_cash_raw - lo_c), max(0, cash_span))
                chosen_sp = {
                    g: (
                        lo_s.get(g, 0)
                        + _mul_div_floor(hi_s.get(g, 0) - lo_s.get(g, 0), cash_rem, cash_span)
                        if cash_span > 0
                        else lo_s.get(g, 0)
                    )
                    for g in gids
                }

        for g in gids:
            sp_m = chosen_sp.get(g, 0)
            if sp_m <= 0:
                continue
            q_raw = _mul_div_floor(sp_m, qty_scale, unit_spaces[g])
            if q_raw <= 0:
                continue
            sa_g, sb_eff_g = good_curve_meta[g]
            q_raw = min(q_raw, sa_g)
            if q_raw <= 0:
                continue
            bc_gross = _integrate_int_intel(origin_cache, g, sa_g - q_raw, sa_g)
            bc_raw = _mul_div_floor(bc_gross, k_a, SCREEN_PRICE_SCALE)
            rem_ord_g = good_rem_orders.get(g, [])
            if not rem_ord_g:
                if dest_cache.is_fb:
                    sr_gross = _integrate_int_knots(
                        dest_cache.knots_of(g),
                        dest_cache.daily_sub_of(g),
                        sb_eff_g,
                        sb_eff_g + q_raw,
                        qty_scale,
                        money_scale,
                    )
                else:
                    sr_gross = _integrate_int_intel(dest_cache, g, sb_eff_g, sb_eff_g + q_raw)
            elif dest_cache.is_fb:
                mr_segs_g, _, _ = _merge_buy_orders_with_market_int(
                    dest_cache.knots_of(g),
                    dest_cache.daily_sub_of(g),
                    sb_eff_g,
                    rem_ord_g,
                    q_raw,
                )
                sr_gross = _integrate_merged_int_money(mr_segs_g, qty_scale, money_scale)
            else:
                top_px_s = rem_ord_g[0][1]
                sr_gross = _mul_div_floor(
                    _mul_div_floor(q_raw, top_px_s, qty_scale),
                    money_scale,
                    SCREEN_PRICE_SCALE,
                )
            sr_raw = _mul_div_floor(sr_gross, k_b, SCREEN_PRICE_SCALE)
            gp_raw = sr_raw - bc_raw
            if gp_raw > 0:
                est_buy_qty_raw[g] = q_raw
                new_buy_cost_raw += bc_raw
                new_profit_raw += gp_raw

    total_net_raw = new_profit_raw + leftover_gain_raw
    total_cap_raw = new_buy_cost_raw + leftover_base_raw
    min_profit_raw = (
        config.min_dispatch_profit.numerator * money_scale
    ) // config.min_dispatch_profit.denominator
    min_roi_s = (
        config.min_dispatch_roi.numerator * SCREEN_PRICE_SCALE
    ) // config.min_dispatch_roi.denominator
    if total_net_raw <= 0 or total_net_raw < min_profit_raw:
        return (0, quick_rejects, {}, {})
    if total_cap_raw > 0 and total_net_raw < _mul_div_floor(
        total_cap_raw, min_roi_s, SCREEN_PRICE_SCALE
    ):
        return (0, quick_rejects, {}, {})
    return (total_net_raw, quick_rejects, est_buy_qty_raw, dest_offsets)


# ================================================================ 黃金案例分段建構

def _build_section1_config_and_prng() -> dict[str, Any]:
    valid_exp = FleetExpansionConfig(
        enabled=True,
        review_interval_days=14,
        min_recent_trade_load_ratio=Fraction(7, 10),
        max_ships_per_fleet=6,
        cash_reserve_after_purchase=Fraction(25000, 1),
        ship_purchase_cost_by_type={"niaochuan": Fraction(4500, 1), "fuchuan": Fraction(12000, 1)},
        max_new_ships_per_trader_per_review=2,
        min_trips_since_last_expansion=3,
        working_capital_per_existing_ship=Fraction(2000, 1),
        require_retained_earnings_only=True,
        require_positive_recent_operating_profit=True,
    )
    valid_cfg = TraderAIConfig(
        min_dispatch_profit=Fraction(50, 1),
        min_dispatch_roi=Fraction(1, 20),
        idle_recheck_ticks=12,
        hop_discount_step=Fraction(1, 10),
        min_discount_floor_ratio=Fraction(6, 10),
        max_cargo_hops=4,
        max_cargo_hold_ticks=120,
        initial_stagger_max_ticks=24,
        initial_stagger_seed=42,
        include_port_stay_in_score=True,
        compare_empty_reposition_against_local=True,
        in_transit_cargo_discount_ratio=Fraction(1, 2),
        planned_return_reservation_ratio=Fraction(3, 5),
        home_port_return_priority_multiplier=Fraction(5, 4),
        home_port_max_away_hops=3,
        allow_reposition_piggyback_cargo=True,
        empty_reposition_vs_local_min_ratio=Fraction(11, 10),
        reposition_origin_reservation_ratio=Fraction(2, 5),
        voyage_consumption_projection_ratio=Fraction(3, 4),
        fleet_expansion=valid_exp,
        same_owner_reservation_only=True,
        enable_freshness_risk_discount=True,
        freshness_discount_horizon_days=20,
        freshness_min_confidence_ratio=Fraction(3, 4),
        enable_top_k_route_dispersion=True,
        dispersion_top_k=4,
        dispersion_score_min_ratio=Fraction(9, 10),
        enable_home_port_preventive_restock=True,
        preventive_restock_low_stock_days=Fraction(12, 1),
        preventive_restock_priority_multiplier=Fraction(7, 4),
        preventive_restock_good_ids=frozenset({"rice", "salt"}),
    )

    exp_bad_cases: list[dict[str, Any]] = [
        {"fields": {"enabled": "yes"}, "error": "TypeError"},
        {"fields": {"review_interval_days": 0}, "error": "ValueError"},
        {"fields": {"min_recent_trade_load_ratio": "0"}, "error": "ValueError"},
        {"fields": {"min_recent_trade_load_ratio": "1.1"}, "error": "ValueError"},
        {"fields": {"ship_purchase_cost_by_type": {"niaochuan": "0"}}, "error": "ValueError"},
    ]
    cfg_bad_cases: list[dict[str, Any]] = [
        {
            "fields": {
                "min_dispatch_profit": "-1",
                "min_dispatch_roi": "0",
                "idle_recheck_ticks": 6,
                "hop_discount_step": "0.1",
                "min_discount_floor_ratio": "0.5",
                "max_cargo_hops": 3,
                "max_cargo_hold_ticks": 96,
            },
            "error": "ValueError",
        },
        {
            "fields": {
                "min_dispatch_profit": "10",
                "min_dispatch_roi": "0.05",
                "idle_recheck_ticks": 0,
                "hop_discount_step": "0.1",
                "min_discount_floor_ratio": "0.5",
                "max_cargo_hops": 3,
                "max_cargo_hold_ticks": 96,
            },
            "error": "ValueError",
        },
        {
            "fields": {
                "min_dispatch_profit": "10",
                "min_dispatch_roi": "0.05",
                "idle_recheck_ticks": 6,
                "hop_discount_step": "0.1",
                "min_discount_floor_ratio": "1.2",
                "max_cargo_hops": 3,
                "max_cargo_hold_ticks": 96,
            },
            "error": "ValueError",
        },
        {
            "fields": {
                "min_dispatch_profit": "10",
                "min_dispatch_roi": "0.05",
                "idle_recheck_ticks": 6,
                "hop_discount_step": "0.1",
                "min_discount_floor_ratio": "0.5",
                "max_cargo_hops": 3,
                "max_cargo_hold_ticks": 96,
                "home_port_return_priority_multiplier": "0.9",
            },
            "error": "ValueError",
        },
    ]

    seed_strings = [
        "42|outbound|fl_t1|quanzhou|120",
        "42|advisor|owner_zhang",
        "0|negative_edge|-1",
        "中文測試|商會派班|澳門",
    ]
    hash_results = [hash_seed_u62(s) for s in seed_strings]

    rng1 = make_rng(42)
    arr24 = list(range(24))
    rng_shuffle_inplace(rng1, arr24)
    rng_neg = make_rng(-1)
    arr7 = list(range(7))
    rng_shuffle_inplace(rng_neg, arr7)

    scores = [
        Fraction(123456789012345, 7),
        Fraction(99999999999999, 11),
        Fraction(88888888888888, 13),
        Fraction(0, 1),
    ]
    eligible = [0, 1, 2]
    rng_pick = make_rng(hash_seed_u62(seed_strings[0]))
    picks = [pick_weighted_index_bigfrac(rng_pick, scores, eligible) for _ in range(12)]

    return {
        "valid_config_fields": {
            "min_dispatch_profit": bf_pair(valid_cfg.min_dispatch_profit),
            "min_dispatch_roi": bf_pair(valid_cfg.min_dispatch_roi),
            "idle_recheck_ticks": valid_cfg.idle_recheck_ticks,
            "hop_discount_step": bf_pair(valid_cfg.hop_discount_step),
            "min_discount_floor_ratio": bf_pair(valid_cfg.min_discount_floor_ratio),
            "max_cargo_hops": valid_cfg.max_cargo_hops,
            "max_cargo_hold_ticks": valid_cfg.max_cargo_hold_ticks,
            "initial_stagger_max_ticks": valid_cfg.initial_stagger_max_ticks,
            "initial_stagger_seed": valid_cfg.initial_stagger_seed,
            "include_port_stay_in_score": valid_cfg.include_port_stay_in_score,
            "compare_empty_reposition_against_local": valid_cfg.compare_empty_reposition_against_local,
            "in_transit_cargo_discount_ratio": bf_pair(valid_cfg.in_transit_cargo_discount_ratio),
            "planned_return_reservation_ratio": bf_pair(valid_cfg.planned_return_reservation_ratio),
            "home_port_return_priority_multiplier": bf_pair(valid_cfg.home_port_return_priority_multiplier),
            "home_port_max_away_hops": valid_cfg.home_port_max_away_hops,
            "allow_reposition_piggyback_cargo": valid_cfg.allow_reposition_piggyback_cargo,
            "empty_reposition_vs_local_min_ratio": bf_pair(valid_cfg.empty_reposition_vs_local_min_ratio),
            "reposition_origin_reservation_ratio": bf_pair(valid_cfg.reposition_origin_reservation_ratio),
            "voyage_consumption_projection_ratio": bf_pair(valid_cfg.voyage_consumption_projection_ratio),
            "same_owner_reservation_only": valid_cfg.same_owner_reservation_only,
            "enable_freshness_risk_discount": valid_cfg.enable_freshness_risk_discount,
            "freshness_discount_horizon_days": valid_cfg.freshness_discount_horizon_days,
            "freshness_min_confidence_ratio": bf_pair(valid_cfg.freshness_min_confidence_ratio),
            "enable_top_k_route_dispersion": valid_cfg.enable_top_k_route_dispersion,
            "dispersion_top_k": valid_cfg.dispersion_top_k,
            "dispersion_score_min_ratio": bf_pair(valid_cfg.dispersion_score_min_ratio),
            "enable_home_port_preventive_restock": valid_cfg.enable_home_port_preventive_restock,
            "preventive_restock_low_stock_days": bf_pair(valid_cfg.preventive_restock_low_stock_days),
            "preventive_restock_priority_multiplier": bf_pair(valid_cfg.preventive_restock_priority_multiplier),
            "preventive_restock_good_ids": sorted(valid_cfg.preventive_restock_good_ids),
            "fleet_expansion": {
                "enabled": valid_exp.enabled,
                "review_interval_days": valid_exp.review_interval_days,
                "min_recent_trade_load_ratio": bf_pair(valid_exp.min_recent_trade_load_ratio),
                "max_ships_per_fleet": valid_exp.max_ships_per_fleet,
                "cash_reserve_after_purchase": bf_pair(valid_exp.cash_reserve_after_purchase),
                "ship_purchase_cost_by_type": {
                    k: bf_pair(v) for k, v in sorted(valid_exp.ship_purchase_cost_by_type.items())
                },
                "max_new_ships_per_trader_per_review": valid_exp.max_new_ships_per_trader_per_review,
                "min_trips_since_last_expansion": valid_exp.min_trips_since_last_expansion,
                "working_capital_per_existing_ship": bf_pair(valid_exp.working_capital_per_existing_ship),
                "require_retained_earnings_only": valid_exp.require_retained_earnings_only,
                "require_positive_recent_operating_profit": valid_exp.require_positive_recent_operating_profit,
            },
        },
        "exp_bad_cases": exp_bad_cases,
        "cfg_bad_cases": cfg_bad_cases,
        "seed_strings": seed_strings,
        "hash_u62": hash_results,
        "shuffle_42_n24": arr24,
        "shuffle_neg1_n7": arr7,
        "weighted_scores": [bf_pair(s) for s in scores],
        "weighted_eligible": eligible,
        "weighted_picks": picks,
    }


def _build_section2_city_intel_and_advisor_bridge() -> dict[str, Any]:
    profiles = {
        "rice": _good_profile(10, Fraction(1, 2)),
        "silk": _good_profile(80, Fraction(7, 10)),
        "iron": _good_profile(24, Fraction(3, 5)),
    }
    pm = FiveBandPriceModel(profiles)
    tax = Fraction(1, 20)
    cons = DailyConsumptionSnapshot.from_mapping(
        {
            "rice": Fraction(20, 1),
            "silk": Fraction(13, 37),
            "iron": Fraction(0, 1),
        }
    )
    true_cons = DailyConsumptionSnapshot.from_mapping(
        {
            "rice": Fraction(24, 1),
            "silk": Fraction(13, 37),
            "iron": Fraction(5, 1),
        }
    )
    orders_map = {
        "rice": (
            BuyOrderIntelEntry(Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE), Fraction(13, 1)),
            BuyOrderIntelEntry(Quantity(raw=4 * QTY_SCALE, scale=QTY_SCALE), Fraction(105, 10)),
        ),
        "iron": (
            BuyOrderIntelEntry(Quantity(raw=3 * QTY_SCALE, scale=QTY_SCALE), Fraction(9, 1)),
        ),
    }
    intel = CityMarketIntel(
        city_id="quanzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=tax,
        price_model=pm,
        daily_consumption=cons,
        specialty_goods=frozenset({"silk"}),
        stocks_by_good={
            "rice": Quantity(raw=40 * QTY_SCALE, scale=QTY_SCALE),
            "silk": Quantity(raw=6 * QTY_SCALE, scale=QTY_SCALE),
            "iron": Quantity(raw=15 * QTY_SCALE, scale=QTY_SCALE),
        },
        observed_tick=48,
        buy_orders_by_good=orders_map,
        true_daily_consumption=true_cons,
        local_daily_production={"rice": Fraction(7, 2), "silk": Fraction(2, 1)},
        total_population=18500,
        active_workshop_counts_by_good={"silk": 3, "iron": 0},
    )

    spot_prices = {g: bf_pair(intel.current_price(g)) for g in ("rice", "silk", "iron")}
    drawdowns = {g: bf_pair(intel.net_daily_drawdown_of(g)) for g in ("rice", "silk", "iron")}
    buy_quotes = {}
    for g, q_w in (("rice", 10), ("silk", 4), ("iron", 5)):
        tr, tx, tot = intel.quote_buy_total(g, Quantity(raw=q_w * QTY_SCALE, scale=QTY_SCALE))
        buy_quotes[g] = [tr.raw, tx.raw, tot.raw]

    sell_quotes = {}
    for g, q_w, off_w in (("rice", 12, 0), ("rice", 8, 20), ("silk", 5, 0), ("iron", 5, 0)):
        tr, tx, net = intel.quote_sell_net(
            g,
            Quantity(raw=q_w * QTY_SCALE, scale=QTY_SCALE),
            stock_offset=Quantity(raw=off_w * QTY_SCALE, scale=QTY_SCALE) if off_w > 0 else None,
        )
        sell_quotes[f"{g}_{q_w}_{off_w}"] = [tr.raw, tx.raw, net.raw]

    consumed_intel = intel.with_consumed_self_sale(
        {"rice": Quantity(raw=7 * QTY_SCALE, scale=QTY_SCALE), "iron": Quantity(raw=2 * QTY_SCALE, scale=QTY_SCALE)}
    )
    advisor_snap_check = {
        "tradable_goods": list(intel.list_tradable_goods()),
        "net_drawdown": {g: bf_pair(intel.net_daily_drawdown_of(g)) for g in intel.list_tradable_goods()},
        "k_buy": bf_pair(intel._k_buy),  # noqa: SLF001
        "k_sell": bf_pair(intel._k_sell),  # noqa: SLF001
    }

    # Live capture_live_city_intel 驗證（經真實 Market + Warehouse + PortBuyOrderBook）
    led = Ledger(MONEY_SCALE)
    c_acct = aid("city", "naha")
    t_acct = aid("city_treasury", "naha_treasury")
    g_acct = aid("gov", "ming")
    lord_acct = aid("city_lord", "naha_lord")
    for ac, bal in ((c_acct, 500_000), (t_acct, 200_000), (g_acct, 100_000), (lord_acct, 300_000)):
        led.register_account(ac, Money._from_trusted_raw(bal, MONEY_SCALE))
    wh = Warehouse(WarehouseId(WarehouseOwnerType.CITY, "naha", "naha"), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh.initialize_cold_start("rice", Quantity(raw=35 * QTY_SCALE, scale=QTY_SCALE), Money(raw=35 * 10 * MONEY_SCALE, scale=MONEY_SCALE))
    wh.initialize_cold_start("silk", Quantity(raw=2 * QTY_SCALE, scale=QTY_SCALE), Money(raw=2 * 80 * MONEY_SCALE, scale=MONEY_SCALE))
    dc_map = {"rice": Fraction(10, 1), "silk": Fraction(2, 1)}
    mkt = CityMarket(
        city_id="naha",
        ledger=led,
        city_account=c_acct,
        city_tax_account=t_acct,
        gov_account=g_acct,
        city_warehouse=wh,
        price_model=pm,
        trade_tax_rate=Fraction(1, 20),
        daily_consumption=DailyConsumptionSnapshot.from_mapping(dc_map),
        specialty_goods=frozenset({"silk"}),
    )
    book = PortBuyOrderBook(city_id="naha", qty_scale=QTY_SCALE)
    book.create_order(
        owner_account=lord_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="prj_naha_1",
        good_id="silk",
        quantity=Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE),
        max_unit_price=Fraction(110, 1),
        priority_rank=0,
        created_day=1,
    )
    book.create_order(
        owner_account=c_acct,
        purpose=BuyOrderPurpose.SHIPBUILDING,
        target_id="sb_naha_1",
        good_id="rice",
        quantity=Quantity(raw=12 * QTY_SCALE, scale=QTY_SCALE),
        max_unit_price=Fraction(14, 1),
        priority_rank=2,
        created_day=1,
        market_premium_multiplier=Fraction(21, 20),
    )

    class _CityShim:
        def __init__(self) -> None:
            self.city_id = "naha"
            self.market = mkt
            self.city_warehouse = wh
            self.buy_order_book = book
            self.tracked_goods = ("rice", "silk", "iron")
            self.active_daily_production_by_good = {"rice": Fraction(3, 2)}
            self.active_workshop_counts_by_good = {"rice": 1}
            self.total_population = 6400

    class _WorldShim:
        def __init__(self) -> None:
            self._c = _CityShim()
            self.config = type("_Cfg", (), {"qty_scale": QTY_SCALE, "money_scale": MONEY_SCALE})()

        def get_city(self, cid: str) -> Any:
            assert cid == "naha"
            return self._c

    live_snap = capture_live_city_intel(cast(Any, _WorldShim()), "naha", current_tick=72, include_buy_orders=True)

    return {
        "profiles": {g: profile_to_json(p) for g, p in sorted(profiles.items())},
        "intel": intel_to_json(intel),
        "spot_prices": spot_prices,
        "drawdowns": drawdowns,
        "buy_quotes": buy_quotes,
        "sell_quotes": sell_quotes,
        "consumed_intel": intel_to_json(consumed_intel),
        "advisor_snap_check": advisor_snap_check,
        "live_capture": {
            "daily_cons": {g: bf_pair(v) for g, v in dc_map.items()},
            "stocks_init": {"rice": 35 * QTY_SCALE, "silk": 2 * QTY_SCALE},
            "expected": intel_to_json(live_snap),
        },
    }


def _build_section3_waterfill_252bit() -> dict[str, Any]:
    specs: list[tuple[str, int, Fraction, Fraction, Fraction, Fraction]] = [
        ("tea", 40, Fraction(101, 137), Fraction(11, 17), Fraction(13, 37), Fraction(31, 103)),
        ("porcelain", 40, Fraction(103, 139), Fraction(13, 19), Fraction(19, 41), Fraction(47, 107)),
        ("spice", 40, Fraction(107, 149), Fraction(17, 23), Fraction(23, 43), Fraction(53, 109)),
        ("timber", 40, Fraction(109, 151), Fraction(19, 29), Fraction(17, 29), Fraction(37, 113)),
        ("rice", 40, Fraction(113, 157), Fraction(23, 31), Fraction(29, 53), Fraction(41, 127)),
        ("salt", 40, Fraction(127, 163), Fraction(29, 37), Fraction(31, 59), Fraction(43, 131)),
        ("iron", 40, Fraction(131, 167), Fraction(31, 41), Fraction(37, 61), Fraction(59, 137)),
        ("cloth", 40, Fraction(137, 173), Fraction(37, 43), Fraction(41, 67), Fraction(61, 139)),
        ("lacquer", 40, Fraction(139, 179), Fraction(41, 47), Fraction(43, 71), Fraction(67, 149)),
        ("sugar", 40, Fraction(149, 181), Fraction(43, 53), Fraction(47, 73), Fraction(71, 151)),
        ("hemp", 40, Fraction(151, 191), Fraction(47, 59), Fraction(53, 79), Fraction(73, 157)),
        ("paper", 40, Fraction(157, 193), Fraction(53, 61), Fraction(59, 83), Fraction(79, 163)),
        ("tung_oil", 40, Fraction(163, 197), Fraction(59, 67), Fraction(61, 89), Fraction(83, 167)),
    ]
    profiles = {gid: _good_profile(base, el) for gid, base, el, _, _, _ in specs}
    pm = FiveBandPriceModel(profiles)
    unit_spaces = {gid: usp for gid, _, _, usp, _, _ in specs}
    cons_a = DailyConsumptionSnapshot.from_mapping({gid: da for gid, _, _, _, da, _ in specs})
    cons_b = DailyConsumptionSnapshot.from_mapping({gid: db for gid, _, _, _, _, db in specs})
    stocks_a = {gid: Quantity(raw=80 * QTY_SCALE, scale=QTY_SCALE) for gid, *_ in specs}
    stocks_b = {gid: Quantity(raw=2 * QTY_SCALE, scale=QTY_SCALE) for gid, *_ in specs}
    intel_a = CityMarketIntel(
        city_id="fuzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=Fraction(1, 25),
        price_model=pm,
        daily_consumption=cons_a,
        specialty_goods=frozenset({"tea", "porcelain"}),
        stocks_by_good=stocks_a,
        observed_tick=12,
    )
    intel_b = CityMarketIntel(
        city_id="nagasaki",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=Fraction(3, 100),
        price_model=pm,
        daily_consumption=cons_b,
        specialty_goods=frozenset(),
        stocks_by_good=stocks_b,
        observed_tick=12,
        buy_orders_by_good={
            "tea": (
                BuyOrderIntelEntry(Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE), Fraction(63, 1)),
            ),
            "porcelain": (
                BuyOrderIntelEntry(Quantity(raw=4 * QTY_SCALE, scale=QTY_SCALE), Fraction(109, 1)),
            ),
        },
    )

    rem_space = Fraction(50, 3)
    segs_by_good: dict[str, tuple[Any, ...]] = {}
    segs_json: dict[str, list[list[Any]]] = {}
    rejected_flags: dict[str, bool] = {}
    max_bits = 0

    for gid, *_ in specs:
        usp = unit_spaces[gid]
        segs, rej = build_good_marginal_segments(
            origin_intel=intel_a,
            dest_intel=intel_b,
            good_id=gid,
            dest_stock_offset=None,
            max_space_qty=rem_space / usp,
            unit_space=usp,
        )
        rejected_flags[gid] = rej
        if segs:
            segs_by_good[gid] = segs
            segs_json[gid] = [
                [s.good_id, bf_pair(s.x0), bf_pair(s.x1), bf_pair(s.y0), bf_pair(s.y1)]
                for s in segs
            ]
            for s in segs:
                for val in (s.x0, s.x1, s.y0, s.y1):
                    max_bits = max(max_bits, abs(val.numerator).bit_length(), val.denominator.bit_length())

    active_goods = tuple(sorted(segs_by_good.keys()))
    alloc, snaps = _waterfill_space_trajectory(
        good_ids=active_goods,
        segments_by_good=segs_by_good,
        remaining_cargo_space=rem_space,
    )
    for val in alloc.values():
        max_bits = max(max_bits, abs(val.numerator).bit_length(), val.denominator.bit_length())
    for sn in snaps:
        for val in sn.values():
            max_bits = max(max_bits, abs(val.numerator).bit_length(), val.denominator.bit_length())
    assert max_bits >= 250, f"Expected >= 250-bit fraction in waterfill stress test, got {max_bits}"

    max_sell_tests = {
        "tea_min50": max_sell_qty_for_intel(
            intel=intel_b, good_id="tea", min_marginal_price=Fraction(50, 1), max_qty=Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE)
        ).raw,
        "tea_min200": max_sell_qty_for_intel(
            intel=intel_b, good_id="tea", min_marginal_price=Fraction(200, 1), max_qty=Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE)
        ).raw,
        "spice_floor": max_sell_qty_for_intel(
            intel=intel_b, good_id="spice", min_marginal_price=Fraction(1, 1), max_qty=Quantity(raw=25 * QTY_SCALE, scale=QTY_SCALE)
        ).raw,
    }
    max_buy_tests = {
        "tea_budget_1500": max_affordable_buy_qty_for_intel(
            intel=intel_a, good_id="tea", max_qty=Quantity(raw=40 * QTY_SCALE, scale=QTY_SCALE), available_balance=Money(raw=1500 * MONEY_SCALE, scale=MONEY_SCALE)
        ).raw,
        "porcelain_budget_2000": max_affordable_buy_qty_for_intel(
            intel=intel_a, good_id="porcelain", max_qty=Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE), available_balance=Money(raw=2000 * MONEY_SCALE, scale=MONEY_SCALE)
        ).raw,
    }

    return {
        "profiles": {g: profile_to_json(p) for g, p in sorted(profiles.items())},
        "origin": intel_to_json(intel_a),
        "dest": intel_to_json(intel_b),
        "unit_spaces": {g: bf_pair(u) for g, u in sorted(unit_spaces.items())},
        "remaining_space": bf_pair(rem_space),
        "max_observed_bits": max_bits,
        "rejected_flags": rejected_flags,
        "segments_by_good": segs_json,
        "waterfill_alloc": {g: bf_pair(alloc[g]) for g in active_goods},
        "waterfill_snapshots": [{g: bf_pair(sn[g]) for g in active_goods} for sn in snaps],
        "max_sell_tests": max_sell_tests,
        "max_buy_tests": max_buy_tests,
    }


def _build_section4_plan_trade_route_matrix() -> dict[str, Any]:
    profiles = {
        "rice": _good_profile(10, Fraction(1, 2)),
        "silk": _good_profile(80, Fraction(7, 10)),
        "iron": _good_profile(24, Fraction(3, 5)),
        "tea": _good_profile(42, Fraction(7, 10)),
    }
    pm = FiveBandPriceModel(profiles)
    unit_spaces = {
        "rice": Fraction(1, 1),
        "silk": Fraction(1, 2),
        "iron": Fraction(3, 2),
        "tea": Fraction(3, 4),
    }
    origin = CityMarketIntel(
        city_id="quanzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=Fraction(1, 20),
        price_model=pm,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(
            {"rice": Fraction(12, 1), "silk": Fraction(4, 1), "iron": Fraction(8, 1), "tea": Fraction(6, 1)}
        ),
        specialty_goods=frozenset({"tea", "silk"}),
        stocks_by_good={
            "rice": Quantity(raw=200 * QTY_SCALE, scale=QTY_SCALE),
            "silk": Quantity(raw=80 * QTY_SCALE, scale=QTY_SCALE),
            "iron": Quantity(raw=120 * QTY_SCALE, scale=QTY_SCALE),
            "tea": Quantity(raw=90 * QTY_SCALE, scale=QTY_SCALE),
        },
        observed_tick=100,
    )
    dest = CityMarketIntel(
        city_id="naha",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=Fraction(1, 20),
        price_model=pm,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(
            {"rice": Fraction(18, 1), "silk": Fraction(5, 1), "iron": Fraction(10, 1), "tea": Fraction(8, 1)}
        ),
        specialty_goods=frozenset(),
        stocks_by_good={
            "rice": Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE),
            "silk": Quantity(raw=3 * QTY_SCALE, scale=QTY_SCALE),
            "iron": Quantity(raw=8 * QTY_SCALE, scale=QTY_SCALE),
            "tea": Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE),
        },
        observed_tick=100,
        buy_orders_by_good={
            "rice": (BuyOrderIntelEntry(Quantity(raw=15 * QTY_SCALE, scale=QTY_SCALE), Fraction(28, 1)),),
            "tea": (BuyOrderIntelEntry(Quantity(raw=8 * QTY_SCALE, scale=QTY_SCALE), Fraction(92, 1)),),
        },
        true_daily_consumption=DailyConsumptionSnapshot.from_mapping(
            {"rice": Fraction(22, 1), "silk": Fraction(5, 1), "iron": Fraction(12, 1), "tea": Fraction(9, 1)}
        ),
        local_daily_production={"rice": Fraction(2, 1)},
    )

    cfg_base = TraderAIConfig(
        min_dispatch_profit=Fraction(50, 1),
        min_dispatch_roi=Fraction(1, 20),
        idle_recheck_ticks=6,
        hop_discount_step=Fraction(1, 10),
        min_discount_floor_ratio=Fraction(6, 10),
        max_cargo_hops=3,
        max_cargo_hold_ticks=96,
        include_port_stay_in_score=True,
        voyage_consumption_projection_ratio=Fraction(1, 2),
    )

    scenarios_meta: list[dict[str, Any]] = [
        {
            "name": "unlimited_with_projection",
            "travel_ticks": 36,
            "remaining_cargo_space": Fraction(80, 1),
            "available_cash_raw": 0,
            "unlimited_cash": True,
            "leftovers": None,
            "port_min_stay_ticks": 6,
            "lt_extra": 0,
            "lt_fee_raw": 0,
            "min_profit": Fraction(50, 1),
            "min_roi": Fraction(1, 20),
        },
        {
            "name": "cash_capped_step_d_topup",
            "travel_ticks": 36,
            "remaining_cargo_space": Fraction(80, 1),
            "available_cash_raw": 1850 * MONEY_SCALE,
            "unlimited_cash": False,
            "leftovers": None,
            "port_min_stay_ticks": 6,
            "lt_extra": 0,
            "lt_fee_raw": 0,
            "min_profit": Fraction(50, 1),
            "min_roi": Fraction(1, 20),
        },
        {
            "name": "leftover_hop_discount_self_sale",
            "travel_ticks": 28,
            "remaining_cargo_space": Fraction(35, 1),
            "available_cash_raw": 2200 * MONEY_SCALE,
            "unlimited_cash": False,
            "leftovers": {
                "rice": (Quantity(raw=14 * QTY_SCALE, scale=QTY_SCALE), Fraction(24, 1), CargoLotAge(hops_held=1, first_loaded_tick=10)),
                "tea": (Quantity(raw=6 * QTY_SCALE, scale=QTY_SCALE), Fraction(85, 1), CargoLotAge(hops_held=2, first_loaded_tick=5)),
            },
            "port_min_stay_ticks": 6,
            "lt_extra": 0,
            "lt_fee_raw": 0,
            "min_profit": Fraction(50, 1),
            "min_roi": Fraction(1, 20),
        },
        {
            "name": "lighterage_passing",
            "travel_ticks": 24,
            "remaining_cargo_space": Fraction(50, 1),
            "available_cash_raw": 3000 * MONEY_SCALE,
            "unlimited_cash": False,
            "leftovers": None,
            "port_min_stay_ticks": 4,
            "lt_extra": 12,
            "lt_fee_raw": 120 * MONEY_SCALE,
            "min_profit": Fraction(50, 1),
            "min_roi": Fraction(1, 20),
        },
        {
            "name": "lighterage_rejected_fee",
            "travel_ticks": 24,
            "remaining_cargo_space": Fraction(20, 1),
            "available_cash_raw": 900 * MONEY_SCALE,
            "unlimited_cash": False,
            "leftovers": None,
            "port_min_stay_ticks": 4,
            "lt_extra": 12,
            "lt_fee_raw": 5000 * MONEY_SCALE,
            "min_profit": Fraction(50, 1),
            "min_roi": Fraction(1, 20),
        },
        {
            "name": "rejected_high_roi",
            "travel_ticks": 24,
            "remaining_cargo_space": Fraction(40, 1),
            "available_cash_raw": 2500 * MONEY_SCALE,
            "unlimited_cash": False,
            "leftovers": None,
            "port_min_stay_ticks": 4,
            "lt_extra": 0,
            "lt_fee_raw": 0,
            "min_profit": Fraction(50, 1),
            "min_roi": Fraction(10, 1),
        },
    ]

    cases_out: list[dict[str, Any]] = []
    for sc in scenarios_meta:
        cfg_sc = replace(
            cfg_base,
            min_dispatch_profit=sc["min_profit"],
            min_dispatch_roi=sc["min_roi"],
        )
        plan = plan_trade_route(
            origin_intel=origin,
            dest_intel=dest,
            travel_ticks=sc["travel_ticks"],
            remaining_cargo_space=sc["remaining_cargo_space"],
            available_cash=Money(raw=sc["available_cash_raw"], scale=MONEY_SCALE),
            unlimited_cash=sc["unlimited_cash"],
            per_good_spaces=unit_spaces,
            default_good_cargo_space=Fraction(1, 1),
            leftover_goods=sc["leftovers"],
            config=cfg_sc,
            port_min_stay_ticks=sc["port_min_stay_ticks"],
            ticks_per_day=24,
            dest_lighterage_extra_ticks=sc["lt_extra"],
            dest_lighterage_fee_raw=sc["lt_fee_raw"],
        )
        lo_json: dict[str, Any] = {}
        if sc["leftovers"]:
            for lgid, (lq, lac, lage) in sorted(sc["leftovers"].items()):
                lo_json[lgid] = {
                    "qty_raw": lq.raw,
                    "avg_cost": bf_pair(lac),
                    "hops_held": lage.hops_held,
                }
        cases_out.append(
            {
                "name": sc["name"],
                "travel_ticks": sc["travel_ticks"],
                "remaining_cargo_space": bf_pair(sc["remaining_cargo_space"]),
                "available_cash_raw": sc["available_cash_raw"],
                "unlimited_cash": sc["unlimited_cash"],
                "leftover_goods": lo_json,
                "port_min_stay_ticks": sc["port_min_stay_ticks"],
                "dest_lighterage_extra_ticks": sc["lt_extra"],
                "dest_lighterage_fee_raw": sc["lt_fee_raw"],
                "min_dispatch_profit": bf_pair(sc["min_profit"]),
                "min_dispatch_roi": bf_pair(sc["min_roi"]),
                "expected": plan_to_json(plan),
            }
        )

    return {
        "profiles": {g: profile_to_json(p) for g, p in sorted(profiles.items())},
        "unit_spaces": {g: bf_pair(u) for g, u in sorted(unit_spaces.items())},
        "origin": intel_to_json(origin),
        "dest": intel_to_json(dest),
        "cases": cases_out,
    }


def _build_section5_projected_maps_and_urgent() -> dict[str, Any]:
    profiles = {
        "rice": _good_profile(10, Fraction(1, 2)),
        "silk": _good_profile(80, Fraction(7, 10)),
    }
    pm = FiveBandPriceModel(profiles)
    tax = Fraction(1, 20)
    intel_a = CityMarketIntel(
        city_id="quanzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=tax,
        price_model=pm,
        daily_consumption=DailyConsumptionSnapshot.from_mapping({"rice": Fraction(10, 1), "silk": Fraction(4, 1)}),
        specialty_goods=frozenset(),
        stocks_by_good={
            "rice": Quantity(raw=45 * QTY_SCALE, scale=QTY_SCALE),
            "silk": Quantity(raw=25 * QTY_SCALE, scale=QTY_SCALE),
        },
        observed_tick=50,
        true_daily_consumption=DailyConsumptionSnapshot.from_mapping({"rice": Fraction(12, 1), "silk": Fraction(4, 1)}),
        local_daily_production={"rice": Fraction(2, 1)},
    )
    intel_b = CityMarketIntel(
        city_id="naha",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=tax,
        price_model=pm,
        daily_consumption=DailyConsumptionSnapshot.from_mapping({"rice": Fraction(20, 1), "silk": Fraction(5, 1)}),
        specialty_goods=frozenset(),
        stocks_by_good={
            "rice": Quantity(raw=60 * QTY_SCALE, scale=QTY_SCALE),
            "silk": Quantity(raw=4 * QTY_SCALE, scale=QTY_SCALE),
        },
        observed_tick=50,
        true_daily_consumption=DailyConsumptionSnapshot.from_mapping({"rice": Fraction(25, 1), "silk": Fraction(5, 1)}),
        local_daily_production={"rice": Fraction(5, 1)},
    )
    intel_c = CityMarketIntel(
        city_id="anping",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=tax,
        price_model=pm,
        daily_consumption=DailyConsumptionSnapshot.from_mapping({"rice": Fraction(15, 1), "silk": Fraction(3, 1)}),
        specialty_goods=frozenset(),
        stocks_by_good={
            "rice": Quantity(raw=80 * QTY_SCALE, scale=QTY_SCALE),
            "silk": Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE),
        },
        observed_tick=50,
    )

    chart = SeaChart(
        nodes=(
            SeaNode("quanzhou", SeaNodeType.PORT),
            SeaNode("naha", SeaNodeType.PORT),
            SeaNode("anping", SeaNodeType.PORT),
        ),
        lanes=(
            SeaLane("quanzhou", "naha", Fraction(12, 1)),
            SeaLane("naha", "anping", Fraction(12, 1)),
            SeaLane("quanzhou", "anping", Fraction(10, 1)),
        ),
    )
    st = ShipTypeSpec(
        ship_type_id="niaochuan",
        cargo_capacity=Fraction(80, 1),
        speed_cells_per_tick=Fraction(1, 2),
        min_crew=10,
        standard_crew=10,
        crew_wage_per_day=Fraction(2, 1),
        draft_class=DraftClass.SHALLOW,
    )
    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    fl_self = reg.create_fleet(
        fleet_id="fl_self",
        owner_account=aid("trader", "t1"),
        port_id="quanzhou",
        ships=(Ship("sh_self", st),),
        sea_chart=chart,
    )
    fl_other_transit = reg.create_fleet(
        fleet_id="fl_transit",
        owner_account=aid("trader", "t2"),
        port_id="quanzhou",
        ships=(Ship("sh_tr", st),),
        sea_chart=chart,
    )
    fl_other_transit.cargo_hold.deposit_with_total_cost(
        "rice", Quantity(raw=20 * QTY_SCALE, scale=QTY_SCALE), Money(raw=200 * MONEY_SCALE, scale=MONEY_SCALE), loaded_tick=50
    )
    r_qn = chart.shortest_route("quanzhou", "naha")
    fl_other_transit.start_voyage(
        VoyageState.start(r_qn, departed_tick=50, speed_cells_per_tick=Fraction(1, 2), min_voyage_ticks=1)
    )

    fl_ret = reg.create_fleet(
        fleet_id="fl_ret",
        owner_account=aid("trader", "t1"),
        port_id="naha",
        ships=(Ship("sh_ret", st),),
        sea_chart=chart,
    )
    fl_repo = reg.create_fleet(
        fleet_id="fl_repo",
        owner_account=aid("trader", "t2"),
        port_id="anping",
        ships=(Ship("sh_repo", st),),
        sea_chart=chart,
    )
    fl_player = reg.create_fleet(
        fleet_id="fl_player",
        owner_account=aid("player", "p1"),
        port_id="quanzhou",
        ships=(Ship("sh_pl", st),),
        sea_chart=chart,
    )
    fl_player.cargo_hold.deposit_with_total_cost(
        "rice", Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE), Money(raw=300 * MONEY_SCALE, scale=MONEY_SCALE), loaded_tick=50
    )
    fl_player.start_voyage(
        VoyageState.start(r_qn, departed_tick=50, speed_cells_per_tick=Fraction(1, 2), min_voyage_ticks=1)
    )

    planned_returns = {
        "fl_ret": ("quanzhou", "naha", {"silk": Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE)}),
    }
    planned_repos = {
        "fl_repo": ("naha", "anping", {"rice": Quantity(raw=25 * QTY_SCALE, scale=QTY_SCALE)}),
    }
    raw_map = {"quanzhou": intel_a, "naha": intel_b, "anping": intel_c}

    def _run_proj(same_owner: bool) -> dict[str, Any]:
        cfg = TraderAIConfig(
            min_dispatch_profit=Fraction(50, 1),
            min_dispatch_roi=Fraction(1, 20),
            idle_recheck_ticks=6,
            hop_discount_step=Fraction(1, 10),
            min_discount_floor_ratio=Fraction(6, 10),
            max_cargo_hops=3,
            max_cargo_hold_ticks=96,
            in_transit_cargo_discount_ratio=Fraction(1, 2),
            planned_return_reservation_ratio=Fraction(2, 5),
            reposition_origin_reservation_ratio=Fraction(3, 5),
            same_owner_reservation_only=same_owner,
        )
        sm, fbm = _build_projected_intel_maps(
            world=cast(Any, type("_W", (), {"fleet_registry": reg})()),
            raw_intel=raw_map,
            exclude_fleet_id="fl_self",
            config=cfg,
            planned_returns=planned_returns,
            planned_reposition_buys=planned_repos,
            owner_account=aid("trader", "t1"),
        )
        return {
            "sell_stocks": {cid: {g: sm[cid].stock_of(g).raw for g in ("rice", "silk")} for cid in sorted(sm)},
            "future_buy_stocks": {cid: {g: fbm[cid].stock_of(g).raw for g in ("rice", "silk")} for cid in sorted(fbm)},
        }

    cloned = _clone_intel_with_stock_deltas(intel_b, {"rice": -70 * QTY_SCALE, "silk": 5 * QTY_SCALE})
    proj_v = _project_dest_intel_for_voyage(intel_b, voyage_ticks=48, ticks_per_day=24, projection_ratio=Fraction(3, 4))

    return {
        "profiles": {g: profile_to_json(p) for g, p in sorted(profiles.items())},
        "raw_intels": {cid: intel_to_json(it) for cid, it in sorted(raw_map.items())},
        "cloned_rice_silk": [cloned.stock_of("rice").raw, cloned.stock_of("silk").raw],
        "proj_voyage_rice_silk": [proj_v.stock_of("rice").raw, proj_v.stock_of("silk").raw],
        "urgent_b_rice_d0": _has_urgent_band_at_dest(intel_b, ("rice",), voyage_days=Fraction(0)),
        "urgent_b_rice_d2": _has_urgent_band_at_dest(intel_b, ("rice",), voyage_days=Fraction(2, 1)),
        "urgent_b_silk_d0": _has_urgent_band_at_dest(intel_b, ("silk",), voyage_days=Fraction(0)),
        "proj_all_owners": _run_proj(False),
        "proj_same_owner": _run_proj(True),
    }


def _build_section6_real_world_16city(cross_check: bool = False) -> tuple[dict[str, Any], dict[str, Any]]:
    bundle = load_world_data(REPO_ROOT / "data")
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    for _ in range(3):
        world.advance_day()

    cfg = built.trader_ai_config
    wcfg = world.config
    chart = world.sea_chart
    city_ids = sorted(world.list_city_ids())
    tick_now = world.current_tick

    intels: dict[str, CityMarketIntel] = {
        cid: capture_live_city_intel(world, cid, current_tick=tick_now, include_buy_orders=True)
        for cid in city_ids
    }
    lt_mgr = world.harbor_lighterage_manager
    lt_enabled = lt_mgr is not None and lt_mgr.enabled
    shallow_ports = sorted(lt_mgr.shallow_port_ids) if (lt_mgr is not None and lt_enabled) else []
    lt_extra = lt_mgr.config.extra_stay_ticks if (lt_mgr is not None and lt_enabled) else 0
    lt_fee_per_cap = (
        lt_mgr.config.fee_per_deep_cargo_capacity if (lt_mgr is not None and lt_enabled) else Fraction(0, 1)
    )

    rules_pricing, goods_list = load_pricing_inputs()
    pm_world = cast(FiveBandPriceModel, intels[city_ids[0]].price_model)
    profiles_json: dict[str, Any] = {}
    for g in goods_list:
        gid_g = str(g["good_id"])
        try:
            prof_g = pm_world.profile_of(gid_g)
        except KeyError:
            prof_g = profile_for(g, rules_pricing)
        profiles_json[gid_g] = profile_to_json(prof_g)

    # 以鳥船（1/2 格每 tick）計算全部 240 組有向航程時間（min_voyage_ticks 保底）
    ship_speed = Fraction(1, 2)
    travel_ticks_map: dict[str, dict[str, int]] = {a: {} for a in city_ids}
    for a in city_ids:
        for b in city_ids:
            if a == b:
                continue
            route = chart.shortest_route(a, b)
            t_ticks = compute_voyage_ticks(
                route.total_distance_cells,
                ship_speed,
                min_voyage_ticks=wcfg.min_voyage_ticks,
            )
            travel_ticks_map[a][b] = t_ticks

    # 挑選 32 組涵蓋全 16 港、緊資金／不限資金、淺港駁船與剩貨的精確比對樣本
    exact_cases: list[dict[str, Any]] = []
    cap_deep = Fraction(120, 1)
    shallow_set = set(shallow_ports)
    for idx, orig in enumerate(city_ids):
        for offset, cash_whole, unlim, has_deep in (
            (1 + (idx % 5), 0, True, False),
            (7 + (idx % 6), 4500, False, True),
        ):
            dest = city_ids[(idx + offset) % len(city_ids)]
            if dest == orig:
                dest = city_ids[(idx + offset + 1) % len(city_ids)]
            tt = travel_ticks_map[orig][dest]
            is_sh = dest in shallow_set
            lt_ext_case = lt_extra if (is_sh and has_deep) else 0
            lt_fee_raw_case = (
                int((cap_deep * lt_fee_per_cap) * wcfg.money_scale)
                if (is_sh and has_deep and lt_fee_per_cap > 0)
                else 0
            )
            leftovers_case: dict[str, tuple[Quantity, Fraction, CargoLotAge]] | None = None
            if idx % 4 == 0 and offset > 6:
                leftovers_case = {
                    "rice": (
                        Quantity(raw=10 * wcfg.qty_scale, scale=wcfg.qty_scale),
                        Fraction(12, 1),
                        CargoLotAge(hops_held=1, first_loaded_tick=0),
                    )
                }
            plan = plan_trade_route(
                origin_intel=intels[orig],
                dest_intel=intels[dest],
                travel_ticks=tt,
                remaining_cargo_space=cap_deep,
                available_cash=Money(raw=cash_whole * wcfg.money_scale, scale=wcfg.money_scale),
                unlimited_cash=unlim,
                per_good_spaces=wcfg.per_good_cargo_spaces,
                default_good_cargo_space=wcfg.default_good_cargo_space,
                leftover_goods=leftovers_case,
                config=cfg,
                port_min_stay_ticks=wcfg.port_min_stay_ticks,
                ticks_per_day=wcfg.ticks_per_day,
                dest_lighterage_extra_ticks=lt_ext_case,
                dest_lighterage_fee_raw=lt_fee_raw_case,
            )
            lo_ser: dict[str, Any] = {}
            if leftovers_case:
                for lgid, (lq, lac, lage) in sorted(leftovers_case.items()):
                    lo_ser[lgid] = {
                        "qty_raw": lq.raw,
                        "avg_cost": bf_pair(lac),
                        "hops_held": lage.hops_held,
                    }
            exact_cases.append(
                {
                    "origin": orig,
                    "dest": dest,
                    "travel_ticks": tt,
                    "remaining_cargo_space": bf_pair(cap_deep),
                    "available_cash_raw": cash_whole * wcfg.money_scale,
                    "unlimited_cash": unlim,
                    "leftover_goods": lo_ser,
                    "dest_lighterage_extra_ticks": lt_ext_case,
                    "dest_lighterage_fee_raw": lt_fee_raw_case,
                    "expected": plan_to_json(plan),
                }
            )

    # 240 組有向配對純 int64 fast_screen_route_int 黃金基準（16 城 × 15 目標）
    int_caches = {cid: _IntIntelCache(intels[cid]) for cid in city_ids}

    def _round_space_micro(sp_f: Fraction) -> int:
        scaled_f = sp_f * SCREEN_SPACE_SCALE
        q_v, r_v = divmod(scaled_f.numerator, scaled_f.denominator)
        twice_r = r_v * 2
        if twice_r > scaled_f.denominator or (twice_r == scaled_f.denominator and q_v % 2 == 1):
            q_v += 1
        return max(1, q_v)

    per_good_micro = {
        gid: _round_space_micro(sp) for gid, sp in wcfg.per_good_cargo_spaces.items()
    }
    def_sp_micro = _round_space_micro(wcfg.default_good_cargo_space)

    screen_space_micro = (cap_deep.numerator * SCREEN_SPACE_SCALE) // cap_deep.denominator
    screen_cash_raw = 5000 * wcfg.money_scale
    proj_ratio = cfg.voyage_consumption_projection_ratio
    tpd = wcfg.ticks_per_day

    int_screen_top3_by_origin: dict[str, list[list[Any]]] = {}
    int_screen_all_rows: dict[str, dict[str, list[int]]] = {a: {} for a in city_ids}
    for orig in city_ids:
        ranked: list[tuple[int, str, int, int]] = []
        for dest in city_ids:
            if dest == orig:
                continue
            tt = travel_ticks_map[orig][dest]
            v_days_s = (
                (tt * SCREEN_DAYS_SCALE * proj_ratio.numerator) // (tpd * proj_ratio.denominator)
                if proj_ratio > 0
                else 0
            )
            net_r, qr_r, _, _ = fast_screen_route_int(
                origin_cache=int_caches[orig],
                dest_cache=int_caches[dest],
                remaining_space_micro=screen_space_micro,
                available_cash_raw=screen_cash_raw,
                unlimited_cash=False,
                per_good_spaces_micro=per_good_micro,
                default_space_micro=def_sp_micro,
                leftover_goods=None,
                config=cfg,
                voyage_days_scaled=v_days_s,
            )
            int_screen_all_rows[orig][dest] = [net_r, qr_r]
            if net_r > 0:
                score_num = net_r
                denom = (
                    tt + wcfg.port_min_stay_ticks
                    if cfg.include_port_stay_in_score
                    else tt
                )
                ranked.append(((score_num * 1000) // denom, dest, net_r, qr_r))
        ranked.sort(key=lambda x: (-x[0], -x[2], x[1]))
        int_screen_top3_by_origin[orig] = [[d, nr, qr] for _, d, nr, qr in ranked[:3]]

    cross_stats: dict[str, Any] = {}
    if cross_check:
        per_good_f = {g: float(sp) for g, sp in wcfg.per_good_cargo_spaces.items()}
        def_sp_f_val = float(wcfg.default_good_cargo_space)
        rem_f = float(cap_deep)
        cash_f = float(screen_cash_raw) / float(wcfg.money_scale)
        proj_ratio_f = float(proj_ratio)

        top1_matches = 0
        top3_overlap_sum = 0
        top3_total_slots = 0
        exact_240_matches = 0

        for orig in city_ids:
            f_ranked: list[tuple[float, str]] = []
            i_ranked: list[tuple[Fraction, str]] = []
            for dest in city_ids:
                if dest == orig:
                    continue
                tt = travel_ticks_map[orig][dest]
                denom = (
                    tt + wcfg.port_min_stay_ticks
                    if cfg.include_port_stay_in_score
                    else tt
                )
                v_days_f = (tt / float(tpd)) * proj_ratio_f if proj_ratio_f > 0.0 else 0.0
                est_f, _, _, _ = _fast_screen_route_float_detail(
                    origin_intel=intels[orig],
                    dest_intel=intels[dest],
                    remaining_cargo_space=rem_f,
                    available_cash_float=cash_f,
                    unlimited_cash=False,
                    per_good_spaces_float=per_good_f,
                    default_space_float=def_sp_f_val,
                    leftover_goods=None,
                    config=cfg,
                    voyage_days_float=v_days_f,
                )
                if est_f > 0.0:
                    f_ranked.append((est_f / denom, dest))

                net_i = int_screen_all_rows[orig][dest][0]
                if net_i > 0:
                    i_ranked.append((Fraction(net_i, denom), dest))

                # 同時對全部 240 組呼叫 plan_trade_route 驗證不發生例外與完全一致契約
                p_all = plan_trade_route(
                    origin_intel=intels[orig],
                    dest_intel=intels[dest],
                    travel_ticks=tt,
                    remaining_cargo_space=cap_deep,
                    available_cash=Money(raw=screen_cash_raw, scale=wcfg.money_scale),
                    unlimited_cash=False,
                    per_good_spaces=wcfg.per_good_cargo_spaces,
                    default_good_cargo_space=wcfg.default_good_cargo_space,
                    leftover_goods=None,
                    config=cfg,
                    port_min_stay_ticks=wcfg.port_min_stay_ticks,
                    ticks_per_day=tpd,
                )
                if p_all.origin_port_id == orig and p_all.destination_port_id == dest:
                    exact_240_matches += 1

            f_ranked.sort(key=lambda x: (-x[0], x[1]))
            i_ranked.sort(key=lambda x: (-x[0], x[1]))
            f_top3 = [d for _, d in f_ranked[:3]]
            i_top3 = [d for _, d in i_ranked[:3]]
            if f_top3 and i_top3 and f_top3[0] == i_top3[0]:
                top1_matches += 1
            elif not f_top3 and not i_top3:
                top1_matches += 1
            top3_overlap_sum += len(set(f_top3) & set(i_top3))
            top3_total_slots += max(len(f_top3), len(i_top3))

        cross_stats = {
            "exact_plan_240_ok": exact_240_matches,
            "origins": len(city_ids),
            "directed_pairs": len(city_ids) * (len(city_ids) - 1),
            "top1_matches": top1_matches,
            "top3_overlap_hits": top3_overlap_sum,
            "top3_total_slots": top3_total_slots,
        }

    cfg_ser = {
        "min_dispatch_profit": bf_pair(cfg.min_dispatch_profit),
        "min_dispatch_roi": bf_pair(cfg.min_dispatch_roi),
        "idle_recheck_ticks": cfg.idle_recheck_ticks,
        "hop_discount_step": bf_pair(cfg.hop_discount_step),
        "min_discount_floor_ratio": bf_pair(cfg.min_discount_floor_ratio),
        "max_cargo_hops": cfg.max_cargo_hops,
        "max_cargo_hold_ticks": cfg.max_cargo_hold_ticks,
        "initial_stagger_max_ticks": cfg.initial_stagger_max_ticks,
        "initial_stagger_seed": cfg.initial_stagger_seed,
        "include_port_stay_in_score": cfg.include_port_stay_in_score,
        "compare_empty_reposition_against_local": cfg.compare_empty_reposition_against_local,
        "in_transit_cargo_discount_ratio": bf_pair(cfg.in_transit_cargo_discount_ratio),
        "planned_return_reservation_ratio": bf_pair(cfg.planned_return_reservation_ratio),
        "home_port_return_priority_multiplier": bf_pair(cfg.home_port_return_priority_multiplier),
        "home_port_max_away_hops": cfg.home_port_max_away_hops,
        "allow_reposition_piggyback_cargo": cfg.allow_reposition_piggyback_cargo,
        "empty_reposition_vs_local_min_ratio": bf_pair(cfg.empty_reposition_vs_local_min_ratio),
        "reposition_origin_reservation_ratio": bf_pair(cfg.reposition_origin_reservation_ratio),
        "voyage_consumption_projection_ratio": bf_pair(cfg.voyage_consumption_projection_ratio),
        "same_owner_reservation_only": cfg.same_owner_reservation_only,
        "enable_freshness_risk_discount": cfg.enable_freshness_risk_discount,
        "freshness_discount_horizon_days": cfg.freshness_discount_horizon_days,
        "freshness_min_confidence_ratio": bf_pair(cfg.freshness_min_confidence_ratio),
        "enable_top_k_route_dispersion": cfg.enable_top_k_route_dispersion,
        "dispersion_top_k": cfg.dispersion_top_k,
        "dispersion_score_min_ratio": bf_pair(cfg.dispersion_score_min_ratio),
        "enable_home_port_preventive_restock": cfg.enable_home_port_preventive_restock,
        "preventive_restock_low_stock_days": bf_pair(cfg.preventive_restock_low_stock_days),
        "preventive_restock_priority_multiplier": bf_pair(cfg.preventive_restock_priority_multiplier),
        "preventive_restock_good_ids": sorted(cfg.preventive_restock_good_ids),
        "perf_enabled": bool(cfg.perf_enabled),
        "perf_idle_replan_cooldown_hours": int(cfg.perf_idle_replan_cooldown_hours),
        "perf_advisor_replan_interval_days": int(cfg.perf_advisor_replan_interval_days),
        "perf_max_fleet_evals_per_tick": int(cfg.perf_max_fleet_evals_per_tick),
        "perf_enable_tick_intel_cache": bool(cfg.perf_enable_tick_intel_cache),
        "perf_enable_fast_candidate_pruning": bool(cfg.perf_enable_fast_candidate_pruning),
        "shipbuilding_ordnance_urgent_priority_mult": bf_pair(cfg.shipbuilding_ordnance_urgent_priority_mult),
        "band4_glut_export_priority_mult": bf_pair(cfg.band4_glut_export_priority_mult),
    }

    return (
        {
            "qty_scale": wcfg.qty_scale,
            "money_scale": wcfg.money_scale,
            "ticks_per_day": tpd,
            "port_min_stay_ticks": wcfg.port_min_stay_ticks,
            "city_ids": city_ids,
            "profiles": profiles_json,
            "default_good_cargo_space": bf_pair(wcfg.default_good_cargo_space),
            "per_good_cargo_spaces": {
                g: bf_pair(sp) for g, sp in sorted(wcfg.per_good_cargo_spaces.items())
            },
            "config": cfg_ser,
            "intels": {cid: intel_to_json(intels[cid]) for cid in city_ids},
            "travel_ticks_by_pair": travel_ticks_map,
            "exact_cases": exact_cases,
            "fast_screen_space": bf_pair(cap_deep),
            "fast_screen_cash_raw": screen_cash_raw,
            "fast_screen_top3_by_origin": int_screen_top3_by_origin,
            "fast_screen_240": int_screen_all_rows,
        },
        cross_stats,
    )


def build(cross_check: bool = False) -> dict[str, Any]:
    s6, cross = _build_section6_real_world_16city(cross_check=cross_check)
    if cross_check:
        pct = (100.0 * cross["top3_overlap_hits"] / cross["top3_total_slots"]) if cross["top3_total_slots"] > 0 else 100.0
        print(
            "[CROSS-CHECK M4B Planner] "
            f"exact_plan_240={cross['exact_plan_240_ok']}/{cross['directed_pairs']}, "
            f"fast_screen Top-1={cross['top1_matches']}/{cross['origins']}, "
            f"Top-3 overlap={cross['top3_overlap_hits']}/{cross['top3_total_slots']} ({pct:.1f}%)"
        )
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "qty_scale": QTY_SCALE,
        "money_scale": MONEY_SCALE,
        "config_validation_and_prng": _build_section1_config_and_prng(),
        "city_intel_and_advisor_bridge": _build_section2_city_intel_and_advisor_bridge(),
        "waterfill_252bit_and_segments": _build_section3_waterfill_252bit(),
        "plan_trade_route_matrix": _build_section4_plan_trade_route_matrix(),
        "projected_intel_maps_and_urgent_band": _build_section5_projected_maps_and_urgent(),
        "real_world_16city_exact_and_fast_screen": s6,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross-check", action="store_true", help="執行第二層實盤 240 組交叉檢核")
    args = parser.parse_args()
    data = build(cross_check=args.cross_check)
    text = json.dumps(data, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
    OUTPUT_PATH.write_bytes(text.encode("utf-8"))
    print(f"已寫出 {OUTPUT_PATH}（{len(text)} 位元組）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
