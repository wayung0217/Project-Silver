"""《大航海家》式玩家自動循環貿易航線與價格曲線限價可買賣量求解。

規格依據：
- docs/design/economy_v8.md §5.5, §5.6（五段式折線曲線積分與邊際單價查詢）
- docs/design/economy_v8.md §7.4（玩家自動循環航線：停靠站清單、買入最高限價、賣出最低限價、
  自家邏輯倉庫免稅裝卸、可隨時暫停切回手動、同 tick 依進港順序排隊）
"""

from __future__ import annotations

import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from enum import Enum
from fractions import Fraction

from silver_sim.construction import ConstructionStatus
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetOwnershipError,
    FleetStatus,
    fleet_buy_from_market,
    fleet_sell_to_market,
    resolve_good_cargo_space,
    transfer_fleet_to_warehouse,
    transfer_warehouse_to_fleet,
)
from silver_sim.hull_repair import HullRepairManager
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import FiveBandPriceModel
from silver_sim.sea_chart import SeaChart, compute_voyage_ticks
from silver_sim.shipbuilding import ShipbuildingStatus
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType


def _ceil_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return (val.numerator + val.denominator - 1) // val.denominator


def _floor_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return val.numerator // val.denominator


def max_buy_qty_within_price_limit(
    *,
    market: CityMarket,
    good_id: str,
    max_marginal_price: Fraction,
    max_qty: Quantity,
) -> Quantity:
    """精確計算在買後市場邊際單價不超過上限的前提下，最多可買入之數量。"""
    if max_marginal_price < 0:
        raise ValueError(
            f"max_marginal_price must be >= 0, got {max_marginal_price}"
        )
    qty_scale = market.max_buyable_quantity(good_id).scale
    if max_qty.scale != qty_scale:
        raise ValueError(
            f"max_qty scale {max_qty.scale} != market qty_scale {qty_scale}"
        )
    if max_qty.raw <= 0:
        return Quantity.zero(qty_scale)

    stock_before = market.max_buyable_quantity(good_id)
    cap_raw = min(max_qty.raw, stock_before.raw)
    if cap_raw <= 0:
        return Quantity.zero(qty_scale)

    daily = market.pricing_reference_rate.consumption_of(good_id)
    is_spec = market.is_specialty(good_id)
    price_model = market._price_model  # noqa: SLF001

    if daily == 0:
        floor_price = price_model.price_at(
            good_id, stock_before, daily, is_specialty=is_spec
        )
        return (
            Quantity(raw=cap_raw, scale=qty_scale)
            if floor_price <= max_marginal_price
            else Quantity.zero(qty_scale)
        )

    if isinstance(price_model, FiveBandPriceModel):
        knots = price_model.clamped_days_knots(good_id, is_specialty=is_spec)
        y_ceiling = knots[0][1]
        y_floor = knots[-1][1]
        if max_marginal_price < y_floor:
            return Quantity.zero(qty_scale)
        if max_marginal_price >= y_ceiling:
            return Quantity(raw=cap_raw, scale=qty_scale)

        d_min = knots[-1][0]
        for idx in range(len(knots) - 1):
            xa, ya = knots[idx]
            xb, yb = knots[idx + 1]
            if ya <= max_marginal_price:
                d_min = xa
                break
            if yb <= max_marginal_price:
                d_min = xa + (xb - xa) * (ya - max_marginal_price) / (ya - yb)
                break

        min_num = d_min.numerator * daily.numerator * qty_scale
        if min_num <= 0:
            min_stock_raw = 0
        else:
            min_den = d_min.denominator * daily.denominator
            min_stock_raw = (min_num + min_den - 1) // min_den
        max_buy_raw = max(0, stock_before.raw - min_stock_raw)
        return Quantity._from_trusted_raw(min(cap_raw, max_buy_raw), qty_scale)  # noqa: SLF001

    # 非五段折線之可抽換模型保底：於整數最小單位區間二分搜尋
    if (
        price_model.price_at(good_id, stock_before, daily, is_specialty=is_spec)
        > max_marginal_price
    ):
        return Quantity.zero(qty_scale)
    lo = 0
    hi = cap_raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        after_q = Quantity(raw=stock_before.raw - mid, scale=qty_scale)
        if (
            price_model.price_at(good_id, after_q, daily, is_specialty=is_spec)
            <= max_marginal_price
        ):
            lo = mid
        else:
            hi = mid - 1
    return Quantity(raw=lo, scale=qty_scale)


def max_sell_qty_within_price_limit(
    *,
    market: CityMarket,
    good_id: str,
    min_marginal_price: Fraction,
    max_qty: Quantity,
) -> Quantity:
    """精確計算在賣後市場邊際單價不低於下限的前提下，最多可賣出之數量。"""
    if min_marginal_price < 0:
        raise ValueError(
            f"min_marginal_price must be >= 0, got {min_marginal_price}"
        )
    stock_before = market.max_buyable_quantity(good_id)
    qty_scale = stock_before.scale
    if max_qty.scale != qty_scale:
        raise ValueError(
            f"max_qty scale {max_qty.scale} != market qty_scale {qty_scale}"
        )
    if max_qty.raw <= 0:
        return Quantity.zero(qty_scale)

    daily = market.pricing_reference_rate.consumption_of(good_id)
    is_spec = market.is_specialty(good_id)
    price_model = market._price_model  # noqa: SLF001

    if daily.numerator == 0:
        floor_price = price_model.price_at(
            good_id, stock_before, daily, is_specialty=is_spec
        )
        return (
            max_qty
            if floor_price >= min_marginal_price
            else Quantity.zero(qty_scale)
        )

    if isinstance(price_model, FiveBandPriceModel):
        knots = price_model.clamped_days_knots(good_id, is_specialty=is_spec)
        y_ceiling = knots[0][1]
        y_floor = knots[-1][1]
        if min_marginal_price > y_ceiling:
            return Quantity.zero(qty_scale)
        if min_marginal_price <= y_floor:
            return max_qty

        d_max = Fraction(0)
        for idx in range(len(knots) - 2, -1, -1):
            xa, ya = knots[idx]
            xb, yb = knots[idx + 1]
            if yb >= min_marginal_price:
                d_max = xb
                break
            if ya >= min_marginal_price:
                d_max = xa + (xb - xa) * (ya - min_marginal_price) / (ya - yb)
                break

        max_num = d_max.numerator * daily.numerator * qty_scale
        max_stock_raw = (
            max_num // (d_max.denominator * daily.denominator)
            if max_num > 0
            else 0
        )
        max_sell_raw = max(0, max_stock_raw - stock_before.raw)
        return Quantity._from_trusted_raw(min(max_qty.raw, max_sell_raw), qty_scale)  # noqa: SLF001

    # 非五段折線之可抽換模型保底：二分搜尋
    if (
        price_model.price_at(good_id, stock_before, daily, is_specialty=is_spec)
        < min_marginal_price
    ):
        return Quantity.zero(qty_scale)
    lo = 0
    hi = max_qty.raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        after_q = Quantity(raw=stock_before.raw + mid, scale=qty_scale)
        if (
            price_model.price_at(good_id, after_q, daily, is_specialty=is_spec)
            >= min_marginal_price
        ):
            lo = mid
        else:
            hi = mid - 1
    return Quantity(raw=lo, scale=qty_scale)


def max_affordable_buy_qty(
    *,
    market: CityMarket,
    good_id: str,
    max_qty: Quantity,
    available_balance: Money,
) -> Quantity:
    """精確計算在既有餘額下（含成交額與貿易稅）最多可向市場買入之數量。"""
    qty_scale = market.max_buyable_quantity(good_id).scale
    if max_qty.scale != qty_scale:
        raise ValueError(
            f"max_qty scale {max_qty.scale} != market qty_scale {qty_scale}"
        )
    cap_raw = min(max_qty.raw, market.max_buyable_quantity(good_id).raw)
    if cap_raw <= 0 or available_balance.raw <= 0:
        return Quantity.zero(qty_scale)

    full_q = Quantity(raw=cap_raw, scale=qty_scale)
    full_quote = market.quote_buy(good_id, full_q)
    if (full_quote.trade_amount + full_quote.tax_amount) <= available_balance:
        return full_q

    lo = 0
    hi = cap_raw
    while lo < hi:
        mid = (lo + hi + 1) // 2
        q = Quantity(raw=mid, scale=qty_scale)
        quote = market.quote_buy(good_id, q)
        if (quote.trade_amount + quote.tax_amount) <= available_balance:
            lo = mid
        else:
            hi = mid - 1
    return Quantity(raw=lo, scale=qty_scale)


BPS_DENOMINATOR = 10000
DEFAULT_MIN_MARGIN_BPS = 500
DEFAULT_REPAIR_THRESHOLD_PCT = 70
DEFAULT_REPAIR_TARGET_PCT = 100
DEFAULT_ARMORY_MAX_PRICE_RAW = 9000
DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD = 2

CREW_REFILL_NONE = "none"
CREW_REFILL_MIN = "min_crew"
CREW_REFILL_MAX = "max_crew"
VALID_CREW_REFILL_MODES: tuple[str, ...] = (
    CREW_REFILL_NONE,
    CREW_REFILL_MIN,
    CREW_REFILL_MAX,
)

COMBAT_DOCTRINE_ESCORT_RETREAT = "escort_screen_retreat"
COMBAT_DOCTRINE_ARMED_ENGAGE = "armed_engage"
COMBAT_DOCTRINE_RANSOM_PARLEY = "ransom_parley"
VALID_COMBAT_DOCTRINES: tuple[str, ...] = (
    COMBAT_DOCTRINE_ESCORT_RETREAT,
    COMBAT_DOCTRINE_ARMED_ENGAGE,
    COMBAT_DOCTRINE_RANSOM_PARLEY,
)
DEFAULT_COMBAT_DOCTRINE = COMBAT_DOCTRINE_ESCORT_RETREAT

PAUSE_REASON_EMPTY_LOOPS = "empty_loops"
PAUSE_REASON_STUCK_HULL = "stuck_hull"
PAUSE_REASON_STUCK_CREW = "stuck_crew"

DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD = 0
STALLED_ACTION_DROP_COST_FLOOR = "drop_cost_floor"
STALLED_ACTION_UNLOAD_TO_WAREHOUSE = "unload_to_warehouse"
VALID_STALLED_ACTIONS: tuple[str, ...] = (
    STALLED_ACTION_DROP_COST_FLOOR,
    STALLED_ACTION_UNLOAD_TO_WAREHOUSE,
)
DEFAULT_STALLED_ACTION = STALLED_ACTION_DROP_COST_FLOOR

# G15 三態動態自動貿易模式（空字串保留既有舊版／黃金測試語意）
ACTION_MODE_LEGACY = ""
ACTION_MODE_AUTO = "AUTO"
ACTION_MODE_FIXED = "FIXED"
ACTION_MODE_FULL = "FULL"
VALID_ACTION_MODES: tuple[str, ...] = (
    ACTION_MODE_LEGACY,
    ACTION_MODE_AUTO,
    ACTION_MODE_FIXED,
    ACTION_MODE_FULL,
)

# G15 規則預設值（來源：data/economy_rules.json#auto_route，僅供未注入 world_ref 之獨立單元測試保底）
DEFAULT_AUTO_ROUTE_RULES: dict[str, int] = {
    "smart_hold_buffer_pct": 5,
    "smart_hold_min_stop_share_pct": 15,
    "workshop_keep_safety_days": 10,
    "workshop_unload_target_days": 18,
    "transit_warehouse_default_target_qty": 40,
    "market_demand_horizon_pad_days": 8,
    "market_sell_max_consumption_days": 15,
    "unexplored_port_fallback_demand_qty": 10,
    "smart_hold_max_reserve_pct": 20,
    "sell_hold_for_better_port_min_gain_bps": 2500,
    "sell_hold_lookahead_max_stops": 2,
    "buy_min_profit_margin_bps": 300,
}

# G41-P3 低價抄底套利門檻：起點現價低於基準價 85% 且預估稅後淨利潤率 >= +15% 時允許補足至下游均衡水位。
BARGAIN_BUY_BASE_PRICE_BPS = 8500
BARGAIN_BUY_MIN_MARGIN_BPS = 1500

# G15 均衡庫存日數備援（來源：broker_intel.py stale_*_target_days 規格已定）
FALLBACK_EQ_DAYS_SPECIALTY = 28
FALLBACK_EQ_DAYS_NON_SPECIALTY = 10
DEFAULT_TICKS_PER_DAY = 24
PERCENT_DENOMINATOR = 100
MAX_SMART_HOLD_RESERVE_PCT_CAP = 90
# G38 W1A CI 修復：TRADER 專線超齡貨提前清倉常數（不影響玩家船隊，且不計入 record_loop_trade_qty）
TRADER_LINER_DEFAULT_MAX_HOPS = 4  # 預設最長持貨跳數上限
TRADER_LINER_DEFAULT_MAX_HOLD_TICKS = 336  # 預設最長持貨 tick 數上限（14 日）
TRADER_LINER_OVERDUE_HOP_MARGIN = 1  # 距跳數上限提前清倉餘裕（達 3 跳即清）
TRADER_LINER_OVERDUE_DAY_MARGIN = 1  # 距天數上限提前清倉餘裕（提前 1 日）


def _liquidate_overdue_trader_liner_cargo(
    *,
    fleet: Fleet,
    auto_route: PlayerAutoRoute,
    market: CityMarket,
    player_warehouse: Warehouse | None,
    port_id: str,
    target_port: str,
    round_index: int,
    current_tick: int,
    sell_unified: Callable[..., tuple[Quantity, Money]] | None,
    hull_repair_manager: HullRepairManager | None,
    world_ref: object | None,
    sold_goods_this_call: set[str],
    records: list[AutoRouteActionRecord],
) -> None:
    """僅限 TRADER 商號專線：清倉逼近或超過跳數／天數上限之貨物（不計入 record_loop_trade_qty，避免掩蓋空轉斷路器）。"""
    if fleet.owner_account.account_type is not AccountType.TRADER:
        return
    active_goods = sorted(fleet.cargo_hold.list_active_goods())
    if not active_goods:
        return

    max_hops = TRADER_LINER_DEFAULT_MAX_HOPS
    max_hold_ticks = TRADER_LINER_DEFAULT_MAX_HOLD_TICKS
    ticks_per_day = DEFAULT_TICKS_PER_DAY
    min_voyage_ticks = 1
    sea_chart = None
    hull_cfg = hull_repair_manager.config if hull_repair_manager is not None else None
    if world_ref is not None:
        sea_chart = getattr(world_ref, "sea_chart", None)
        wcfg = getattr(world_ref, "config", None)
        if wcfg is not None:
            ticks_per_day = max(1, int(getattr(wcfg, "ticks_per_day", DEFAULT_TICKS_PER_DAY)))
            min_voyage_ticks = max(1, int(getattr(wcfg, "min_voyage_ticks", 1)))
            cfg_h = getattr(wcfg, "trader_max_cargo_hops", None)
            cfg_t = getattr(wcfg, "trader_max_cargo_hold_ticks", None)
            if cfg_h is not None and int(cfg_h) > 0:
                max_hops = int(cfg_h)
            if cfg_t is not None and int(cfg_t) > 0:
                max_hold_ticks = int(cfg_t)
        tai = getattr(world_ref, "trader_ai_handler", None)
        tai_cfg = getattr(tai, "config", None) if tai is not None else None
        if tai_cfg is not None:
            th = getattr(tai_cfg, "max_cargo_hops", None)
            tt = getattr(tai_cfg, "max_cargo_hold_ticks", None)
            if th is not None and int(th) > 0:
                max_hops = int(th)
            if tt is not None and int(tt) > 0:
                max_hold_ticks = int(tt)
        if hull_cfg is None:
            hrm = getattr(world_ref, "hull_repair_manager", None)
            if hrm is not None:
                hull_cfg = getattr(hrm, "config", None)

    next_stop_port = (
        target_port
        if port_id != target_port
        else auto_route.stops[(auto_route.current_stop_index + 1) % len(auto_route.stops)].port_id
    )
    next_leg_ticks = 0
    if sea_chart is not None and next_stop_port and next_stop_port != port_id:
        try:
            rt = sea_chart.shortest_route(port_id, next_stop_port)
            spd = fleet.effective_speed_cells_per_tick(hull_cfg)
            if spd > 0:
                next_leg_ticks = int(
                    compute_voyage_ticks(
                        rt.total_distance_cells, spd, min_voyage_ticks=min_voyage_ticks
                    )
                )
        except Exception:
            next_leg_ticks = 0

    hop_cutoff = max(1, max_hops - TRADER_LINER_OVERDUE_HOP_MARGIN)
    hold_cutoff = max(1, max_hold_ticks - ticks_per_day * TRADER_LINER_OVERDUE_DAY_MARGIN)
    zero_money = Money.zero(fleet.cargo_hold.money_scale)
    tracked_goods: set[str] | None = None
    if world_ref is not None and callable(getattr(world_ref, "get_city", None)):
        city_sim = world_ref.get_city(port_id)
        if city_sim is not None:
            tracked_goods = set(getattr(city_sim, "tracked_goods", ()))

    for gid in active_goods:
        qty = fleet.cargo_hold.quantity_of(gid)
        if qty.raw <= 0:
            continue
        age = fleet.cargo_hold.lot_age_of(gid)
        if age is None:
            continue
        age_ticks = current_tick - age.first_loaded_tick
        is_overdue = (
            age.hops_held >= hop_cutoff
            or age_ticks >= hold_cutoff
            or (next_leg_ticks > 0 and age_ticks + next_leg_ticks >= max_hold_ticks)
        )
        if not is_overdue:
            continue

        if player_warehouse is not None:
            transfer_fleet_to_warehouse(
                fleet=fleet,
                warehouse=player_warehouse,
                good_id=gid,
                quantity=qty,
            )
            records.append(
                AutoRouteActionRecord(
                    stop_port_id=port_id,
                    action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                    good_id=gid,
                    executed_qty=qty,
                    net_cash_delta=zero_money,
                )
            )
            continue

        if tracked_goods is not None and gid not in tracked_goods:
            continue
        try:
            q = market.quote_sell(gid, qty, counterparty=fleet.owner_account)
        except Exception:
            continue
        if q.trade_amount.raw < q.city_tax_amount.raw + q.gov_tax_amount.raw:
            continue

        if sell_unified is not None:
            exec_qty, net_delta = sell_unified(fleet, gid, qty, None)
            if exec_qty.raw > 0:
                sold_goods_this_call.add(gid)
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id=gid,
                        executed_qty=exec_qty,
                        net_cash_delta=net_delta,
                    )
                )
        else:
            rcpt = fleet_sell_to_market(
                fleet=fleet,
                market=market,
                round_index=round_index,
                good_id=gid,
                quantity=qty,
            )
            sold_goods_this_call.add(gid)
            records.append(
                AutoRouteActionRecord(
                    stop_port_id=port_id,
                    action_type=AutoRouteActionType.SELL_TO_MARKET,
                    good_id=gid,
                    executed_qty=qty,
                    net_cash_delta=rcpt.quote.counterparty_net_cash_delta,
                )
            )


def resolve_auto_route_rules(rules: Mapping[str, int] | None) -> dict[str, int]:
    out = dict(DEFAULT_AUTO_ROUTE_RULES)
    if rules is not None:
        for key in DEFAULT_AUTO_ROUTE_RULES:
            if key in rules and rules[key] is not None:
                out[key] = max(0, int(rules[key]))
    return out


def _empty_route_pnl_bucket() -> dict[str, int]:
    return {
        "revenue_raw": 0,
        "cogs_raw": 0,
        "gross_profit_raw": 0,
        "trade_tax_raw": 0,
        "sailor_wages_raw": 0,
        "hull_repair_raw": 0,
        "sailor_recruitment_raw": 0,
        "armory_supply_raw": 0,
        "lighterage_raw": 0,
        "operating_expenses_raw": 0,
        "operating_net_profit_raw": 0,
        "completed_loops": 0,
        "avg_loop_net_profit_raw": 0,
    }


def _recompute_route_pnl_totals(bucket: dict[str, int]) -> None:
    gross = bucket["revenue_raw"] - bucket["cogs_raw"]
    opex = (
        bucket["trade_tax_raw"]
        + bucket["sailor_wages_raw"]
        + bucket["hull_repair_raw"]
        + bucket["sailor_recruitment_raw"]
        + bucket["armory_supply_raw"]
        + bucket["lighterage_raw"]
    )
    net = gross - opex
    bucket["gross_profit_raw"] = gross
    bucket["operating_expenses_raw"] = opex
    bucket["operating_net_profit_raw"] = net
    loops = bucket["completed_loops"]
    bucket["avg_loop_net_profit_raw"] = (
        int(Fraction(net, loops)) if loops > 0 else 0
    )


class AutoRouteActionType(str, Enum):
    """玩家自動循環貿易航線單站動作類型（economy_v8.md §7.4）。"""

    BUY_FROM_MARKET = "buy_from_market"
    SELL_TO_MARKET = "sell_to_market"
    LOAD_FROM_WAREHOUSE = "load_from_warehouse"
    UNLOAD_TO_WAREHOUSE = "unload_to_warehouse"


@dataclass(frozen=True)
class AutoRouteAction:
    """單一停靠站內的一個有序自動交易／裝卸動作。"""

    action_type: AutoRouteActionType
    good_id: str
    quantity: Quantity | None = None
    price_limit: Fraction | None = None
    fill_up_to_qty_raw: int | None = None
    keep_floor_qty_raw: int | None = None
    protect_cost_basis: bool = False
    min_margin_bps: int = DEFAULT_MIN_MARGIN_BPS
    mode: str = ACTION_MODE_LEGACY
    fixed_qty_raw: int | None = None
    safety_days: int = 0
    target_stock_raw: int = 0

    def __post_init__(self) -> None:
        if not self.good_id:
            raise ValueError("AutoRouteAction.good_id must be non-empty")
        if self.mode not in VALID_ACTION_MODES:
            raise ValueError(f"Invalid AutoRouteAction.mode: {self.mode!r}")
        if self.quantity is not None and self.quantity.raw <= 0:
            raise ValueError(
                f"AutoRouteAction.quantity must be > 0 when set, got raw={self.quantity.raw}"
            )
        if self.fixed_qty_raw is not None and self.fixed_qty_raw < 0:
            raise ValueError(
                f"AutoRouteAction.fixed_qty_raw must be >= 0 when set, got {self.fixed_qty_raw}"
            )
        if self.safety_days < 0:
            raise ValueError(f"AutoRouteAction.safety_days must be >= 0, got {self.safety_days}")
        if self.target_stock_raw < 0:
            raise ValueError(
                f"AutoRouteAction.target_stock_raw must be >= 0, got {self.target_stock_raw}"
            )
        if self.price_limit is not None:
            if self.action_type not in (
                AutoRouteActionType.BUY_FROM_MARKET,
                AutoRouteActionType.SELL_TO_MARKET,
            ):
                raise ValueError(
                    f"price_limit is only allowed for market buy/sell actions, "
                    f"got {self.action_type.value}"
                )
            if self.price_limit < 0:
                raise ValueError(
                    f"price_limit must be >= 0, got {self.price_limit}"
                )
        if self.fill_up_to_qty_raw is not None:
            if self.action_type is not AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
                raise ValueError("fill_up_to_qty_raw is only allowed for unload_to_warehouse")
            if self.fill_up_to_qty_raw < 0:
                raise ValueError("fill_up_to_qty_raw must be >= 0")
        if self.keep_floor_qty_raw is not None:
            if self.action_type is not AutoRouteActionType.LOAD_FROM_WAREHOUSE:
                raise ValueError("keep_floor_qty_raw is only allowed for load_from_warehouse")
            if self.keep_floor_qty_raw < 0:
                raise ValueError("keep_floor_qty_raw must be >= 0")
        if self.min_margin_bps < 0:
            raise ValueError("min_margin_bps must be >= 0")

    def effective_fixed_qty_raw(self) -> int:
        if self.fixed_qty_raw is not None:
            return max(0, int(self.fixed_qty_raw))
        if self.quantity is not None:
            return max(0, int(self.quantity.raw))
        return 0


@dataclass(frozen=True)
class AutoRouteStop:
    """自動循環航線之單一停靠港口與動作清單。"""

    port_id: str
    actions: tuple[AutoRouteAction, ...] = ()

    def __post_init__(self) -> None:
        if not self.port_id:
            raise ValueError("AutoRouteStop.port_id must be non-empty")


@dataclass(frozen=True)
class AutoRouteActionRecord:
    """自動循環航線單筆動作實際執行結果紀錄。"""

    stop_port_id: str
    action_type: AutoRouteActionType
    good_id: str
    executed_qty: Quantity
    net_cash_delta: Money


class PlayerAutoRoute:
    """玩家船隊專屬的自動循環貿易航線控制器（可隨時暫停與恢復，並可自訂自動修船門檻）。"""

    def __init__(
        self,
        *,
        stops: tuple[AutoRouteStop, ...],
        sea_chart: SeaChart,
        start_stop_index: int = 0,
        enabled: bool = True,
        auto_repair_enabled: bool = True,
        auto_repair_threshold_ratio: Fraction | None = None,
        auto_repair_target_ratio: Fraction | None = None,
        crew_refill_mode: str = CREW_REFILL_NONE,
        auto_refill_armory: bool = False,
        armory_max_price_raw: int = DEFAULT_ARMORY_MAX_PRICE_RAW,
        account_cash_reserve_floor_raw: int = 0,
        auto_pause_on_empty_loops: bool = False,
        empty_loop_pause_threshold: int = DEFAULT_EMPTY_LOOP_PAUSE_THRESHOLD,
        combat_doctrine: str = DEFAULT_COMBAT_DOCTRINE,
        smart_hold_reserve: bool = True,
        route_name: str = "",
        stalled_loops_stop_loss_threshold: int = DEFAULT_STALLED_LOOPS_STOP_LOSS_THRESHOLD,
        stalled_loops_action: str = DEFAULT_STALLED_ACTION,
    ) -> None:
        if len(stops) < 2:
            raise ValueError("PlayerAutoRoute requires at least 2 stops")
        for stop in stops:
            if not sea_chart.is_port(stop.port_id):
                raise ValueError(
                    f"AutoRouteStop port {stop.port_id!r} is not a valid port on SeaChart"
                )
        for idx in range(len(stops)):
            next_idx = (idx + 1) % len(stops)
            if stops[idx].port_id == stops[next_idx].port_id:
                raise ValueError(
                    f"Adjacent auto-route stops cannot repeat the same port: {stops[idx].port_id!r}"
                )
        if start_stop_index < 0 or start_stop_index >= len(stops):
            raise ValueError(
                f"start_stop_index {start_stop_index} out of range [0, {len(stops)})"
            )
        if auto_repair_threshold_ratio is not None and (
            auto_repair_threshold_ratio <= 0 or auto_repair_threshold_ratio > 1
        ):
            raise ValueError(
                f"auto_repair_threshold_ratio must be in (0, 1], got {auto_repair_threshold_ratio}"
            )
        if auto_repair_target_ratio is not None and (
            auto_repair_target_ratio <= 0 or auto_repair_target_ratio > 1
        ):
            raise ValueError(
                f"auto_repair_target_ratio must be in (0, 1], got {auto_repair_target_ratio}"
            )
        if (
            auto_repair_threshold_ratio is not None
            and auto_repair_target_ratio is not None
            and auto_repair_threshold_ratio > auto_repair_target_ratio
        ):
            raise ValueError(
                "auto_repair_threshold_ratio must be <= auto_repair_target_ratio"
            )
        if crew_refill_mode not in VALID_CREW_REFILL_MODES:
            raise ValueError(f"Invalid crew_refill_mode: {crew_refill_mode!r}")
        if armory_max_price_raw < 0:
            raise ValueError("armory_max_price_raw must be >= 0")
        if account_cash_reserve_floor_raw < 0:
            raise ValueError("account_cash_reserve_floor_raw must be >= 0")
        if empty_loop_pause_threshold < 1:
            raise ValueError("empty_loop_pause_threshold must be >= 1")
        if stalled_loops_stop_loss_threshold < 0:
            raise ValueError("stalled_loops_stop_loss_threshold must be >= 0")
        if stalled_loops_action not in VALID_STALLED_ACTIONS:
            raise ValueError(f"Invalid stalled_loops_action: {stalled_loops_action!r}")
        if combat_doctrine not in VALID_COMBAT_DOCTRINES:
            raise ValueError(f"Invalid combat_doctrine: {combat_doctrine!r}")

        self._stops = stops
        self._current_stop_index = start_stop_index
        self._enabled = enabled
        self._auto_repair_enabled = auto_repair_enabled
        self._auto_repair_threshold_ratio = auto_repair_threshold_ratio
        self._auto_repair_target_ratio = auto_repair_target_ratio
        self._crew_refill_mode = crew_refill_mode
        self._auto_refill_armory = auto_refill_armory
        self._armory_max_price_raw = armory_max_price_raw
        self._account_cash_reserve_floor_raw = account_cash_reserve_floor_raw
        self._auto_pause_on_empty_loops = auto_pause_on_empty_loops
        self._empty_loop_pause_threshold = empty_loop_pause_threshold
        self._stalled_loops_stop_loss_threshold = stalled_loops_stop_loss_threshold
        self._stalled_loops_action = stalled_loops_action
        self._combat_doctrine = combat_doctrine
        self._smart_hold_reserve = bool(smart_hold_reserve)
        self._route_name: str = str(route_name).strip()
        self._last_executed_arrived_tick: int | None = None
        self._last_sell_executed_arrived_tick: int | None = None
        self._last_buy_executed_arrived_tick: int | None = None
        self._last_loop_checked_arrived_tick: int | None = None
        self._current_loop_trade_qty_raw: int = 0
        self._consecutive_empty_loops: int = 0
        self._current_loop_sell_qty_raw: int = 0
        self._consecutive_stalled_sell_loops: int = 0
        self._stop_loss_active: bool = False
        self._stop_loss_triggered_count: int = 0
        self._last_pause_reason: str = ""
        self._last_pause_tick: int = -1
        self._pause_alert_seq: int = 0
        self._pause_alerts: list[dict[str, int | str]] = []
        self._route_pnl_bucket: dict[str, int] = _empty_route_pnl_bucket()
        self._pnl_last_snapshot: dict[str, int] | None = None

    @property
    def stops(self) -> tuple[AutoRouteStop, ...]:
        return self._stops

    @property
    def current_stop_index(self) -> int:
        return self._current_stop_index

    @property
    def current_target_port_id(self) -> str:
        return self._stops[self._current_stop_index].port_id

    @property
    def enabled(self) -> bool:
        return self._enabled

    @property
    def is_paused(self) -> bool:
        return (not self._enabled) and bool(self._last_pause_reason)

    @property
    def route_name(self) -> str:
        return self._route_name

    def set_route_name(self, name: str) -> None:
        self._route_name = str(name).strip()

    @property
    def auto_repair_enabled(self) -> bool:
        return self._auto_repair_enabled

    @property
    def auto_repair_threshold_ratio(self) -> Fraction | None:
        return self._auto_repair_threshold_ratio

    @property
    def auto_repair_target_ratio(self) -> Fraction | None:
        return self._auto_repair_target_ratio

    @property
    def crew_refill_mode(self) -> str:
        return self._crew_refill_mode

    @property
    def auto_refill_armory(self) -> bool:
        return self._auto_refill_armory

    @property
    def armory_max_price_raw(self) -> int:
        return self._armory_max_price_raw

    @property
    def account_cash_reserve_floor_raw(self) -> int:
        return self._account_cash_reserve_floor_raw

    @property
    def auto_pause_on_empty_loops(self) -> bool:
        return self._auto_pause_on_empty_loops

    @property
    def empty_loop_pause_threshold(self) -> int:
        return self._empty_loop_pause_threshold

    @property
    def stalled_loops_stop_loss_threshold(self) -> int:
        return self._stalled_loops_stop_loss_threshold

    @property
    def stalled_loops_action(self) -> str:
        return self._stalled_loops_action

    @property
    def current_loop_sell_qty_raw(self) -> int:
        return self._current_loop_sell_qty_raw

    @property
    def consecutive_stalled_sell_loops(self) -> int:
        return self._consecutive_stalled_sell_loops

    @property
    def stop_loss_active(self) -> bool:
        return self._stop_loss_active

    @property
    def stop_loss_triggered_count(self) -> int:
        return self._stop_loss_triggered_count

    @property
    def combat_doctrine(self) -> str:
        return self._combat_doctrine

    @property
    def smart_hold_reserve(self) -> bool:
        return self._smart_hold_reserve

    @property
    def current_loop_trade_qty_raw(self) -> int:
        return self._current_loop_trade_qty_raw

    @property
    def consecutive_empty_loops(self) -> int:
        return self._consecutive_empty_loops

    @property
    def last_pause_reason(self) -> str:
        return self._last_pause_reason

    @property
    def last_pause_tick(self) -> int:
        return self._last_pause_tick

    @property
    def pause_alerts(self) -> tuple[dict[str, int | str], ...]:
        return tuple(dict(a) for a in self._pause_alerts)

    @property
    def route_pnl_bucket(self) -> dict[str, int]:
        return dict(self._route_pnl_bucket)

    @property
    def has_dynamic_features(self) -> bool:
        for stop in self._stops:
            for act in stop.actions:
                if act.mode != ACTION_MODE_LEGACY:
                    return True
        return False

    @property
    def has_stage4_features(self) -> bool:
        if self.has_dynamic_features:
            return True
        if (
            self._crew_refill_mode != CREW_REFILL_NONE
            or self._auto_refill_armory
            or self._account_cash_reserve_floor_raw > 0
            or self._auto_pause_on_empty_loops
            or self._stalled_loops_stop_loss_threshold > 0
        ):
            return True
        for stop in self._stops:
            for act in stop.actions:
                if (
                    act.fill_up_to_qty_raw is not None
                    or act.keep_floor_qty_raw is not None
                    or act.protect_cost_basis
                ):
                    return True
        return False

    @property
    def last_executed_arrived_tick(self) -> int | None:
        return self._last_executed_arrived_tick

    @property
    def last_sell_executed_arrived_tick(self) -> int | None:
        return self._last_sell_executed_arrived_tick

    @property
    def last_buy_executed_arrived_tick(self) -> int | None:
        return self._last_buy_executed_arrived_tick

    @property
    def last_loop_checked_arrived_tick(self) -> int | None:
        return self._last_loop_checked_arrived_tick

    def pause(self) -> None:
        self._enabled = False

    def pause_with_alert(
        self, reason: str, port_id: str, tick: int, day_index: int
    ) -> None:
        self._enabled = False
        self._last_pause_reason = reason
        self._last_pause_tick = tick
        self._pause_alert_seq += 1
        self._pause_alerts.append(
            {
                "seq": self._pause_alert_seq,
                "reason": reason,
                "port_id": port_id,
                "tick": tick,
                "day_index": day_index,
            }
        )
        if len(self._pause_alerts) > 20:
            self._pause_alerts = self._pause_alerts[-20:]

    def resume(self) -> None:
        if (
            self._last_pause_reason == PAUSE_REASON_EMPTY_LOOPS
            and self._last_sell_executed_arrived_tick is not None
            and self._last_sell_executed_arrived_tick
            == self._last_buy_executed_arrived_tick
        ):
            self._last_loop_checked_arrived_tick = (
                self._last_buy_executed_arrived_tick
            )
        self._consecutive_empty_loops = 0
        self._current_loop_sell_qty_raw = 0
        self._consecutive_stalled_sell_loops = 0
        self._stop_loss_active = False
        self._last_pause_reason = ""
        self._enabled = True

    def record_loop_trade_qty(self, qty_raw: int) -> None:
        if qty_raw > 0:
            self._current_loop_trade_qty_raw += qty_raw

    def record_loop_sell_qty(self, qty_raw: int) -> None:
        if qty_raw > 0:
            self._current_loop_sell_qty_raw += qty_raw

    def clear_stop_loss_after_unload(self) -> None:
        self._consecutive_stalled_sell_loops = 0
        self._current_loop_sell_qty_raw = 0
        self._stop_loss_active = False

    def complete_loop_check(
        self, port_id: str, tick: int, day_index: int, *, has_cargo: bool = False
    ) -> bool:
        """於末站離港前結算整圈成交量；若觸發連空暫停則回傳 True，若連滯未賣則啟動止損旗標。"""
        self._route_pnl_bucket["completed_loops"] += 1
        _recompute_route_pnl_totals(self._route_pnl_bucket)
        if self._current_loop_trade_qty_raw <= 0:
            self._consecutive_empty_loops += 1
        else:
            self._consecutive_empty_loops = 0
        self._current_loop_trade_qty_raw = 0
        if has_cargo and self._current_loop_sell_qty_raw <= 0:
            self._consecutive_stalled_sell_loops += 1
        else:
            self._consecutive_stalled_sell_loops = 0
        self._current_loop_sell_qty_raw = 0
        if (
            self._stalled_loops_stop_loss_threshold > 0
            and self._consecutive_stalled_sell_loops
            >= self._stalled_loops_stop_loss_threshold
        ):
            self._stop_loss_active = True
            self._stop_loss_triggered_count += 1
        else:
            self._stop_loss_active = False
        if (
            self._auto_pause_on_empty_loops
            and self._consecutive_empty_loops >= self._empty_loop_pause_threshold
        ):
            self.pause_with_alert(PAUSE_REASON_EMPTY_LOOPS, port_id, tick, day_index)
            return True
        return False

    def reset_route_pnl_stats(self, current_fleet_snapshot: dict[str, int] | None = None) -> None:
        self._route_pnl_bucket = _empty_route_pnl_bucket()
        self._pnl_last_snapshot = (
            dict(current_fleet_snapshot) if current_fleet_snapshot is not None else None
        )

    def sync_route_pnl_from_fleet_bucket(
        self, snapshot: dict[str, int], *, apply_delta: bool
    ) -> None:
        if self._pnl_last_snapshot is None:
            self._pnl_last_snapshot = dict(snapshot)
            return
        if apply_delta:
            prev = self._pnl_last_snapshot
            self._route_pnl_bucket["revenue_raw"] += max(
                0, snapshot["sales_revenue_raw"] - prev["sales_revenue_raw"]
            )
            self._route_pnl_bucket["cogs_raw"] += max(
                0, snapshot["cogs_raw"] - prev["cogs_raw"]
            )
            self._route_pnl_bucket["trade_tax_raw"] += max(
                0, snapshot["trade_tax_raw"] - prev["trade_tax_raw"]
            )
            self._route_pnl_bucket["sailor_wages_raw"] += max(
                0, snapshot["crew_wages_raw"] - prev["crew_wages_raw"]
            )
            self._route_pnl_bucket["hull_repair_raw"] += max(
                0, snapshot["ship_repair_raw"] - prev["ship_repair_raw"]
            )
            self._route_pnl_bucket["sailor_recruitment_raw"] += max(
                0, snapshot["sailor_recruitment_raw"] - prev["sailor_recruitment_raw"]
            )
            self._route_pnl_bucket["armory_supply_raw"] += max(
                0, snapshot["armory_supply_raw"] - prev["armory_supply_raw"]
            )
            self._route_pnl_bucket["lighterage_raw"] += max(
                0, snapshot["lighterage_fee_raw"] - prev["lighterage_fee_raw"]
            )
            _recompute_route_pnl_totals(self._route_pnl_bucket)
        self._pnl_last_snapshot = dict(snapshot)

    def mark_sell_executed_for_arrival(self, arrived_tick: int) -> None:
        self._last_sell_executed_arrived_tick = arrived_tick

    def mark_buy_executed_for_arrival(self, arrived_tick: int) -> None:
        self._last_buy_executed_arrived_tick = arrived_tick

    def mark_executed_for_arrival(self, arrived_tick: int) -> None:
        self._last_executed_arrived_tick = arrived_tick

    def mark_loop_checked_for_arrival(self, arrived_tick: int) -> None:
        self._last_loop_checked_arrived_tick = arrived_tick

    def advance_to_next_stop(self) -> str:
        self._current_stop_index = (self._current_stop_index + 1) % len(self._stops)
        return self._stops[self._current_stop_index].port_id


def _max_loadable_units_raw(
    *,
    fleet: Fleet,
    good_id: str,
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
) -> int:
    qty_scale = fleet.cargo_hold.qty_scale
    remaining_space = fleet.remaining_cargo_space(
        per_good_spaces=per_good_spaces,
        default_space=default_good_cargo_space,
    )
    if remaining_space <= 0:
        return 0
    unit_space = resolve_good_cargo_space(
        good_id,
        per_good_spaces=per_good_spaces,
        default_space=default_good_cargo_space,
    )
    exact_units = (remaining_space / unit_space) * Fraction(qty_scale, 1)
    return _floor_fraction_to_int(exact_units)


def _compute_cost_basis_sell_floor(
    *,
    fleet: Fleet,
    market: CityMarket,
    good_id: str,
    min_margin_bps: int,
    base_price_limit: Fraction | None,
) -> Fraction | None:
    avg_cost = fleet.cargo_hold.avg_unit_cost_of(good_id)
    if avg_cost <= 0:
        return base_price_limit
    margin_mult = Fraction(BPS_DENOMINATOR + max(0, min_margin_bps), BPS_DENOMINATOR)
    target_net = avg_cost * margin_mult
    tax_rate = market.effective_trade_tax_rate(fleet.owner_account)
    keep_ratio = Fraction(1, 1) - tax_rate
    if keep_ratio > 0:
        min_pretax = target_net / keep_ratio
    else:
        min_pretax = target_net
    # 向上進位至 raw 單位最小精度，確保成交後稅後實得絕不低於含稅成本加保本毛利
    money_scale = fleet.cargo_hold.money_scale
    ceil_raw = _ceil_fraction_to_int(min_pretax * Fraction(money_scale, 1))
    floor_frac = Fraction(ceil_raw, money_scale)
    if base_price_limit is None:
        return floor_frac
    return max(base_price_limit, floor_frac)


def migrate_legacy_action_dict(ad: Mapping[str, object]) -> dict[str, object]:
    """將無 mode 欄位之 G13/G14 舊自動航線動作字典無損遷移為 G15 三態結構。"""
    out = dict(ad)
    raw_mode = str(out.get("mode", "") or "").upper()
    if raw_mode in (ACTION_MODE_AUTO, ACTION_MODE_FIXED, ACTION_MODE_FULL):
        out["mode"] = raw_mode
    else:
        fill_v = out.get("fill_up_to_qty_raw", None)
        q_raw_v = out.get("quantity_raw", out.get("qty_raw", None))
        q_units_v = out.get("qty_units", None)
        is_unlim = bool(out.get("unlimited", out.get("unlimited_qty", False)))
        if fill_v is not None:
            out["mode"] = ACTION_MODE_AUTO
            out["target_stock_raw"] = max(0, int(fill_v))
            out["fixed_qty_raw"] = None
        elif is_unlim:
            out["mode"] = ACTION_MODE_FULL
            out["fixed_qty_raw"] = None
        elif q_raw_v is not None and int(q_raw_v) > 0:
            out["mode"] = ACTION_MODE_FIXED
            out["fixed_qty_raw"] = int(q_raw_v)
        elif q_units_v is not None and int(q_units_v) > 0:
            out["mode"] = ACTION_MODE_FIXED
            out["fixed_qty_raw"] = int(q_units_v)
        else:
            out["mode"] = ACTION_MODE_FULL
            out["fixed_qty_raw"] = None
    if "safety_days" not in out or out["safety_days"] is None:
        out["safety_days"] = 0
    if "target_stock_raw" not in out or out["target_stock_raw"] is None:
        fill_v2 = out.get("fill_up_to_qty_raw", None)
        out["target_stock_raw"] = max(0, int(fill_v2)) if fill_v2 is not None else 0
    return out


def _allocate_largest_remainder_ints(
    total: int,
    weights: list[tuple[str, int]],
) -> dict[str, int]:
    """純整數最大餘數分配（同餘數依 key 字典序升序，跨語言 100% 決定性）。"""
    out: dict[str, int] = {k: 0 for k, _ in weights}
    if total <= 0 or not weights:
        return out
    sum_w = sum(max(0, int(w)) for _, w in weights)
    if sum_w <= 0:
        return out
    used = 0
    rems: list[tuple[int, str]] = []
    for k, w in weights:
        wv = max(0, int(w))
        num = total * wv
        q = num // sum_w
        r = num % sum_w
        out[k] = q
        used += q
        rems.append((r, k))
    left = total - used
    if left > 0:
        rems.sort(key=lambda item: (-item[0], item[1]))
        for idx in range(min(left, len(rems))):
            out[rems[idx][1]] += 1
    return out


def _get_world_auto_route_rules(world_ref: object | None) -> dict[str, int]:
    if world_ref is None:
        return resolve_auto_route_rules(None)
    getter = getattr(world_ref, "auto_route_rules", None)
    raw = getter() if callable(getter) else getter
    if isinstance(raw, Mapping):
        return resolve_auto_route_rules(raw)
    return resolve_auto_route_rules(None)


def _get_ticks_per_day(world_ref: object | None) -> int:
    if world_ref is None:
        return DEFAULT_TICKS_PER_DAY
    cfg = getattr(world_ref, "config", None)
    val = getattr(cfg, "ticks_per_day", None)
    if val is not None and int(val) > 0:
        return int(val)
    return DEFAULT_TICKS_PER_DAY


def _resolve_merchant_warehouse(
    world_ref: object | None,
    port_id: str,
    owner_id: str,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> Warehouse | None:
    if world_ref is None or not port_id or not owner_id:
        return None
    if owner_account_type is AccountType.PLAYER:
        get_wh = getattr(world_ref, "get_player_warehouse", None)
        if callable(get_wh):
            return get_wh(port_id, owner_id)
    else:
        if owner_account_type is AccountType.TRADER:
            get_twh = getattr(world_ref, "get_trader_warehouse", None)
            if callable(get_twh):
                return get_twh(port_id, owner_id)
        get_mwh = getattr(world_ref, "get_merchant_warehouse", None)
        if callable(get_mwh):
            wh_t = (
                WarehouseOwnerType.TRADER
                if owner_account_type is AccountType.TRADER
                else WarehouseOwnerType.PLAYER
            )
            return get_mwh(wh_t, port_id, owner_id)
    get_city = getattr(world_ref, "get_city", None)
    if callable(get_city):
        try:
            cs = get_city(port_id)
        except Exception:
            cs = None
        reg = getattr(cs, "warehouse_registry", None) if cs is not None else None
        if reg is not None:
            wh_type = (
                WarehouseOwnerType.PLAYER
                if owner_account_type is AccountType.PLAYER
                else WarehouseOwnerType.TRADER
                if owner_account_type is AccountType.TRADER
                else None
            )
            if wh_type is not None:
                wid = WarehouseId(wh_type, port_id, owner_id)
                try:
                    return reg.get_warehouse(wid)
                except KeyError:
                    return None
    return None


def _keeper_lock_floor_raw(
    world_ref: object | None,
    port_id: str,
    good_id: str,
    owner_account_type: AccountType,
) -> int:
    """僅對 PLAYER 船隊查詢商棧掌櫃「本棧鎖倉底線」（AI 商隊一律回傳 0）。"""
    if owner_account_type is not AccountType.PLAYER:
        return 0
    if world_ref is None or not port_id or not good_id:
        return 0
    keeper = getattr(world_ref, "warehouse_keeper", None)
    if keeper is None or not getattr(keeper, "enabled", False):
        return 0
    fn = getattr(keeper, "effective_lock_floor_raw", None)
    if fn is None:
        return 0
    return max(0, int(fn(world_ref, port_id, good_id)))


def _workshop_daily_need_raw(
    world_ref: object | None,
    port_id: str,
    player_id: str,
    good_id: str,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> Fraction:
    """讀取本號第一方私帳：本港未封存自家工坊對指定原料之每日總需求量（raw/日）。"""
    if world_ref is None or not port_id or not player_id or not good_id:
        return Fraction(0)
    get_city = getattr(world_ref, "get_city", None)
    if not callable(get_city):
        return Fraction(0)
    try:
        city_sim = get_city(port_id)
    except Exception:
        return Fraction(0)
    if city_sim is None:
        return Fraction(0)
    total = Fraction(0)
    workshops = getattr(city_sim, "workshops", ())
    for ws in workshops:
        owner = getattr(ws, "owner_account", None)
        if owner is None:
            continue
        if (
            getattr(owner, "account_type", None) is not owner_account_type
            or getattr(owner, "entity_id", "") != player_id
        ):
            continue
        if getattr(ws, "is_mothballed", False):
            continue
        max_w = int(getattr(ws, "max_workers", 0))
        eff_max_fn = getattr(ws, "effective_max_workers", None)
        eff_max = int(eff_max_fn()) if callable(eff_max_fn) else max_w
        if max_w <= 0 or eff_max <= 0:
            continue
        active_w = int(getattr(ws, "active_workers", 0))
        w_cnt = active_w if active_w > 0 else eff_max
        demands = getattr(ws, "full_input_demands", None)
        if isinstance(demands, Mapping):
            raw_q = demands.get(good_id, None)
            if raw_q is not None:
                raw_val = raw_q.raw if hasattr(raw_q, "raw") else int(raw_q)
                if raw_val > 0:
                    total += Fraction(raw_val * w_cnt, max_w)
        elif isinstance(demands, (tuple, list)):
            for row in demands:
                if len(row) >= 2 and str(row[0]) == good_id:
                    raw_q = row[1]
                    raw_val = raw_q.raw if hasattr(raw_q, "raw") else int(raw_q)
                    if raw_val > 0:
                        total += Fraction(raw_val * w_cnt, max_w)
    return total


def _has_live_player_presence(
    world_ref: object | None,
    cur_port_id: str,
    dst_port_id: str,
    player_id: str,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> bool:
    if dst_port_id == cur_port_id:
        return True
    if world_ref is None or not player_id:
        return False
    if _resolve_merchant_warehouse(world_ref, dst_port_id, player_id, owner_account_type) is not None:
        return True
    reg = getattr(world_ref, "fleet_registry", None)
    if reg is not None:
        docked_fn = getattr(reg, "docked_fleets_at_port", None)
        if callable(docked_fn):
            for fl in docked_fn(dst_port_id):
                acct = getattr(fl, "owner_account", None)
                if (
                    acct is not None
                    and getattr(acct, "account_type", None) is owner_account_type
                    and getattr(acct, "entity_id", "") == player_id
                ):
                    return True
    return False


def _estimate_voyage_days(
    world_ref: object | None,
    fleet: Fleet,
    from_port: str,
    to_port: str,
) -> int:
    if from_port == to_port or world_ref is None:
        return 1
    sea_chart = getattr(world_ref, "sea_chart", None)
    if sea_chart is None:
        return 1
    try:
        from silver_sim.sea_chart import compute_voyage_ticks

        eff_fn = getattr(fleet, "effective_speed_cells_per_tick", None)
        speed = eff_fn() if callable(eff_fn) else fleet.speed_cells_per_tick()
        if speed <= 0:
            speed = Fraction(1)
        ticks = compute_voyage_ticks(
            sea_chart.shortest_route(from_port, to_port).total_distance_cells,
            speed,
            min_voyage_ticks=1,
        )
        tpd = _get_ticks_per_day(world_ref)
        return max(1, (int(ticks) + tpd - 1) // tpd)
    except Exception:
        return 1


def _estimate_lighterage_unit_fee(
    world_ref: object | None,
    fleet: Fleet,
    dst_port_id: str,
    good_id: str,
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
) -> Fraction:
    if world_ref is None:
        return Fraction(0)
    hlm = getattr(world_ref, "harbor_lighterage_manager", None)
    if hlm is None or not getattr(hlm, "enabled", False):
        return Fraction(0)
    if not getattr(fleet, "has_deep_draft_ship", False):
        return Fraction(0)
    is_shallow = getattr(hlm, "is_shallow_port", None)
    if not callable(is_shallow) or not is_shallow(dst_port_id):
        return Fraction(0)
    cfg = getattr(hlm, "config", None)
    fee_per_cap = getattr(cfg, "fee_per_deep_cargo_capacity", Fraction(0)) if cfg is not None else Fraction(0)
    unit_sp = resolve_good_cargo_space(
        good_id,
        per_good_spaces=per_good_spaces,
        default_space=default_good_cargo_space,
    )
    money_scale = fleet.cargo_hold.money_scale
    exact = Fraction(fee_per_cap) * unit_sp
    if exact <= 0:
        return Fraction(0)
    raw = _ceil_fraction_to_int(exact * Fraction(money_scale, 1))
    return Fraction(raw, money_scale)


def _query_eq_days_for_market(
    world_ref: object | None,
    is_specialty: bool,
) -> int:
    hook = getattr(world_ref, "intel_sync_hook", None) if world_ref is not None else None
    cfg = getattr(hook, "config", None) if hook is not None else None
    if cfg is not None:
        attr = (
            "stale_specialty_target_days"
            if is_specialty
            else "stale_non_specialty_target_days"
        )
        val = getattr(cfg, attr, None)
        if val is not None:
            return max(0, _floor_fraction_to_int(Fraction(val)))
    return (
        FALLBACK_EQ_DAYS_SPECIALTY
        if is_specialty
        else FALLBACK_EQ_DAYS_NON_SPECIALTY
    )


def _query_known_market_view(
    world_ref: object | None,
    cur_port_id: str,
    dst_port_id: str,
    player_id: str,
    good_id: str,
    qty_scale: int,
    fallback_market: CityMarket | None = None,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> dict[str, object]:
    """嚴守三級非全知情報迷霧查詢公開市場視圖。observed_tick == 0 絕不讀取真實城市資料。"""
    if _has_live_player_presence(
        world_ref, cur_port_id, dst_port_id, player_id, owner_account_type
    ):
        mkt: CityMarket | None = None
        if dst_port_id == cur_port_id and fallback_market is not None:
            mkt = fallback_market
        elif world_ref is not None:
            get_city = getattr(world_ref, "get_city", None)
            if callable(get_city):
                try:
                    cs = get_city(dst_port_id)
                    mkt = getattr(cs, "market", None) if cs is not None else None
                except Exception:
                    mkt = None
        if mkt is not None:
            daily_f = mkt.pricing_reference_rate.consumption_of(good_id)
            stock_q = mkt.max_buyable_quantity(good_id)
            is_spec = mkt.is_specialty(good_id)
            eq_days = _query_eq_days_for_market(world_ref, is_spec)
            eq_stock_raw = _floor_fraction_to_int(daily_f * Fraction(eq_days * qty_scale, 1))
            price_model = mkt._price_model  # noqa: SLF001
            spot_p = price_model.price_at(good_id, stock_q, daily_f, is_specialty=is_spec)
            tax_rate = mkt.effective_trade_tax_rate(
                AccountId(owner_account_type, player_id)
            )
            return {
                "known": True,
                "tier": "live",
                "observed_tick": 0,
                "stock_raw": stock_q.raw,
                "daily_frac": daily_f,
                "eq_stock_raw": eq_stock_raw,
                "spot_price": spot_p,
                "tax_rate": tax_rate,
                "is_specialty": is_spec,
            }

    if world_ref is not None and player_id:
        hook = getattr(world_ref, "intel_sync_hook", None)
        owner_snap_fn = getattr(hook, "owner_ledger_snapshot", None) if hook is not None else None
        if callable(owner_snap_fn):
            snaps = owner_snap_fn(AccountId(owner_account_type, player_id))
            snap = snaps.get(dst_port_id, None) if isinstance(snaps, Mapping) else None
            obs_tick = int(getattr(snap, "observed_tick", 0)) if snap is not None else 0
            if snap is not None and obs_tick > 0:
                stock_q = snap.stock_of(good_id)
                stock_raw = stock_q.raw if hasattr(stock_q, "raw") else int(stock_q)
                daily_f = Fraction(snap.consumption_of(good_id))
                is_spec = bool(snap.is_specialty(good_id))
                eq_days = _query_eq_days_for_market(world_ref, is_spec)
                eq_stock_raw = _floor_fraction_to_int(
                    daily_f * Fraction(eq_days * qty_scale, 1)
                )
                spot_p: Fraction | None = None
                get_city = getattr(world_ref, "get_city", None)
                if callable(get_city) and fallback_market is not None:
                    price_model = fallback_market._price_model  # noqa: SLF001
                    spot_p = price_model.price_at(
                        good_id,
                        Quantity(raw=stock_raw, scale=qty_scale),
                        daily_f,
                        is_specialty=is_spec,
                    )
                tax_rate = Fraction(0)
                if hasattr(snap, "trade_tax_rate"):
                    tax_rate = Fraction(getattr(snap, "trade_tax_rate"))
                return {
                    "known": True,
                    "tier": "delayed",
                    "observed_tick": obs_tick,
                    "stock_raw": stock_raw,
                    "daily_frac": daily_f,
                    "eq_stock_raw": eq_stock_raw,
                    "spot_price": spot_p,
                    "tax_rate": tax_rate,
                    "is_specialty": is_spec,
                }

    return {"known": False, "tier": "fog"}


def _construction_shortfall_raw(
    world_ref: object | None,
    port_id: str,
    player_id: str,
    good_id: str,
    qty_scale: int,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> int:
    """讀取本號第一方私帳：本港在建集料中之自家工地／住宅與造船訂單對指定建材之未補齊缺口（raw）。"""
    if world_ref is None or not port_id or not player_id or not good_id:
        return 0
    total_shortfall = 0
    get_city = getattr(world_ref, "get_city", None)
    if callable(get_city):
        try:
            city_sim = get_city(port_id)
        except Exception:
            city_sim = None
        if city_sim is not None:
            cm = getattr(city_sim, "construction_manager", None)
            if cm is not None:
                active_fn = getattr(cm, "active_projects", None)
                projects = active_fn() if callable(active_fn) else ()
                for proj in projects:
                    if getattr(proj, "status", None) is not ConstructionStatus.GATHERING_MATERIALS:
                        continue
                    owner = getattr(proj, "owner_account", None)
                    if (
                        owner is None
                        or getattr(owner, "account_type", None) is not owner_account_type
                        or getattr(owner, "entity_id", "") != player_id
                    ):
                        continue
                    short_fn = getattr(proj, "shortfall_of", None)
                    if callable(short_fn):
                        sq = short_fn(good_id, qty_scale)
                        total_shortfall += max(0, int(sq.raw if hasattr(sq, "raw") else sq))
    list_orders_fn = getattr(world_ref, "list_shipbuilding_orders", None)
    if callable(list_orders_fn):
        try:
            orders = list_orders_fn(
                port_id=port_id,
                buyer_account=AccountId(owner_account_type, player_id),
                status=ShipbuildingStatus.GATHERING_MATERIALS,
            )
        except Exception:
            orders = ()
        for order in orders:
            if getattr(order, "status", None) is not ShipbuildingStatus.GATHERING_MATERIALS:
                continue
            if getattr(order, "port_id", "") != port_id:
                continue
            buyer = getattr(order, "buyer_account", None)
            if (
                buyer is None
                or getattr(buyer, "account_type", None) is not owner_account_type
                or getattr(buyer, "entity_id", "") != player_id
            ):
                continue
            rem_fn = getattr(order, "remaining_material_raw", None)
            if callable(rem_fn):
                total_shortfall += max(0, int(rem_fn(good_id)))
    return total_shortfall


def _compute_unload_target_raw(
    world_ref: object | None,
    dst_port_id: str,
    player_id: str,
    good_id: str,
    target_stock_raw: int,
    qty_scale: int,
    rules: Mapping[str, int],
    owner_account_type: AccountType = AccountType.PLAYER,
) -> tuple[int, bool, int, int]:
    """回傳 (target_raw, has_workshop, ws_days_target_raw, build_shortfall_raw)。"""
    ws_daily_raw = _workshop_daily_need_raw(
        world_ref, dst_port_id, player_id, good_id, owner_account_type
    )
    build_short_raw = _construction_shortfall_raw(
        world_ref, dst_port_id, player_id, good_id, qty_scale, owner_account_type
    )
    if ws_daily_raw > 0 or build_short_raw > 0:
        ws_tgt = 0
        if ws_daily_raw > 0:
            days = max(0, int(rules["workshop_unload_target_days"]))
            ws_tgt = _ceil_fraction_to_int(ws_daily_raw * Fraction(days, 1))
        demand_tgt = ws_tgt + build_short_raw
        return (
            max(int(target_stock_raw), demand_tgt),
            ws_daily_raw > 0,
            ws_tgt,
            build_short_raw,
        )
    if int(target_stock_raw) > 0:
        return (int(target_stock_raw), False, 0, 0)
    default_units = max(0, int(rules["transit_warehouse_default_target_qty"]))
    return (default_units * qty_scale, False, 0, 0)


def _get_player_warehouse_qty_raw(
    world_ref: object | None,
    port_id: str,
    player_id: str,
    good_id: str,
    fallback_wh: Warehouse | None = None,
    fallback_port_id: str = "",
    owner_account_type: AccountType = AccountType.PLAYER,
) -> int:
    wh: Warehouse | None = None
    if port_id == fallback_port_id and fallback_wh is not None:
        wh = fallback_wh
    else:
        wh = _resolve_merchant_warehouse(world_ref, port_id, player_id, owner_account_type)
    if wh is None:
        return 0
    return wh.quantity_of(good_id).raw


def _compute_reserved_for_warehouse(
    auto_route: PlayerAutoRoute,
    cur_stop_idx: int,
    fleet: Fleet,
    world_ref: object | None,
    player_id: str,
    rules: Mapping[str, int],
    cur_warehouse: Warehouse | None = None,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> dict[str, int]:
    """前置掃描下游自家商棧卸貨需求，防止中繼港 market_sell 誤賣要運給自家工坊的原料。"""
    stops = auto_route.stops
    n = len(stops)
    qty_scale = fleet.cargo_hold.qty_scale
    cur_pid = stops[cur_stop_idx].port_id
    reserved: dict[str, int] = {}
    blocked_goods: set[str] = set()
    seen_auto_wh_pairs: set[tuple[str, str]] = set()

    for step in range(1, n):
        idx = (cur_stop_idx + step) % n
        st = stops[idx]
        dst_pid = st.port_id
        for act in st.actions:
            gid = act.good_id
            if gid in blocked_goods:
                continue
            if act.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
                in_hold_raw = fleet.cargo_hold.quantity_of(gid).raw
                if in_hold_raw <= 0:
                    continue
                eff_mode = act.mode
                if eff_mode == ACTION_MODE_FULL or (
                    eff_mode == ACTION_MODE_LEGACY
                    and act.quantity is None
                    and act.fill_up_to_qty_raw is None
                ):
                    reserved[gid] = max(reserved.get(gid, 0), in_hold_raw)
                elif eff_mode == ACTION_MODE_FIXED or (
                    eff_mode == ACTION_MODE_LEGACY and act.quantity is not None
                ):
                    need = act.effective_fixed_qty_raw()
                    reserved[gid] = min(in_hold_raw, reserved.get(gid, 0) + need)
                else:
                    pair = (dst_pid, gid)
                    if pair in seen_auto_wh_pairs:
                        continue
                    seen_auto_wh_pairs.add(pair)
                    tgt_override = (
                        act.target_stock_raw
                        if act.target_stock_raw > 0
                        else (act.fill_up_to_qty_raw or 0)
                    )
                    tgt_raw, _, _, _ = _compute_unload_target_raw(
                        world_ref, dst_pid, player_id, gid, tgt_override, qty_scale, rules,
                        owner_account_type,
                    )
                    dst_wh_raw = _get_player_warehouse_qty_raw(
                        world_ref, dst_pid, player_id, gid, cur_warehouse, cur_pid,
                        owner_account_type,
                    )
                    gap = max(0, tgt_raw - dst_wh_raw)
                    reserved[gid] = min(in_hold_raw, reserved.get(gid, 0) + gap)
        # 若中途站會重新買入或裝船某貨，之後站點不須保留本站船上之該貨
        for act in st.actions:
            if act.action_type in (
                AutoRouteActionType.BUY_FROM_MARKET,
                AutoRouteActionType.LOAD_FROM_WAREHOUSE,
            ):
                blocked_goods.add(act.good_id)

    return reserved


def _compute_downstream_auto_need_raw(
    auto_route: PlayerAutoRoute,
    stop_idx: int,
    good_id: str,
    action_type: AutoRouteActionType,
    cur_port_id: str,
    fleet: Fleet,
    world_ref: object | None,
    player_id: str,
    rules: Mapping[str, int],
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
    origin_market: CityMarket | None = None,
    cur_warehouse: Warehouse | None = None,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> dict[str, object]:
    """估算指定站點 (stop_idx) 對 good_id 之下游需求、最佳賣點、每格預估淨利與迷霧層級。"""
    stops = auto_route.stops
    n = len(stops)
    src_pid = stops[stop_idx].port_id
    qty_scale = fleet.cargo_hold.qty_scale
    is_wh_load = action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE
    margin_bps = max(0, int(rules["buy_min_profit_margin_bps"]))
    unit_sp = resolve_good_cargo_space(
        good_id,
        per_good_spaces=per_good_spaces,
        default_space=default_good_cargo_space,
    )

    # 取得起運港已知買價（用於判斷下游公開市場是否有利可圖）
    src_view = _query_known_market_view(
        world_ref, cur_port_id, src_pid, player_id, good_id, qty_scale, origin_market,
        owner_account_type,
    )
    src_spot: Fraction | None = None
    src_buy_px: Fraction | None = None
    src_tax = Fraction(0)
    if src_view.get("known", False):
        src_tax = Fraction(src_view.get("tax_rate", Fraction(0)))
        sp = src_view.get("spot_price", None)
        if sp is not None:
            src_spot = Fraction(sp)
            src_buy_px = src_spot * (Fraction(1) + src_tax)

    explicit_dests: list[tuple[str, AutoRouteAction]] = []
    for step in range(1, n):
        idx = (stop_idx + step) % n
        st = stops[idx]
        hit_wh_reload = False
        for act in st.actions:
            if act.good_id != good_id:
                continue
            if act.action_type in (
                AutoRouteActionType.SELL_TO_MARKET,
                AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
            ):
                explicit_dests.append((st.port_id, act))
            elif is_wh_load and act.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE:
                hit_wh_reload = True
        if hit_wh_reload:
            break

    total_need_raw = 0
    seen_fog = False
    seen_delayed = False
    seen_live = False
    market_part_raw = 0
    wh_part_raw = 0
    ws_gap_raw = 0
    best_net_sell: Fraction | None = None
    best_target_port_id = ""
    best_target_tier = ""
    best_target_obs_tick = 0
    pad_days = max(0, int(rules["market_demand_horizon_pad_days"]))
    fog_fallback_raw = max(0, int(rules["unexplored_port_fallback_demand_qty"])) * qty_scale

    def _eval_market_dest(dst_pid: str, is_fallback: bool, skip_if_specialty: bool) -> None:
        nonlocal total_need_raw, market_part_raw, seen_fog, seen_delayed, seen_live
        nonlocal best_net_sell, best_target_port_id, best_target_tier, best_target_obs_tick
        if dst_pid == src_pid:
            return
        v = _query_known_market_view(
            world_ref, cur_port_id, dst_pid, player_id, good_id, qty_scale, origin_market,
            owner_account_type,
        )
        if not v.get("known", False):
            seen_fog = True
            market_part_raw += fog_fallback_raw
            total_need_raw += fog_fallback_raw
            return
        tier = str(v["tier"])
        if tier == "live":
            seen_live = True
        else:
            seen_delayed = True
        if skip_if_specialty and bool(v.get("is_specialty", False)):
            return
        is_bargain_arb = False
        dst_spot = v.get("spot_price", None)
        if dst_spot is not None:
            dst_tax = Fraction(v.get("tax_rate", Fraction(0)))
            lt_fee = _estimate_lighterage_unit_fee(
                world_ref, fleet, dst_pid, good_id, per_good_spaces, default_good_cargo_space
            )
            net_sell = Fraction(dst_spot) * (Fraction(1) - dst_tax) - lt_fee
            if net_sell > 0 and (
                best_net_sell is None
                or net_sell > best_net_sell
                or (net_sell == best_net_sell and dst_pid < best_target_port_id)
            ):
                best_net_sell = net_sell
                best_target_port_id = dst_pid
                best_target_tier = tier
                best_target_obs_tick = int(v.get("observed_tick", 0))
            if src_buy_px is not None:
                if (
                    net_sell * Fraction(BPS_DENOMINATOR, 1)
                    <= src_buy_px * Fraction(BPS_DENOMINATOR + margin_bps, 1)
                ):
                    return
                if not is_wh_load and src_spot is not None and origin_market is not None:
                    pm = origin_market._price_model  # noqa: SLF001
                    profiles = getattr(pm, "_profiles", None)
                    if isinstance(profiles, Mapping) and good_id in profiles:
                        bp = getattr(profiles[good_id], "base_price", None)
                        if bp is not None and Fraction(bp) > 0:
                            if src_spot * Fraction(BPS_DENOMINATOR, 1) < Fraction(bp) * Fraction(BARGAIN_BUY_BASE_PRICE_BPS, 1):
                                ceil_15 = _auto_price_ceiling_for_buy(
                                    origin_market, good_id, net_sell, BARGAIN_BUY_MIN_MARGIN_BPS, src_tax
                                )
                                if ceil_15 is not None and src_spot <= ceil_15:
                                    is_bargain_arb = True
        v_days = _estimate_voyage_days(world_ref, fleet, src_pid, dst_pid)
        daily_f = Fraction(v["daily_frac"])
        horizon_raw = _ceil_fraction_to_int(
            daily_f * Fraction((v_days + pad_days) * qty_scale, 1)
        )
        surplus_raw = max(0, int(v["stock_raw"]) - int(v["eq_stock_raw"]))
        gap_raw = max(0, horizon_raw - surplus_raw)
        if is_bargain_arb:
            gap_raw = max(gap_raw, horizon_raw)
        market_part_raw += gap_raw
        total_need_raw += gap_raw

    if explicit_dests:
        seen_market_pids: set[str] = set()
        seen_auto_wh_pids: set[str] = set()
        for dst_pid, act in explicit_dests:
            if act.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
                has_ws = False
                build_short_raw = 0
                if act.mode == ACTION_MODE_FIXED:
                    gap = act.effective_fixed_qty_raw()
                    has_ws = _workshop_daily_need_raw(
                        world_ref, dst_pid, player_id, good_id, owner_account_type
                    ) > 0
                elif act.mode == ACTION_MODE_FULL:
                    gap = _ceil_fraction_to_int(
                        fleet.total_cargo_capacity / unit_sp * Fraction(qty_scale, 1)
                    )
                    has_ws = _workshop_daily_need_raw(
                        world_ref, dst_pid, player_id, good_id, owner_account_type
                    ) > 0
                else:
                    if dst_pid in seen_auto_wh_pids:
                        continue
                    seen_auto_wh_pids.add(dst_pid)
                    tgt_override = (
                        act.target_stock_raw
                        if act.target_stock_raw > 0
                        else (act.fill_up_to_qty_raw or 0)
                    )
                    tgt_raw, has_ws, _, build_short_raw = _compute_unload_target_raw(
                        world_ref, dst_pid, player_id, good_id, tgt_override, qty_scale, rules,
                        owner_account_type,
                    )
                    dst_wh_raw = _get_player_warehouse_qty_raw(
                        world_ref, dst_pid, player_id, good_id, cur_warehouse, cur_port_id,
                        owner_account_type,
                    )
                    gap = max(0, tgt_raw - dst_wh_raw)
                wh_part_raw += gap
                if (has_ws or build_short_raw > 0) and gap > 0:
                    ws_gap_raw += gap
                total_need_raw += gap
            elif act.action_type is AutoRouteActionType.SELL_TO_MARKET:
                if dst_pid not in seen_market_pids:
                    seen_market_pids.add(dst_pid)
                    skip_spec = act.mode == ACTION_MODE_AUTO and act.price_limit is None
                    _eval_market_dest(dst_pid, False, skip_spec)
    else:
        for step in range(1, n):
            idx = (stop_idx + step) % n
            dst_pid = stops[idx].port_id
            if dst_pid != src_pid:
                _eval_market_dest(dst_pid, True, True)

    if best_target_port_id:
        tier_out = best_target_tier
    elif seen_fog and not seen_live and not seen_delayed:
        tier_out = "fog"
    elif seen_delayed:
        tier_out = "delayed"
    else:
        tier_out = "live"

    unit_slot_profit: Fraction | None = None
    is_profitable = False
    if best_net_sell is not None and src_buy_px is not None and unit_sp > 0:
        unit_slot_profit = (best_net_sell - src_buy_px) / unit_sp
        is_profitable = (
            best_net_sell * Fraction(BPS_DENOMINATOR, 1)
            > src_buy_px * Fraction(BPS_DENOMINATOR + margin_bps, 1)
        )
    elif is_wh_load and best_net_sell is not None and best_net_sell > 0 and unit_sp > 0:
        unit_slot_profit = best_net_sell / unit_sp
        is_profitable = True

    m_u = (market_part_raw + qty_scale - 1) // qty_scale if market_part_raw > 0 else 0
    w_u = (wh_part_raw + qty_scale - 1) // qty_scale if wh_part_raw > 0 else 0
    if seen_fog and m_u > 0 and w_u == 0 and not seen_live and not seen_delayed:
        summary = f"下游未探明港採保守試探配額 {m_u} 件"
    elif m_u > 0 and w_u > 0:
        summary = f"下游市集缺口 {m_u} 件與商棧缺口 {w_u} 件"
    elif w_u > 0:
        summary = f"下游自家商棧缺口 {w_u} 件"
    else:
        summary = f"下游市集缺口 {m_u} 件"
    return {
        "need_raw": total_need_raw,
        "wh_part_raw": wh_part_raw,
        "ws_gap_raw": ws_gap_raw,
        "tier": tier_out,
        "summary": summary,
        "best_net_sell": best_net_sell,
        "best_target_port_id": best_target_port_id,
        "best_target_obs_tick": best_target_obs_tick,
        "unit_slot_profit": unit_slot_profit,
        "src_tax_rate": src_tax,
        "is_profitable": is_profitable,
    }


def _auto_price_ceiling_for_buy(
    market: CityMarket,
    good_id: str,
    best_net_sell: Fraction | None,
    margin_bps: int = 0,
    src_tax_rate: Fraction = Fraction(0),
) -> Fraction | None:
    if best_net_sell is not None and best_net_sell > 0:
        eff_margin = max(0, int(margin_bps))
        return (
            best_net_sell
            * Fraction(BPS_DENOMINATOR, BPS_DENOMINATOR + eff_margin)
            / (Fraction(1) + src_tax_rate)
        )
    pm = market._price_model  # noqa: SLF001
    profiles = getattr(pm, "_profiles", None)
    if isinstance(profiles, Mapping) and good_id in profiles:
        prof = profiles[good_id]
        bp = getattr(prof, "base_price", None)
        if bp is not None and Fraction(bp) > 0:
            hs = getattr(prof, "band2_half_swing_ratio", None)
            if hs is not None and Fraction(hs) > 0:
                return Fraction(bp) * (Fraction(1) + Fraction(hs))
            return Fraction(bp)
    return None


def _compute_expected_freed_slots(
    auto_route: PlayerAutoRoute,
    cur_stop_idx: int,
    stop_demand_slots: Mapping[int, int],
    fleet: Fleet,
    world_ref: object | None,
    player_id: str,
    rules: Mapping[str, int],
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
    origin_market: CityMarket | None,
    cur_warehouse: Warehouse | None,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> int:
    """估算船隊離開本站後、抵達下一個具需求之買入站點前（含該站先賣卸），船上既有貨物預計騰出的格數。"""
    stops = auto_route.stops
    n = len(stops)
    next_buy_step = 0
    for step in range(1, n):
        idx = (cur_stop_idx + step) % n
        if stop_demand_slots.get(idx, 0) > 0:
            next_buy_step = step
            break
    if next_buy_step <= 0:
        return 0

    qty_scale = fleet.cargo_hold.qty_scale
    cur_pid = stops[cur_stop_idx].port_id
    rem_hold_raw: dict[str, int] = {}
    for gid, slot in fleet.cargo_hold._slots.items():  # noqa: SLF001
        if slot.quantity.raw > 0:
            rem_hold_raw[gid] = slot.quantity.raw
    if not rem_hold_raw:
        return 0

    freed_frac = Fraction(0)
    cap_days = max(0, int(rules["market_sell_max_consumption_days"]))
    for step in range(1, next_buy_step + 1):
        idx = (cur_stop_idx + step) % n
        st = stops[idx]
        dst_pid = st.port_id
        reserved_at_stop = _compute_reserved_for_warehouse(
            auto_route, idx, fleet, world_ref, player_id, rules, cur_warehouse,
            owner_account_type,
        )
        # 先卸商棧
        for act in st.actions:
            if act.action_type is not AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
                continue
            gid = act.good_id
            avail = rem_hold_raw.get(gid, 0)
            if avail <= 0:
                continue
            wh_obj = (
                cur_warehouse
                if (dst_pid == cur_pid and cur_warehouse is not None)
                else _resolve_merchant_warehouse(world_ref, dst_pid, player_id, owner_account_type)
            )
            if wh_obj is None:
                continue
            freed = 0
            if act.mode == ACTION_MODE_FULL:
                freed = avail
            elif act.mode == ACTION_MODE_FIXED:
                freed = min(avail, act.effective_fixed_qty_raw())
            else:
                tgt_ov = act.target_stock_raw if act.target_stock_raw > 0 else (act.fill_up_to_qty_raw or 0)
                tgt_raw, _, _, _ = _compute_unload_target_raw(
                    world_ref, dst_pid, player_id, gid, tgt_ov, qty_scale, rules,
                    owner_account_type,
                )
                dst_wh_raw = wh_obj.quantity_of(gid).raw
                freed = min(avail, max(0, tgt_raw - dst_wh_raw))
            if freed > 0:
                rem_hold_raw[gid] = avail - freed
                unit_sp = resolve_good_cargo_space(
                    gid, per_good_spaces=per_good_spaces, default_space=default_good_cargo_space
                )
                freed_frac += Fraction(freed, qty_scale) * unit_sp
        # 再賣市場（嚴守迷霧：不讀未探明港真實日耗與特產屬性）
        for act in st.actions:
            if act.action_type is not AutoRouteActionType.SELL_TO_MARKET:
                continue
            gid = act.good_id
            avail_h = rem_hold_raw.get(gid, 0)
            if avail_h <= 0:
                continue
            res_raw = reserved_at_stop.get(gid, 0)
            avail = max(0, avail_h - res_raw)
            if avail <= 0:
                continue
            v = _query_known_market_view(
                world_ref, cur_pid, dst_pid, player_id, gid, qty_scale, origin_market,
                owner_account_type,
            )
            if not v.get("known", False):
                continue
            if act.mode == ACTION_MODE_AUTO and act.price_limit is None and bool(v.get("is_specialty", False)):
                continue
            freed = 0
            if act.mode == ACTION_MODE_FULL:
                freed = avail
            elif act.mode == ACTION_MODE_FIXED:
                freed = min(avail, act.effective_fixed_qty_raw())
            else:
                daily_f = Fraction(v["daily_frac"])
                if daily_f > 0:
                    cap_raw = _ceil_fraction_to_int(daily_f * Fraction(cap_days * qty_scale, 1))
                    freed = min(avail, cap_raw)
                else:
                    freed = avail
            if freed > 0:
                rem_hold_raw[gid] = avail_h - freed
                unit_sp = resolve_good_cargo_space(
                    gid, per_good_spaces=per_good_spaces, default_space=default_good_cargo_space
                )
                freed_frac += Fraction(freed, qty_scale) * unit_sp
    return _floor_fraction_to_int(freed_frac)


def _find_better_lookahead_sell_port(
    auto_route: PlayerAutoRoute,
    cur_stop_idx: int,
    good_id: str,
    market: CityMarket,
    fleet: Fleet,
    world_ref: object | None,
    player_id: str,
    rules: Mapping[str, int],
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
    owner_account_type: AccountType = AccountType.PLAYER,
) -> tuple[str, int]:
    """跨站惜售檢查：向前最多 lookahead 站掃描已知非特產賣出港，若稅後淨賣價高出門檻則回傳 (port_id, gain_pct)。"""
    stops = auto_route.stops
    n = len(stops)
    max_look = min(max(0, int(rules["sell_hold_lookahead_max_stops"])), n - 1)
    if max_look <= 0:
        return ("", 0)
    min_gain_bps = max(0, int(rules["sell_hold_for_better_port_min_gain_bps"]))
    qty_scale = fleet.cargo_hold.qty_scale
    cur_pid = stops[cur_stop_idx].port_id

    cur_view = _query_known_market_view(
        world_ref, cur_pid, cur_pid, player_id, good_id, qty_scale, market,
        owner_account_type,
    )
    if not cur_view.get("known", False):
        return ("", 0)
    cur_spot = cur_view.get("spot_price", None)
    if cur_spot is None:
        return ("", 0)
    cur_tax = Fraction(cur_view.get("tax_rate", Fraction(0)))
    cur_lt = _estimate_lighterage_unit_fee(
        world_ref, fleet, cur_pid, good_id, per_good_spaces, default_good_cargo_space
    )
    cur_net = Fraction(cur_spot) * (Fraction(1) - cur_tax) - cur_lt
    if cur_net <= 0:
        return ("", 0)

    best_pid = ""
    best_net: Fraction | None = None
    best_gain_pct = 0
    for step in range(1, max_look + 1):
        idx = (cur_stop_idx + step) % n
        st = stops[idx]
        dst_pid = st.port_id
        if dst_pid == cur_pid:
            continue
        has_sell = any(
            a.action_type is AutoRouteActionType.SELL_TO_MARKET and a.good_id == good_id
            for a in st.actions
        )
        if not has_sell:
            continue
        v = _query_known_market_view(
            world_ref, cur_pid, dst_pid, player_id, good_id, qty_scale, market,
            owner_account_type,
        )
        if not v.get("known", False):
            continue
        if bool(v.get("is_specialty", False)):
            continue
        daily_f = Fraction(v.get("daily_frac", Fraction(0)))
        if daily_f <= 0:
            continue
        dst_spot = v.get("spot_price", None)
        if dst_spot is None:
            continue
        dst_tax = Fraction(v.get("tax_rate", Fraction(0)))
        dst_lt = _estimate_lighterage_unit_fee(
            world_ref, fleet, dst_pid, good_id, per_good_spaces, default_good_cargo_space
        )
        dst_net = Fraction(dst_spot) * (Fraction(1) - dst_tax) - dst_lt
        if dst_net * Fraction(BPS_DENOMINATOR, 1) >= cur_net * Fraction(BPS_DENOMINATOR + min_gain_bps, 1):
            if best_net is None or dst_net > best_net or (dst_net == best_net and dst_pid < best_pid):
                best_net = dst_net
                best_pid = dst_pid
                best_gain_pct = _floor_fraction_to_int(
                    (dst_net - cur_net) * Fraction(PERCENT_DENOMINATOR, 1) / cur_net
                )
    return (best_pid, best_gain_pct)


def compute_auto_route_stop_plan(
    *,
    fleet: Fleet,
    auto_route: PlayerAutoRoute,
    stop_index: int,
    market: CityMarket | None,
    player_warehouse: Warehouse | None,
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
    world_ref: object | None = None,
    rules_override: Mapping[str, int] | None = None,
) -> dict[str, object]:
    """純函數計算單站各動作動態配額、每格淨利貪婪滿載、動態智慧留艙與跨站惜售（供實跑與 UI 預估共用）。"""
    rules = (
        resolve_auto_route_rules(rules_override)
        if rules_override is not None
        else _get_world_auto_route_rules(world_ref)
    )
    qty_scale = fleet.cargo_hold.qty_scale
    player_id = fleet.owner_account.entity_id
    owner_account_type = fleet.owner_account.account_type
    stops = auto_route.stops
    n = len(stops)
    stop = stops[stop_index]
    cur_pid = stop.port_id

    reserved = _compute_reserved_for_warehouse(
        auto_route, stop_index, fleet, world_ref, player_id, rules, player_warehouse,
        owner_account_type,
    )

    total_slots = _floor_fraction_to_int(fleet.total_cargo_capacity)
    rem_slots_now = _floor_fraction_to_int(
        fleet.remaining_cargo_space(
            per_good_spaces=per_good_spaces,
            default_space=default_good_cargo_space,
        )
    )
    buf_pct = max(0, min(99, int(rules["smart_hold_buffer_pct"])))
    max_reserve_pct = max(0, min(MAX_SMART_HOLD_RESERVE_PCT_CAP, int(rules["smart_hold_max_reserve_pct"])))
    margin_bps = max(0, int(rules["buy_min_profit_margin_bps"]))

    # 計算跨站各 AUTO 買／裝站點的需求與預估每格淨利
    stop_auto_goods: dict[int, list[dict[str, object]]] = {}
    stop_demand_slots: dict[int, int] = {}
    for s_i in range(n):
        st = stops[s_i]
        entries: list[dict[str, object]] = []
        sum_cells = 0
        for a_i, act in enumerate(st.actions):
            if act.mode == ACTION_MODE_AUTO and act.action_type in (
                AutoRouteActionType.BUY_FROM_MARKET,
                AutoRouteActionType.LOAD_FROM_WAREHOUSE,
            ):
                dn = _compute_downstream_auto_need_raw(
                    auto_route,
                    s_i,
                    act.good_id,
                    act.action_type,
                    cur_pid,
                    fleet,
                    world_ref,
                    player_id,
                    rules,
                    per_good_spaces,
                    default_good_cargo_space,
                    market if s_i == stop_index else None,
                    player_warehouse,
                    owner_account_type,
                )
                need_raw = int(dn["need_raw"])
                ws_gap_raw = int(dn["ws_gap_raw"])
                if s_i == stop_index:
                    in_hold = fleet.cargo_hold.quantity_of(act.good_id).raw
                    need_raw = max(0, need_raw - in_hold)
                    ws_gap_raw = max(0, ws_gap_raw - in_hold)
                unit_sp = resolve_good_cargo_space(
                    act.good_id,
                    per_good_spaces=per_good_spaces,
                    default_space=default_good_cargo_space,
                )
                cells = (
                    _ceil_fraction_to_int(Fraction(need_raw, qty_scale) * unit_sp)
                    if need_raw > 0
                    else 0
                )
                ws_gap_cells = (
                    _ceil_fraction_to_int(Fraction(ws_gap_raw, qty_scale) * unit_sp)
                    if ws_gap_raw > 0
                    else 0
                )
                entries.append({
                    "a_i": a_i,
                    "act": act,
                    "good_id": act.good_id,
                    "unit_sp": unit_sp,
                    "need_raw": need_raw,
                    "cells": cells,
                    "wh_part_raw": int(dn["wh_part_raw"]),
                    "ws_gap_raw": ws_gap_raw,
                    "ws_gap_cells": ws_gap_cells,
                    "tier": str(dn["tier"]),
                    "summary": str(dn["summary"]),
                    "best_net_sell": dn["best_net_sell"],
                    "best_target_port_id": str(dn["best_target_port_id"]),
                    "best_target_obs_tick": int(dn["best_target_obs_tick"]),
                    "unit_slot_profit": dn["unit_slot_profit"],
                    "src_tax_rate": Fraction(dn["src_tax_rate"]),
                    "is_profitable": bool(dn["is_profitable"]),
                })
                sum_cells += cells
        if entries:
            stop_auto_goods[s_i] = entries
            stop_demand_slots[s_i] = sum_cells

    other_auto_stops = [s_i for s_i in stop_auto_goods if s_i != stop_index and stop_demand_slots.get(s_i, 0) > 0]
    use_smart_hold = bool(auto_route.smart_hold_reserve) and len(other_auto_stops) >= 1
    usable_slots = (total_slots * (PERCENT_DENOMINATOR - buf_pct)) // PERCENT_DENOMINATOR
    held_over_slots = max(0, total_slots - rem_slots_now)

    cur_stop_auto_slot_cap = rem_slots_now
    other_hold_share_pct = 0
    expected_freed_slots = 0
    effective_reserve_slots = 0
    if use_smart_hold and stop_index in stop_auto_goods:
        max_reserve_cap = (usable_slots * max_reserve_pct) // PERCENT_DENOMINATOR
        downstream_need_slots = sum(stop_demand_slots.get(s_i, 0) for s_i in other_auto_stops)
        expected_freed_slots = _compute_expected_freed_slots(
            auto_route,
            stop_index,
            stop_demand_slots,
            fleet,
            world_ref,
            player_id,
            rules,
            per_good_spaces,
            default_good_cargo_space,
            market,
            player_warehouse,
            owner_account_type,
        )
        effective_reserve_slots = max(0, min(downstream_need_slots, max_reserve_cap) - expected_freed_slots)
        cur_stop_auto_slot_cap = min(
            rem_slots_now, max(0, usable_slots - held_over_slots - effective_reserve_slots)
        )
        if total_slots > 0:
            other_slots = max(0, total_slots - cur_stop_auto_slot_cap)
            other_hold_share_pct = min(
                PERCENT_DENOMINATOR,
                (other_slots * PERCENT_DENOMINATOR) // total_slots,
            )

    # 站內 AUTO 買入／裝船：三級確定性排序貪婪吃滿本站可用艙容配額
    def _entry_sort_key(e: dict[str, object]) -> tuple[int, Fraction, str, int]:
        gid_e = str(e["good_id"])
        ai_e = int(e["a_i"])
        ws_c = int(e["ws_gap_cells"])
        if ws_c > 0:
            return (0, Fraction(-ws_c, 1), gid_e, ai_e)
        if bool(e["is_profitable"]) and e["unit_slot_profit"] is not None:
            return (1, -Fraction(e["unit_slot_profit"]), gid_e, ai_e)
        if int(e["wh_part_raw"]) > 0 and int(e["need_raw"]) > 0:
            return (2, Fraction(-int(e["cells"]), 1), gid_e, ai_e)
        if str(e["tier"]) == "fog" and int(e["need_raw"]) > 0:
            return (3, Fraction(0), gid_e, ai_e)
        return (9, Fraction(0), gid_e, ai_e)

    slot_budget_by_action: dict[int, int] = {}
    greedy_est_by_action: dict[int, int] = {}
    greedy_px_by_action: dict[int, Fraction | None] = {}
    greedy_tier_by_action: dict[int, int] = {}
    greedy_buy_order: list[int] = []
    cur_auto_lookup: dict[int, dict[str, object]] = {}

    if stop_index in stop_auto_goods:
        cur_entries = stop_auto_goods[stop_index]
        for e in cur_entries:
            cur_auto_lookup[int(e["a_i"])] = e
        sorted_entries = sorted(cur_entries, key=_entry_sort_key)
        rem_budget_frac = Fraction(max(0, cur_stop_auto_slot_cap), 1)
        sim_loaded_by_good: dict[str, int] = {}

        for e in sorted_entries:
            a_i = int(e["a_i"])
            act = e["act"]
            gid = str(e["good_id"])
            unit_sp = Fraction(e["unit_sp"])
            prio_tier = _entry_sort_key(e)[0]
            greedy_tier_by_action[a_i] = prio_tier
            greedy_buy_order.append(a_i)
            est_e = 0
            px_e: Fraction | None = act.price_limit

            if prio_tier < 9 and rem_budget_frac > 0 and unit_sp > 0:
                slot_cap_raw = _floor_fraction_to_int(
                    (rem_budget_frac / unit_sp) * Fraction(qty_scale, 1)
                )
                need_e = int(e["need_raw"])
                if act.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE:
                    if player_warehouse is not None:
                        wh_raw_e = player_warehouse.quantity_of(gid).raw
                        ws_daily_e = _workshop_daily_need_raw(
                            world_ref, cur_pid, player_id, gid, owner_account_type
                        )
                        eff_days_e = act.safety_days if act.safety_days > 0 else int(rules["workshop_keep_safety_days"])
                        ws_keep_e = _ceil_fraction_to_int(ws_daily_e * Fraction(eff_days_e, 1)) if ws_daily_e > 0 else 0
                        keeper_lf_e = _keeper_lock_floor_raw(world_ref, cur_pid, gid, owner_account_type)
                        kf_e = max(act.keep_floor_qty_raw or 0, ws_keep_e, keeper_lf_e)
                        avail_e = max(0, wh_raw_e - kf_e)
                        est_e = min(avail_e, need_e, slot_cap_raw)
                        if est_e > 0:
                            sim_loaded_by_good[gid] = sim_loaded_by_good.get(gid, 0) + est_e
                elif act.action_type is AutoRouteActionType.BUY_FROM_MARKET:
                    need_rem = max(0, need_e - sim_loaded_by_good.get(gid, 0))
                    if act.price_limit is None and market is not None:
                        px_e = _auto_price_ceiling_for_buy(
                            market,
                            gid,
                            e["best_net_sell"],
                            margin_bps,
                            Fraction(e["src_tax_rate"]),
                        )
                    est_e = min(need_rem, slot_cap_raw)
                    if market is not None:
                        est_e = min(est_e, market.max_buyable_quantity(gid).raw)
                        if px_e is not None and est_e > 0:
                            est_e = max_buy_qty_within_price_limit(
                                market=market,
                                good_id=gid,
                                max_marginal_price=px_e,
                                max_qty=Quantity(raw=est_e, scale=qty_scale),
                            ).raw
            if est_e > 0:
                used_frac = Fraction(est_e, qty_scale) * unit_sp
                rem_budget_frac = max(Fraction(0), rem_budget_frac - used_frac)
                slot_budget_by_action[a_i] = _ceil_fraction_to_int(used_frac)
            else:
                slot_budget_by_action[a_i] = 0
            greedy_est_by_action[a_i] = max(0, est_e)
            greedy_px_by_action[a_i] = px_e

    action_plans: list[dict[str, object]] = []
    for a_i, act in enumerate(stop.actions):
        gid = act.good_id
        unit_sp = resolve_good_cargo_space(
            gid,
            per_good_spaces=per_good_spaces,
            default_space=default_good_cargo_space,
        )
        in_hold_raw = fleet.cargo_hold.quantity_of(gid).raw
        wh_raw = _get_player_warehouse_qty_raw(
            world_ref, cur_pid, player_id, gid, player_warehouse, cur_pid, owner_account_type
        )
        mode = act.mode
        est_raw = 0
        keep_floor_raw = act.keep_floor_qty_raw or 0
        target_raw = 0
        sell_max_raw: int | None = None
        auto_px_limit: Fraction | None = act.price_limit
        tier_s = "live"
        reason_zh = ""
        target_port_id = ""
        target_obs_tick = 0
        unit_slot_profit: Fraction | None = None
        hold_for_port_id = ""
        hold_gain_pct = 0
        prio_tier_out = 9

        if act.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
            if player_warehouse is None:
                est_raw = 0
                reason_zh = "本港未設商棧"
            elif mode == ACTION_MODE_FULL:
                est_raw = in_hold_raw
                reason_zh = f"全卸船上現貨 {(in_hold_raw + qty_scale - 1) // qty_scale} 件"
            elif mode == ACTION_MODE_FIXED:
                est_raw = min(in_hold_raw, act.effective_fixed_qty_raw())
                reason_zh = f"定量卸入商棧 {act.effective_fixed_qty_raw() // qty_scale} 件"
            else:
                tgt_override = (
                    act.target_stock_raw
                    if act.target_stock_raw > 0
                    else (act.fill_up_to_qty_raw or 0)
                )
                target_raw, has_ws, _, build_short_raw = _compute_unload_target_raw(
                    world_ref, cur_pid, player_id, gid, tgt_override, qty_scale, rules,
                    owner_account_type,
                )
                gap = max(0, target_raw - wh_raw)
                est_raw = min(in_hold_raw, gap)
                tgt_u = (target_raw + qty_scale - 1) // qty_scale
                wh_u = wh_raw // qty_scale
                if has_ws and build_short_raw > 0:
                    days = int(rules["workshop_unload_target_days"])
                    reason_zh = f"補足本港工坊 {days} 日原料與在建工地／造船缺料（目標 {tgt_u} 件，現存 {wh_u} 件）"
                elif has_ws:
                    days = int(rules["workshop_unload_target_days"])
                    reason_zh = f"補足本港工坊 {days} 日原料水位（目標 {tgt_u} 件，現存 {wh_u} 件）"
                elif build_short_raw > 0:
                    reason_zh = f"補足本港在建工地／造船缺料（目標 {tgt_u} 件，現存 {wh_u} 件）"
                else:
                    reason_zh = f"補足本港轉運商棧水位（目標 {tgt_u} 件，現存 {wh_u} 件）"

        elif act.action_type is AutoRouteActionType.SELL_TO_MARKET:
            res_raw = reserved.get(gid, 0)
            avail_sell = max(0, in_hold_raw - res_raw)
            if mode == ACTION_MODE_FULL:
                est_raw = avail_sell
                reason_zh = f"全賣可售量（保留下游棧房 {res_raw // qty_scale} 件）" if res_raw > 0 else "全賣船上可售貨量"
            elif mode == ACTION_MODE_FIXED:
                est_raw = min(avail_sell, act.effective_fixed_qty_raw())
                reason_zh = f"定量賣出 {act.effective_fixed_qty_raw() // qty_scale} 件"
            else:
                if market is not None and market.is_specialty(gid) and act.price_limit is None:
                    est_raw = 0
                    sell_max_raw = 0
                    reason_zh = "本港特產不倒賣（避免原產地虧稅）"
                else:
                    # G21 跨站惜售檢查（僅 AUTO 且未手填 price_limit，嚴守三級迷霧）
                    if market is not None and act.price_limit is None and avail_sell > 0:
                        h_pid, h_pct = _find_better_lookahead_sell_port(
                            auto_route,
                            stop_index,
                            gid,
                            market,
                            fleet,
                            world_ref,
                            player_id,
                            rules,
                            per_good_spaces,
                            default_good_cargo_space,
                            owner_account_type,
                        )
                        if h_pid:
                            hold_for_port_id = h_pid
                            hold_gain_pct = h_pct
                            est_raw = 0
                            sell_max_raw = 0
                            reason_zh = f"本港暫緩出售，留待 {h_pid} 高價變現（預估多賺 {h_pct}%）"
                    if not hold_for_port_id:
                        if market is not None:
                            if act.protect_cost_basis:
                                auto_px_limit = _compute_cost_basis_sell_floor(
                                    fleet=fleet,
                                    market=market,
                                    good_id=gid,
                                    min_margin_bps=act.min_margin_bps,
                                    base_price_limit=act.price_limit,
                                )
                            else:
                                auto_px_limit = act.price_limit
                            if act.price_limit is None:
                                daily_f = market.pricing_reference_rate.consumption_of(gid)
                                if daily_f > 0:
                                    cap_days = max(0, int(rules["market_sell_max_consumption_days"]))
                                    sell_max_raw = _ceil_fraction_to_int(
                                        daily_f * Fraction(cap_days * qty_scale, 1)
                                    )
                        cap_s = avail_sell if sell_max_raw is None else min(avail_sell, sell_max_raw)
                        if market is not None and auto_px_limit is not None and cap_s > 0:
                            est_raw = max_sell_qty_within_price_limit(
                                market=market,
                                good_id=gid,
                                min_marginal_price=auto_px_limit,
                                max_qty=Quantity(raw=cap_s, scale=qty_scale),
                            ).raw
                        else:
                            est_raw = cap_s
                        if res_raw > 0:
                            reason_zh = f"保留下游自家工坊原料 {res_raw // qty_scale} 件後動態拋售"
                        elif act.protect_cost_basis:
                            reason_zh = "依保本底線與市場吸收上限動態賣出"
                        else:
                            reason_zh = "依市價與市場吸收上限動態賣出（允許止損出清）"

        elif act.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE:
            ws_daily = _workshop_daily_need_raw(
                world_ref, cur_pid, player_id, gid, owner_account_type
            )
            eff_days = act.safety_days if act.safety_days > 0 else int(rules["workshop_keep_safety_days"])
            ws_keep = _ceil_fraction_to_int(ws_daily * Fraction(eff_days, 1)) if ws_daily > 0 else 0
            keeper_lf = _keeper_lock_floor_raw(world_ref, cur_pid, gid, owner_account_type)
            keep_floor_raw = max(keep_floor_raw, ws_keep, keeper_lf)
            avail_load = max(0, wh_raw - keep_floor_raw)
            if player_warehouse is None:
                est_raw = 0
                reason_zh = "本港未設商棧"
            elif mode == ACTION_MODE_FULL:
                max_sp_raw = _floor_fraction_to_int(
                    (Fraction(rem_slots_now, 1) / unit_sp) * Fraction(qty_scale, 1)
                )
                est_raw = min(avail_load, max_sp_raw)
                reason_zh = f"保留工坊 {eff_days} 日底倉後裝滿剩餘艙容" if ws_keep > 0 else "裝滿剩餘艙容"
            elif mode == ACTION_MODE_FIXED:
                max_sp_raw = _floor_fraction_to_int(
                    (Fraction(rem_slots_now, 1) / unit_sp) * Fraction(qty_scale, 1)
                )
                est_raw = min(avail_load, max_sp_raw, act.effective_fixed_qty_raw())
                reason_zh = f"定量自商棧裝船 {act.effective_fixed_qty_raw() // qty_scale} 件"
            else:
                lu = cur_auto_lookup.get(a_i, {})
                tier_s = str(lu.get("tier", "live"))
                sum_zh = str(lu.get("summary", ""))
                target_port_id = str(lu.get("best_target_port_id", ""))
                target_obs_tick = int(lu.get("best_target_obs_tick", 0))
                unit_slot_profit = lu.get("unit_slot_profit", None)
                prio_tier_out = greedy_tier_by_action.get(a_i, 9)
                est_raw = greedy_est_by_action.get(a_i, 0)
                if use_smart_hold:
                    reason_zh = f"{sum_zh}，智慧留艙為後續站點預留 {other_hold_share_pct}% 艙位"
                else:
                    reason_zh = f"{sum_zh}（保留工坊底倉 {keep_floor_raw // qty_scale} 件）" if ws_keep > 0 else sum_zh

        elif act.action_type is AutoRouteActionType.BUY_FROM_MARKET:
            if mode == ACTION_MODE_FULL:
                max_sp_raw = _floor_fraction_to_int(
                    (Fraction(rem_slots_now, 1) / unit_sp) * Fraction(qty_scale, 1)
                )
                stock_raw = market.max_buyable_quantity(gid).raw if market is not None else max_sp_raw
                est_raw = min(max_sp_raw, stock_raw)
                reason_zh = "裝滿剩餘艙容（可能佔滿後續站點艙位）" if other_auto_stops else "裝滿剩餘艙容"
            elif mode == ACTION_MODE_FIXED:
                max_sp_raw = _floor_fraction_to_int(
                    (Fraction(rem_slots_now, 1) / unit_sp) * Fraction(qty_scale, 1)
                )
                stock_raw = market.max_buyable_quantity(gid).raw if market is not None else act.effective_fixed_qty_raw()
                est_raw = min(max_sp_raw, stock_raw, act.effective_fixed_qty_raw())
                reason_zh = f"定量買入 {act.effective_fixed_qty_raw() // qty_scale} 件"
            else:
                bu = cur_auto_lookup.get(a_i, {})
                tier_s = str(bu.get("tier", "live"))
                sum_zh = str(bu.get("summary", ""))
                target_port_id = str(bu.get("best_target_port_id", ""))
                target_obs_tick = int(bu.get("best_target_obs_tick", 0))
                unit_slot_profit = bu.get("unit_slot_profit", None)
                prio_tier_out = greedy_tier_by_action.get(a_i, 9)
                est_raw = greedy_est_by_action.get(a_i, 0)
                if act.price_limit is None:
                    auto_px_limit = greedy_px_by_action.get(a_i, None)
                if use_smart_hold:
                    reason_zh = f"{sum_zh}，智慧留艙為後續站點預留 {other_hold_share_pct}% 艙位"
                else:
                    reason_zh = sum_zh

        est_units = est_raw // qty_scale if est_raw >= 0 else 0
        est_slots = _ceil_fraction_to_int(Fraction(est_raw, qty_scale) * unit_sp) if est_raw > 0 else 0
        action_plans.append(
            {
                "action_index": a_i,
                "action_type": act.action_type.value,
                "good_id": gid,
                "mode": mode,
                "est_qty_raw": est_raw,
                "est_qty_units": est_units,
                "est_slots": est_slots,
                "slot_budget_cells": slot_budget_by_action.get(a_i, rem_slots_now),
                "keep_floor_raw": keep_floor_raw,
                "target_stock_raw": target_raw,
                "sell_max_raw": sell_max_raw,
                "auto_price_limit": auto_px_limit,
                "fog_tier": tier_s,
                "reason_zh": reason_zh,
                "target_port_id": target_port_id,
                "target_obs_tick": target_obs_tick,
                "unit_slot_profit": unit_slot_profit,
                "hold_for_port_id": hold_for_port_id,
                "hold_gain_pct": hold_gain_pct,
                "priority_tier": prio_tier_out,
            }
        )

    return {
        "reserved_for_warehouse": reserved,
        "total_slots": total_slots,
        "usable_slots": usable_slots,
        "cur_stop_auto_slot_cap": cur_stop_auto_slot_cap,
        "other_hold_share_pct": other_hold_share_pct,
        "smart_hold_active": use_smart_hold,
        "effective_reserve_slots": effective_reserve_slots,
        "expected_freed_slots": expected_freed_slots,
        "greedy_buy_order": greedy_buy_order,
        "action_plans": action_plans,
    }


def execute_player_auto_route_at_port(
    *,
    fleet: Fleet,
    auto_route: PlayerAutoRoute,
    market: CityMarket,
    player_warehouse: Warehouse | None,
    ledger: Ledger,
    round_index: int,
    current_tick: int,
    port_min_stay_ticks: int,
    per_good_spaces: Mapping[str, Fraction] | None,
    default_good_cargo_space: Fraction,
    sell_unified: Callable[[Fleet, str, Quantity, Fraction | None], tuple[Quantity, Money]] | None = None,
    hull_repair_manager: HullRepairManager | None = None,
    phase_timings: dict[str, float] | None = None,
    world_ref: object | None = None,
    tavern_manager: object | None = None,
    zero_stay_if_no_cargo: bool = False,
) -> tuple[tuple[AutoRouteActionRecord, ...], str | None]:
    """為停港玩家船隊執行自動循環航線當站動作（五步靠港流水線），並於滿足停泊與出塢時數後回傳下一站港 ID。"""
    if fleet.owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
        raise FleetOwnershipError(
            f"MerchantAutoRoute only supports PLAYER or TRADER fleets, got {fleet.owner_account}"
        )
    if not auto_route.enabled:
        return ((), None)
    if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
        return ((), None)

    port_id = fleet.current_port_id
    if market.city_id != port_id:
        raise ValueError(
            f"Market city_id {market.city_id!r} != fleet port_id {port_id!r}"
        )

    l4b_active = hull_repair_manager is not None and hull_repair_manager.enabled
    stage4_active = auto_route.has_stage4_features
    if l4b_active and fleet.is_repairing(current_tick):
        if phase_timings is not None:
            t_hr = time.perf_counter()
            phase_timings["tick_hull_wear_and_repair"] = (
                phase_timings.get("tick_hull_wear_and_repair", 0.0)
                + (time.perf_counter() - t_hr)
            )
        return ((), None)

    target_port = auto_route.current_target_port_id

    reserve_floor_raw = max(0, auto_route.account_cash_reserve_floor_raw)

    def _run_crew_refill() -> None:
        if tavern_manager is None or world_ref is None:
            return
        if not bool(getattr(tavern_manager, "enabled", False)):
            return
        mode = auto_route.crew_refill_mode
        if mode == CREW_REFILL_MIN and fleet.total_crew < fleet.total_min_crew:
            need = fleet.total_min_crew - fleet.total_crew
            getattr(tavern_manager, "recruit_sailors")(
                world_ref,
                fleet.fleet_id,
                need,
                round_index=round_index,
                cash_reserve_floor_raw=0,
            )
        elif mode == CREW_REFILL_MAX:
            if fleet.total_crew < fleet.total_min_crew:
                need_min = fleet.total_min_crew - fleet.total_crew
                getattr(tavern_manager, "recruit_sailors")(
                    world_ref,
                    fleet.fleet_id,
                    need_min,
                    round_index=round_index,
                    cash_reserve_floor_raw=0,
                )
            if fleet.total_crew < fleet.total_max_crew:
                need_extra = fleet.total_max_crew - fleet.total_crew
                getattr(tavern_manager, "recruit_sailors")(
                    world_ref,
                    fleet.fleet_id,
                    need_extra,
                    round_index=round_index,
                    cash_reserve_floor_raw=reserve_floor_raw,
                )

    # 若船隊停靠在非目標站（例如剛切回自動航線），先檢查是否須強制出紅線、缺員自動補員或滿足停泊／出塢時間
    if port_id != target_port:
        if l4b_active and hull_repair_manager is not None:
            hull_cfg = hull_repair_manager.config
            check_thresh = (
                max(
                    hull_cfg.red_zone_mandatory_ratio,
                    hull_cfg.routine_repair_threshold_ratio
                    if auto_route.auto_repair_threshold_ratio is None
                    else auto_route.auto_repair_threshold_ratio,
                )
                if auto_route.auto_repair_enabled
                else hull_cfg.red_zone_mandatory_ratio
            )
            if fleet.min_hull_ratio <= check_thresh:
                t_hr = time.perf_counter()
                acct_hr_before = (
                    phase_timings.get("accounting_pnl_aggregation", 0.0)
                    if phase_timings is not None
                    else 0.0
                )
                hull_repair_manager.try_auto_repair_fleet(
                    fleet,
                    port_id,
                    ledger=ledger,
                    round_index=round_index,
                    current_tick=current_tick,
                    port_min_stay_ticks=port_min_stay_ticks,
                    allow_negative_buy=False,
                    mandatory_only=not auto_route.auto_repair_enabled,
                    routine_threshold_override=auto_route.auto_repair_threshold_ratio,
                    routine_target_override=auto_route.auto_repair_target_ratio,
                )
                if phase_timings is not None:
                    acct_hr_delta = max(
                        0.0,
                        phase_timings.get("accounting_pnl_aggregation", 0.0)
                        - acct_hr_before,
                    )
                    phase_timings["tick_hull_wear_and_repair"] = phase_timings.get(
                        "tick_hull_wear_and_repair", 0.0
                    ) + max(0.0, (time.perf_counter() - t_hr) - acct_hr_delta)
            if fleet.is_repairing(current_tick) or (
                fleet.min_hull_ratio
                <= hull_cfg.red_zone_mandatory_ratio
            ):
                if stage4_active and not fleet.is_repairing(current_tick):
                    auto_route.pause_with_alert(
                        PAUSE_REASON_STUCK_HULL, port_id, current_tick, round_index
                    )
                return ((), None)
        if not fleet.has_min_crew_to_depart:
            _run_crew_refill()
            if stage4_active and not fleet.has_min_crew_to_depart:
                auto_route.pause_with_alert(
                    PAUSE_REASON_STUCK_CREW, port_id, current_tick, round_index
                )
                return ((), None)
        if current_tick >= fleet.earliest_departure_tick(
            port_min_stay_ticks, zero_stay_if_no_cargo=zero_stay_if_no_cargo
        ):
            nt_records: list[AutoRouteActionRecord] = []
            _liquidate_overdue_trader_liner_cargo(
                fleet=fleet,
                auto_route=auto_route,
                market=market,
                player_warehouse=player_warehouse,
                port_id=port_id,
                target_port=target_port,
                round_index=round_index,
                current_tick=current_tick,
                sell_unified=sell_unified,
                hull_repair_manager=hull_repair_manager,
                world_ref=world_ref,
                sold_goods_this_call=set(),
                records=nt_records,
            )
            return (tuple(nt_records), target_port)
        return ((), None)

    qty_scale = fleet.cargo_hold.qty_scale
    money_scale = fleet.cargo_hold.money_scale
    zero_qty = Quantity.zero(qty_scale)
    zero_money = Money.zero(money_scale)
    records: list[AutoRouteActionRecord] = []
    sold_goods_this_call: set[str] = set()

    def _run_action(
        action: AutoRouteAction,
        plan: Mapping[str, object] | None = None,
        reserved_for_wh: Mapping[str, int] | None = None,
        loaded_from_wh: dict[str, int] | None = None,
    ) -> None:
        eff_mode = action.mode
        if action.action_type is AutoRouteActionType.BUY_FROM_MARKET:
            if action.good_id in sold_goods_this_call:
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=zero_qty,
                        net_cash_delta=zero_money,
                    )
                )
                return
            max_space_raw = _max_loadable_units_raw(
                fleet=fleet,
                good_id=action.good_id,
                per_good_spaces=per_good_spaces,
                default_good_cargo_space=default_good_cargo_space,
            )
            stock_raw = market.max_buyable_quantity(action.good_id).raw
            eff_price_limit = action.price_limit
            if eff_mode == ACTION_MODE_AUTO and plan is not None:
                desired_raw = int(plan.get("est_qty_raw", 0))
                if loaded_from_wh is not None:
                    already = loaded_from_wh.get(action.good_id, 0)
                    desired_raw = max(0, desired_raw - already)
                px_v = plan.get("auto_price_limit", None)
                if eff_price_limit is None and isinstance(px_v, Fraction):
                    eff_price_limit = px_v
            elif eff_mode == ACTION_MODE_FIXED:
                desired_raw = action.effective_fixed_qty_raw()
            elif eff_mode == ACTION_MODE_FULL:
                desired_raw = stock_raw
            else:
                desired_raw = (
                    stock_raw if action.quantity is None else action.quantity.raw
                )
            cap_raw = min(max_space_raw, stock_raw, desired_raw)
            cap_qty = Quantity(raw=max(0, cap_raw), scale=qty_scale)

            if cap_qty.raw > 0 and eff_price_limit is not None:
                cap_qty = max_buy_qty_within_price_limit(
                    market=market,
                    good_id=action.good_id,
                    max_marginal_price=eff_price_limit,
                    max_qty=cap_qty,
                )
            if cap_qty.raw > 0:
                bal_raw = ledger.balance_of(fleet.owner_account).raw
                usable_raw = max(0, bal_raw - reserve_floor_raw)
                cap_qty = max_affordable_buy_qty(
                    market=market,
                    good_id=action.good_id,
                    max_qty=cap_qty,
                    available_balance=Money(raw=usable_raw, scale=money_scale),
                )

            whole_buy_raw = (cap_qty.raw // qty_scale) * qty_scale
            cap_qty = Quantity(raw=whole_buy_raw, scale=qty_scale)
            if cap_qty.raw > 0:
                rcpt = fleet_buy_from_market(
                    fleet=fleet,
                    market=market,
                    round_index=round_index,
                    current_tick=current_tick,
                    good_id=action.good_id,
                    quantity=cap_qty,
                    per_good_spaces=per_good_spaces,
                    default_good_cargo_space=default_good_cargo_space,
                )
                auto_route.record_loop_trade_qty(cap_qty.raw)
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=cap_qty,
                        net_cash_delta=rcpt.quote.counterparty_net_cash_delta,
                    )
                )
            else:
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=zero_qty,
                        net_cash_delta=zero_money,
                    )
                )

        elif action.action_type is AutoRouteActionType.SELL_TO_MARKET:
            in_hold = fleet.cargo_hold.quantity_of(action.good_id)
            res_raw = reserved_for_wh.get(action.good_id, 0) if reserved_for_wh is not None else 0
            avail_sell_raw = max(0, in_hold.raw - res_raw) if eff_mode != ACTION_MODE_LEGACY else in_hold.raw
            stop_loss_on = auto_route.stop_loss_active
            if (
                stop_loss_on
                and auto_route.stalled_loops_action == STALLED_ACTION_UNLOAD_TO_WAREHOUSE
                and player_warehouse is not None
                and avail_sell_raw > 0
            ):
                sl_unload_raw = (
                    (avail_sell_raw // qty_scale) * qty_scale
                    if avail_sell_raw >= qty_scale
                    else avail_sell_raw
                )
                if sl_unload_raw > 0:
                    transfer_fleet_to_warehouse(
                        fleet=fleet,
                        warehouse=player_warehouse,
                        good_id=action.good_id,
                        quantity=Quantity(raw=sl_unload_raw, scale=qty_scale),
                    )
                    auto_route.record_loop_trade_qty(sl_unload_raw)
                    auto_route.clear_stop_loss_after_unload()
                    records.append(
                        AutoRouteActionRecord(
                            stop_port_id=port_id,
                            action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                            good_id=action.good_id,
                            executed_qty=Quantity(raw=sl_unload_raw, scale=qty_scale),
                            net_cash_delta=zero_money,
                        )
                    )
                    return
            eff_price_limit = None if stop_loss_on else action.price_limit
            if eff_mode == ACTION_MODE_AUTO:
                if market.is_specialty(action.good_id) and action.price_limit is None and not stop_loss_on:
                    desired_raw = 0
                else:
                    sell_max_v = plan.get("sell_max_raw", None) if plan is not None else None
                    desired_raw = (
                        avail_sell_raw
                        if (stop_loss_on or sell_max_v is None)
                        else min(avail_sell_raw, int(sell_max_v))
                    )
                    if desired_raw > 0 and (not stop_loss_on) and action.protect_cost_basis:
                        eff_price_limit = _compute_cost_basis_sell_floor(
                            fleet=fleet,
                            market=market,
                            good_id=action.good_id,
                            min_margin_bps=action.min_margin_bps,
                            base_price_limit=action.price_limit,
                        )
            elif eff_mode == ACTION_MODE_FIXED:
                desired_raw = (
                    avail_sell_raw
                    if stop_loss_on
                    else min(avail_sell_raw, action.effective_fixed_qty_raw())
                )
            elif eff_mode == ACTION_MODE_FULL:
                desired_raw = avail_sell_raw
            else:
                desired_raw = (
                    avail_sell_raw
                    if stop_loss_on
                    else (in_hold.raw if action.quantity is None else action.quantity.raw)
                )
            cap_qty = Quantity(raw=min(avail_sell_raw, desired_raw), scale=qty_scale)
            if (
                eff_mode != ACTION_MODE_AUTO
                and (not stop_loss_on)
                and action.protect_cost_basis
                and cap_qty.raw > 0
            ):
                eff_price_limit = _compute_cost_basis_sell_floor(
                    fleet=fleet,
                    market=market,
                    good_id=action.good_id,
                    min_margin_bps=action.min_margin_bps,
                    base_price_limit=action.price_limit,
                )
            if sell_unified is not None and cap_qty.raw > 0:
                exec_qty, net_delta = sell_unified(
                    fleet, action.good_id, cap_qty, eff_price_limit
                )
                if exec_qty.raw > 0:
                    sold_goods_this_call.add(action.good_id)
                    auto_route.record_loop_sell_qty(exec_qty.raw)
                auto_route.record_loop_trade_qty(exec_qty.raw)
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=exec_qty,
                        net_cash_delta=net_delta,
                    )
                )
            else:
                if cap_qty.raw > 0 and eff_price_limit is not None:
                    cap_qty = max_sell_qty_within_price_limit(
                        market=market,
                        good_id=action.good_id,
                        min_marginal_price=eff_price_limit,
                        max_qty=cap_qty,
                    )
                if cap_qty.raw > 0 and cap_qty.raw < in_hold.raw:
                    cap_qty = Quantity(raw=(cap_qty.raw // qty_scale) * qty_scale, scale=qty_scale)
                if cap_qty.raw > 0:
                    rcpt = fleet_sell_to_market(
                        fleet=fleet,
                        market=market,
                        round_index=round_index,
                        good_id=action.good_id,
                        quantity=cap_qty,
                    )
                    sold_goods_this_call.add(action.good_id)
                    auto_route.record_loop_trade_qty(cap_qty.raw)
                    auto_route.record_loop_sell_qty(cap_qty.raw)
                    records.append(
                        AutoRouteActionRecord(
                            stop_port_id=port_id,
                            action_type=action.action_type,
                            good_id=action.good_id,
                            executed_qty=cap_qty,
                            net_cash_delta=rcpt.quote.counterparty_net_cash_delta,
                        )
                    )
                else:
                    records.append(
                        AutoRouteActionRecord(
                            stop_port_id=port_id,
                            action_type=action.action_type,
                            good_id=action.good_id,
                            executed_qty=zero_qty,
                            net_cash_delta=zero_money,
                        )
                    )

        elif action.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE:
            if player_warehouse is None:
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=zero_qty,
                        net_cash_delta=zero_money,
                    )
                )
                return
            wh_avail = player_warehouse.quantity_of(action.good_id).raw
            keeper_lf_exec = _keeper_lock_floor_raw(
                world_ref, port_id, action.good_id, fleet.owner_account.account_type
            )
            if eff_mode != ACTION_MODE_LEGACY and plan is not None:
                kf_raw = max(int(plan.get("keep_floor_raw", 0)), keeper_lf_exec)
                wh_avail = max(0, wh_avail - kf_raw)
            else:
                base_kf = action.keep_floor_qty_raw if action.keep_floor_qty_raw is not None else 0
                kf_raw = max(base_kf, keeper_lf_exec)
                wh_avail = max(0, wh_avail - kf_raw)
            max_space_raw = _max_loadable_units_raw(
                fleet=fleet,
                good_id=action.good_id,
                per_good_spaces=per_good_spaces,
                default_good_cargo_space=default_good_cargo_space,
            )
            if eff_mode == ACTION_MODE_AUTO and plan is not None:
                desired_raw = int(plan.get("est_qty_raw", 0))
            elif eff_mode == ACTION_MODE_FIXED:
                desired_raw = action.effective_fixed_qty_raw()
            elif eff_mode == ACTION_MODE_FULL:
                desired_raw = wh_avail
            else:
                desired_raw = (
                    wh_avail if action.quantity is None else action.quantity.raw
                )
            load_raw = (min(wh_avail, max_space_raw, desired_raw) // qty_scale) * qty_scale
            if load_raw > 0:
                load_qty = Quantity(raw=load_raw, scale=qty_scale)
                transfer_warehouse_to_fleet(
                    fleet=fleet,
                    warehouse=player_warehouse,
                    current_tick=current_tick,
                    good_id=action.good_id,
                    quantity=load_qty,
                    per_good_spaces=per_good_spaces,
                    default_good_cargo_space=default_good_cargo_space,
                )
                if loaded_from_wh is not None:
                    loaded_from_wh[action.good_id] = (
                        loaded_from_wh.get(action.good_id, 0) + load_qty.raw
                    )
                auto_route.record_loop_trade_qty(load_qty.raw)
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=load_qty,
                        net_cash_delta=zero_money,
                    )
                )
            else:
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=zero_qty,
                        net_cash_delta=zero_money,
                    )
                )

        elif action.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
            if player_warehouse is None:
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=zero_qty,
                        net_cash_delta=zero_money,
                    )
                )
                return
            in_hold_raw = fleet.cargo_hold.quantity_of(action.good_id).raw
            if eff_mode == ACTION_MODE_AUTO and plan is not None:
                desired_raw = int(plan.get("est_qty_raw", 0))
            elif eff_mode == ACTION_MODE_FIXED:
                desired_raw = action.effective_fixed_qty_raw()
            elif eff_mode == ACTION_MODE_FULL:
                desired_raw = in_hold_raw
            elif action.fill_up_to_qty_raw is not None:
                wh_now = player_warehouse.quantity_of(action.good_id).raw
                need_fill = max(0, action.fill_up_to_qty_raw - wh_now)
                desired_raw = (
                    need_fill if action.quantity is None else min(need_fill, action.quantity.raw)
                )
            else:
                desired_raw = (
                    in_hold_raw if action.quantity is None else action.quantity.raw
                )
            unload_raw = min(in_hold_raw, desired_raw)
            if unload_raw > 0 and unload_raw < in_hold_raw:
                unload_raw = (unload_raw // qty_scale) * qty_scale
            if unload_raw > 0:
                unload_qty = Quantity(raw=unload_raw, scale=qty_scale)
                transfer_fleet_to_warehouse(
                    fleet=fleet,
                    warehouse=player_warehouse,
                    good_id=action.good_id,
                    quantity=unload_qty,
                )
                auto_route.record_loop_trade_qty(unload_qty.raw)
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=unload_qty,
                        net_cash_delta=zero_money,
                    )
                )
            else:
                records.append(
                    AutoRouteActionRecord(
                        stop_port_id=port_id,
                        action_type=action.action_type,
                        good_id=action.good_id,
                        executed_qty=zero_qty,
                        net_cash_delta=zero_money,
                    )
                )

    def _run_step3_tavern_and_armory() -> None:
        if tavern_manager is None or world_ref is None:
            return
        if not bool(getattr(tavern_manager, "enabled", False)):
            return
        # ① 酒館自動補員
        _run_crew_refill()
        # ② 軍械自動補給（先免稅撥用商棧，再依單價上限與保命底金買市場）
        if auto_route.auto_refill_armory and fleet.armory_pts < fleet.armory_pts_cap:
            getattr(tavern_manager, "supply_fleet_armory")(
                world_ref,
                fleet.fleet_id,
                0,
                max_unit_price_raw=auto_route.armory_max_price_raw,
                round_index=round_index,
                cash_reserve_floor_raw=reserve_floor_raw,
            )

    stop = auto_route.stops[auto_route.current_stop_index]
    dynamic_active = auto_route.has_dynamic_features
    if not l4b_active and not stage4_active:
        if auto_route.last_executed_arrived_tick != fleet.arrived_tick:
            for action in stop.actions:
                _run_action(action)
            _liquidate_overdue_trader_liner_cargo(
                fleet=fleet,
                auto_route=auto_route,
                market=market,
                player_warehouse=player_warehouse,
                port_id=port_id,
                target_port=target_port,
                round_index=round_index,
                current_tick=current_tick,
                sell_unified=sell_unified,
                hull_repair_manager=hull_repair_manager,
                world_ref=world_ref,
                sold_goods_this_call=sold_goods_this_call,
                records=records,
            )
            auto_route.mark_sell_executed_for_arrival(fleet.arrived_tick)
            auto_route.mark_buy_executed_for_arrival(fleet.arrived_tick)
            auto_route.mark_executed_for_arrival(fleet.arrived_tick)
    else:
        # 五步靠港流水線：① 先卸棧再賣出 → ② 自動保養 → ③ 補水手與軍械 → ④ 先商棧裝船再市場買入 → ⑤ 止血檢查與離港
        if auto_route.last_sell_executed_arrived_tick != fleet.arrived_tick:
            sell_plan: dict[str, object] | None = None
            sell_plans_list: list[dict[str, object]] = []
            reserved_map: dict[str, int] | None = None
            if dynamic_active:
                sell_plan = compute_auto_route_stop_plan(
                    fleet=fleet,
                    auto_route=auto_route,
                    stop_index=auto_route.current_stop_index,
                    market=market,
                    player_warehouse=player_warehouse,
                    per_good_spaces=per_good_spaces,
                    default_good_cargo_space=default_good_cargo_space,
                    world_ref=world_ref,
                )
                sell_plans_list = sell_plan["action_plans"]  # type: ignore[assignment]
                reserved_map = sell_plan["reserved_for_warehouse"]  # type: ignore[assignment]
            for a_i, action in enumerate(stop.actions):
                if action.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
                    _run_action(
                        action,
                        plan=sell_plans_list[a_i] if dynamic_active else None,
                        reserved_for_wh=reserved_map,
                    )
            for a_i, action in enumerate(stop.actions):
                if action.action_type is AutoRouteActionType.SELL_TO_MARKET:
                    _run_action(
                        action,
                        plan=sell_plans_list[a_i] if dynamic_active else None,
                        reserved_for_wh=reserved_map,
                    )
            _liquidate_overdue_trader_liner_cargo(
                fleet=fleet,
                auto_route=auto_route,
                market=market,
                player_warehouse=player_warehouse,
                port_id=port_id,
                target_port=target_port,
                round_index=round_index,
                current_tick=current_tick,
                sell_unified=sell_unified,
                hull_repair_manager=hull_repair_manager,
                world_ref=world_ref,
                sold_goods_this_call=sold_goods_this_call,
                records=records,
            )
            auto_route.mark_sell_executed_for_arrival(fleet.arrived_tick)

        if auto_route.last_buy_executed_arrived_tick != fleet.arrived_tick:
            if l4b_active and hull_repair_manager is not None:
                hull_cfg = hull_repair_manager.config
                check_thresh = (
                    max(
                        hull_cfg.red_zone_mandatory_ratio,
                        hull_cfg.routine_repair_threshold_ratio
                        if auto_route.auto_repair_threshold_ratio is None
                        else auto_route.auto_repair_threshold_ratio,
                    )
                    if auto_route.auto_repair_enabled
                    else hull_cfg.red_zone_mandatory_ratio
                )
                if fleet.min_hull_ratio <= check_thresh:
                    # 常規修船尊重保命底金，紅燈強制進塢依 L4B 既有規則處理
                    bal_now = ledger.balance_of(fleet.owner_account).raw
                    is_red = fleet.min_hull_ratio <= hull_cfg.red_zone_mandatory_ratio
                    if is_red or bal_now > reserve_floor_raw:
                        t_hr = time.perf_counter()
                        acct_hr_before = (
                            phase_timings.get("accounting_pnl_aggregation", 0.0)
                            if phase_timings is not None
                            else 0.0
                        )
                        hull_repair_manager.try_auto_repair_fleet(
                            fleet,
                            port_id,
                            ledger=ledger,
                            round_index=round_index,
                            current_tick=current_tick,
                            port_min_stay_ticks=port_min_stay_ticks,
                            allow_negative_buy=False,
                            mandatory_only=not auto_route.auto_repair_enabled,
                            routine_threshold_override=auto_route.auto_repair_threshold_ratio,
                            routine_target_override=auto_route.auto_repair_target_ratio,
                        )
                        if phase_timings is not None:
                            acct_hr_delta = max(
                                0.0,
                                phase_timings.get("accounting_pnl_aggregation", 0.0)
                                - acct_hr_before,
                            )
                            phase_timings["tick_hull_wear_and_repair"] = phase_timings.get(
                                "tick_hull_wear_and_repair", 0.0
                            ) + max(0.0, (time.perf_counter() - t_hr) - acct_hr_delta)
                if fleet.is_repairing(current_tick):
                    return (tuple(records), None)
                if fleet.min_hull_ratio <= hull_cfg.red_zone_mandatory_ratio:
                    if stage4_active:
                        auto_route.pause_with_alert(
                            PAUSE_REASON_STUCK_HULL, port_id, current_tick, round_index
                        )
                    return (tuple(records), None)

            # Step 3：酒館自動補員 ＆ 先商棧後市場限價補軍械
            _run_step3_tavern_and_armory()

            # Step 4：先商棧保留底倉裝船，再市場三重護欄買入（依每格淨利貪婪順序優先動用現金）
            buy_plans_list: list[dict[str, object]] = []
            greedy_buy_order: list[int] = []
            loaded_from_wh: dict[str, int] = {}
            if dynamic_active:
                buy_plan = compute_auto_route_stop_plan(
                    fleet=fleet,
                    auto_route=auto_route,
                    stop_index=auto_route.current_stop_index,
                    market=market,
                    player_warehouse=player_warehouse,
                    per_good_spaces=per_good_spaces,
                    default_good_cargo_space=default_good_cargo_space,
                    world_ref=world_ref,
                )
                buy_plans_list = buy_plan["action_plans"]  # type: ignore[assignment]
                greedy_buy_order = list(buy_plan.get("greedy_buy_order", ()))  # type: ignore[arg-type]
            for a_i, action in enumerate(stop.actions):
                if action.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE:
                    _run_action(
                        action,
                        plan=buy_plans_list[a_i] if dynamic_active else None,
                        loaded_from_wh=loaded_from_wh,
                    )
            exec_buy_indices: list[int] = []
            seen_buy_idx: set[int] = set()
            for a_i in greedy_buy_order:
                if stop.actions[a_i].action_type is AutoRouteActionType.BUY_FROM_MARKET:
                    exec_buy_indices.append(a_i)
                    seen_buy_idx.add(a_i)
            for a_i, action in enumerate(stop.actions):
                if action.action_type is AutoRouteActionType.BUY_FROM_MARKET and a_i not in seen_buy_idx:
                    exec_buy_indices.append(a_i)
            for a_i in exec_buy_indices:
                _run_action(
                    stop.actions[a_i],
                    plan=buy_plans_list[a_i] if dynamic_active else None,
                    loaded_from_wh=loaded_from_wh,
                )
            auto_route.mark_buy_executed_for_arrival(fleet.arrived_tick)
            auto_route.mark_executed_for_arrival(fleet.arrived_tick)

    # Step 5：卡港缺員／紅燈危船告警、連續空跑止血偵測與拔錨續航
    if stage4_active and not fleet.has_min_crew_to_depart:
        auto_route.pause_with_alert(
            PAUSE_REASON_STUCK_CREW, port_id, current_tick, round_index
        )
        return (tuple(records), None)

    next_port: str | None = None
    if not fleet.is_repairing(current_tick) and (
        not l4b_active
        or hull_repair_manager is None
        or fleet.min_hull_ratio > hull_repair_manager.config.red_zone_mandatory_ratio
    ):
        if current_tick >= fleet.earliest_departure_tick(
            port_min_stay_ticks, zero_stay_if_no_cargo=zero_stay_if_no_cargo
        ):
            is_loop_end = (auto_route.current_stop_index + 1) % len(auto_route.stops) == 0
            if is_loop_end and auto_route.last_loop_checked_arrived_tick != fleet.arrived_tick:
                auto_route.mark_loop_checked_for_arrival(fleet.arrived_tick)
                has_cargo_end = bool(fleet.cargo_hold.list_active_goods())
                paused = auto_route.complete_loop_check(
                    port_id, current_tick, round_index, has_cargo=has_cargo_end
                )
                if paused:
                    return (tuple(records), None)
            next_port = auto_route.advance_to_next_stop()
    return (tuple(records), next_port)


# 商號通用自動循環航線別名（向後相容既有 PlayerAutoRoute 與 execute_player_auto_route_at_port）
MerchantAutoRoute = PlayerAutoRoute
execute_merchant_auto_route_at_port = execute_player_auto_route_at_port


def clear_fleet_hold_safely(
    world: Any,
    fleet: Fleet,
    port_id: str,
    tick_idx: int = 0,
    *,
    is_liner: bool = False,
) -> int:
    """安全清空船艙：優先卸入業主於本港之商棧，否則在貨值 >= 港稅時售入市場（100% 守恆）。"""
    _ = is_liner
    if fleet is None or not port_id:
        return 0
    if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id != port_id:
        return 0
    active_goods = sorted(fleet.cargo_hold.list_active_goods())
    if not active_goods:
        return 0

    owner_acct = fleet.owner_account
    owner_type = owner_acct.account_type
    owner_id = owner_acct.entity_id
    wh = None
    if owner_type is AccountType.PLAYER:
        fn_p = getattr(world, "get_player_warehouse", None)
        if callable(fn_p):
            wh = fn_p(port_id, owner_id)
    elif owner_type is AccountType.TRADER:
        fn_t = getattr(world, "get_trader_warehouse", None)
        if callable(fn_t):
            wh = fn_t(port_id, owner_id)

    moved_raw = 0
    if wh is not None:
        for gid in active_goods:
            avail_q = fleet.cargo_hold.quantity_of(gid)
            if avail_q.raw > 0:
                try:
                    transfer_fleet_to_warehouse(
                        fleet=fleet,
                        warehouse=wh,
                        good_id=gid,
                        quantity=avail_q,
                    )
                    moved_raw += avail_q.raw
                except Exception:
                    continue
        return moved_raw

    sim = world.get_city(port_id)
    if sim is None:
        return 0
    ticks_per_day = max(1, int(world.config.ticks_per_day))
    day_index = tick_idx // ticks_per_day if tick_idx > 0 else int(world.active_round_index)
    for gid in active_goods:
        avail_q = fleet.cargo_hold.quantity_of(gid)
        if avail_q.raw <= 0:
            continue
        try:
            q = sim.market.quote_sell(gid, avail_q, counterparty=owner_acct)
            if q.trade_amount.raw < q.city_tax_amount.raw + q.gov_tax_amount.raw:
                continue
            fleet_sell_to_market(
                fleet=fleet,
                market=sim.market,
                round_index=day_index,
                good_id=gid,
                quantity=avail_q,
            )
            moved_raw += avail_q.raw
        except Exception:
            continue
    return moved_raw
