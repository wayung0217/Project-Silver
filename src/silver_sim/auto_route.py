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
from silver_sim.ledger import AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import FiveBandPriceModel
from silver_sim.sea_chart import SeaChart
from silver_sim.warehouse import Warehouse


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

    def __post_init__(self) -> None:
        if not self.good_id:
            raise ValueError("AutoRouteAction.good_id must be non-empty")
        if self.quantity is not None and self.quantity.raw <= 0:
            raise ValueError(
                f"AutoRouteAction.quantity must be > 0 when set, got raw={self.quantity.raw}"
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

        self._stops = stops
        self._current_stop_index = start_stop_index
        self._enabled = enabled
        self._auto_repair_enabled = auto_repair_enabled
        self._auto_repair_threshold_ratio = auto_repair_threshold_ratio
        self._auto_repair_target_ratio = auto_repair_target_ratio
        self._last_executed_arrived_tick: int | None = None
        self._last_sell_executed_arrived_tick: int | None = None
        self._last_buy_executed_arrived_tick: int | None = None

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
    def auto_repair_enabled(self) -> bool:
        return self._auto_repair_enabled

    @property
    def auto_repair_threshold_ratio(self) -> Fraction | None:
        return self._auto_repair_threshold_ratio

    @property
    def auto_repair_target_ratio(self) -> Fraction | None:
        return self._auto_repair_target_ratio

    @property
    def last_executed_arrived_tick(self) -> int | None:
        return self._last_executed_arrived_tick

    @property
    def last_sell_executed_arrived_tick(self) -> int | None:
        return self._last_sell_executed_arrived_tick

    @property
    def last_buy_executed_arrived_tick(self) -> int | None:
        return self._last_buy_executed_arrived_tick

    def pause(self) -> None:
        self._enabled = False

    def resume(self) -> None:
        self._enabled = True

    def mark_sell_executed_for_arrival(self, arrived_tick: int) -> None:
        self._last_sell_executed_arrived_tick = arrived_tick

    def mark_buy_executed_for_arrival(self, arrived_tick: int) -> None:
        self._last_buy_executed_arrived_tick = arrived_tick

    def mark_executed_for_arrival(self, arrived_tick: int) -> None:
        self._last_executed_arrived_tick = arrived_tick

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
) -> tuple[tuple[AutoRouteActionRecord, ...], str | None]:
    """為停港玩家船隊執行自動循環航線當站動作，並於滿足停泊與出塢時數後回傳下一站港 ID。"""
    if fleet.owner_account.account_type is not AccountType.PLAYER:
        raise FleetOwnershipError(
            f"PlayerAutoRoute only supports PLAYER fleets, got {fleet.owner_account}"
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
    if l4b_active and fleet.is_repairing(current_tick):
        if phase_timings is not None:
            t_hr = time.perf_counter()
            phase_timings["tick_hull_wear_and_repair"] = (
                phase_timings.get("tick_hull_wear_and_repair", 0.0)
                + (time.perf_counter() - t_hr)
            )
        return ((), None)

    target_port = auto_route.current_target_port_id

    # 若船隊停靠在非目標站（例如剛切回自動航線），先檢查是否須強制出紅線或滿足停泊／出塢時間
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
                return ((), None)
        if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks):
            return ((), target_port)
        return ((), None)

    qty_scale = fleet.cargo_hold.qty_scale
    money_scale = fleet.cargo_hold.money_scale
    zero_qty = Quantity.zero(qty_scale)
    zero_money = Money.zero(money_scale)
    records: list[AutoRouteActionRecord] = []

    def _run_action(action: AutoRouteAction) -> None:
        if action.action_type is AutoRouteActionType.BUY_FROM_MARKET:
            max_space_raw = _max_loadable_units_raw(
                fleet=fleet,
                good_id=action.good_id,
                per_good_spaces=per_good_spaces,
                default_good_cargo_space=default_good_cargo_space,
            )
            stock_raw = market.max_buyable_quantity(action.good_id).raw
            desired_raw = (
                stock_raw if action.quantity is None else action.quantity.raw
            )
            cap_raw = min(max_space_raw, stock_raw, desired_raw)
            cap_qty = Quantity(raw=max(0, cap_raw), scale=qty_scale)

            if cap_qty.raw > 0 and action.price_limit is not None:
                cap_qty = max_buy_qty_within_price_limit(
                    market=market,
                    good_id=action.good_id,
                    max_marginal_price=action.price_limit,
                    max_qty=cap_qty,
                )
            if cap_qty.raw > 0:
                cap_qty = max_affordable_buy_qty(
                    market=market,
                    good_id=action.good_id,
                    max_qty=cap_qty,
                    available_balance=ledger.balance_of(fleet.owner_account),
                )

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
            desired_raw = (
                in_hold.raw if action.quantity is None else action.quantity.raw
            )
            cap_qty = Quantity(raw=min(in_hold.raw, desired_raw), scale=qty_scale)
            if sell_unified is not None and cap_qty.raw > 0:
                exec_qty, net_delta = sell_unified(
                    fleet, action.good_id, cap_qty, action.price_limit
                )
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
                if cap_qty.raw > 0 and action.price_limit is not None:
                    cap_qty = max_sell_qty_within_price_limit(
                        market=market,
                        good_id=action.good_id,
                        min_marginal_price=action.price_limit,
                        max_qty=cap_qty,
                    )
                if cap_qty.raw > 0:
                    rcpt = fleet_sell_to_market(
                        fleet=fleet,
                        market=market,
                        round_index=round_index,
                        good_id=action.good_id,
                        quantity=cap_qty,
                    )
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
            max_space_raw = _max_loadable_units_raw(
                fleet=fleet,
                good_id=action.good_id,
                per_good_spaces=per_good_spaces,
                default_good_cargo_space=default_good_cargo_space,
            )
            desired_raw = (
                wh_avail if action.quantity is None else action.quantity.raw
            )
            load_raw = min(wh_avail, max_space_raw, desired_raw)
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
            desired_raw = (
                in_hold_raw if action.quantity is None else action.quantity.raw
            )
            unload_raw = min(in_hold_raw, desired_raw)
            if unload_raw > 0:
                unload_qty = Quantity(raw=unload_raw, scale=qty_scale)
                transfer_fleet_to_warehouse(
                    fleet=fleet,
                    warehouse=player_warehouse,
                    good_id=action.good_id,
                    quantity=unload_qty,
                )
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

    stop = auto_route.stops[auto_route.current_stop_index]
    if not l4b_active:
        if auto_route.last_executed_arrived_tick != fleet.arrived_tick:
            for action in stop.actions:
                _run_action(action)
            auto_route.mark_sell_executed_for_arrival(fleet.arrived_tick)
            auto_route.mark_buy_executed_for_arrival(fleet.arrived_tick)
            auto_route.mark_executed_for_arrival(fleet.arrived_tick)
    else:
        # L4B 嚴格順序：先賣貨／卸貨 → 檢查自動維修 → 出塢後買貨／裝貨
        if auto_route.last_sell_executed_arrived_tick != fleet.arrived_tick:
            for action in stop.actions:
                if action.action_type in (
                    AutoRouteActionType.SELL_TO_MARKET,
                    AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                ):
                    _run_action(action)
            auto_route.mark_sell_executed_for_arrival(fleet.arrived_tick)

        assert hull_repair_manager is not None
        if auto_route.last_buy_executed_arrived_tick != fleet.arrived_tick:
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
                return (tuple(records), None)

            for action in stop.actions:
                if action.action_type in (
                    AutoRouteActionType.BUY_FROM_MARKET,
                    AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                ):
                    _run_action(action)
            auto_route.mark_buy_executed_for_arrival(fleet.arrived_tick)
            auto_route.mark_executed_for_arrival(fleet.arrived_tick)

    next_port: str | None = None
    if not fleet.is_repairing(current_tick) and (
        not l4b_active
        or hull_repair_manager is None
        or fleet.min_hull_ratio > hull_repair_manager.config.red_zone_mandatory_ratio
    ):
        if current_tick >= fleet.earliest_departure_tick(port_min_stay_ticks):
            next_port = auto_route.advance_to_next_stop()
    return (tuple(records), next_port)
