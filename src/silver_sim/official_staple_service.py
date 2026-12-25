"""《白銀世紀》G26/G26B 官督民生點對點擺渡服務（OfficialStapleService）。

職責邊界：
1. 僅服務標記為 `official_staple` 之雙港固定漕船隊；每小時靠港僅 O(1) 讀取兩港
   `rice / salt / timber / bricks` 現況，完全繞過 `trader_ai` 尋路與 `trader_advisor` 週檢。
2. 走正規 `CityMarket` 買賣裝卸，100% 遵守金錢與貨物守恆。
3. G26B 官民高低水位分層：
   - 急診救命模式（僅 `emergency_goods`＝米／鹽）：對岸 `< emergency_stock_days`（7 天）時，
     無條件免除商業正毛利門檻馳援，補至 `emergency_target_stock_days`（10 天）＋單程航行消耗，
     起運港至少保留 `origin_min_reserve_days`（4 天）。
   - 對岸米／鹽皆 `>= 7` 天時，官船絕不搶運米／鹽，把 7～16 天偏缺漲價波段留給玩家與宿敵。
   - 平時建材活水（`construction_goods`＝木／磚）：對岸皆無米鹽急診、建材 `< 12` 天、
     起運港 `> 6` 天且扣雙向港稅後具正毛利時順帶裝運。
   - 主動折返防發呆：停港無貨可運時，先待命 `idle_recheck_ticks`（6 小時），若仍無貨可運
     即主動折返對岸待命巡檢，嚴禁長期死停消費港。
4. 終身零擴編：禁止加船、禁止開新隊、禁止下單造船。
5. 完全排除於 `PolityGovernance` 商引點數與單港商首貢獻之外。
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction
from typing import TYPE_CHECKING, Any, Mapping

from silver_sim.fixed_point import Money, Quantity
from silver_sim.sea_chart import compute_voyage_ticks

if TYPE_CHECKING:
    from silver_sim.fleet import Fleet
    from silver_sim.world import MultiCityWorld

BPS_DENOM = 10000
DEFAULT_ALLOWED_GOODS: tuple[str, ...] = ("rice", "salt", "timber", "bricks")
DEFAULT_EMERGENCY_GOODS: tuple[str, ...] = ("rice", "salt")
DEFAULT_CONSTRUCTION_GOODS: tuple[str, ...] = ("timber", "bricks")


def _ceil_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return (val.numerator + val.denominator - 1) // val.denominator


@dataclass(frozen=True)
class OfficialStapleConfig:
    """官督民生擺渡純數值設定（全數自 `economy_rules.json#official_staple_service` 載入）。"""

    enabled: bool = True
    allowed_goods: tuple[str, ...] = DEFAULT_ALLOWED_GOODS
    emergency_goods: tuple[str, ...] = DEFAULT_EMERGENCY_GOODS
    emergency_stock_days: Fraction = Fraction(7, 1)
    emergency_target_stock_days: Fraction = Fraction(14, 1)
    dest_safety_stock_days: Fraction = Fraction(16, 1)
    origin_min_reserve_days: Fraction = Fraction(4, 1)
    construction_goods: tuple[str, ...] = DEFAULT_CONSTRUCTION_GOODS
    construction_dest_max_days: Fraction = Fraction(16, 1)
    construction_origin_min_days: Fraction = Fraction(5, 1)
    idle_recheck_ticks: int = 6
    idle_wait_ticks: int = 6
    min_margin_ratio_bps: int = 0
    min_cargo_ratio_bps: int = 500


def parse_official_staple_config(raw: Mapping[str, Any] | None) -> OfficialStapleConfig:
    """自 JSON dict 解析 `OfficialStapleConfig`（無浮點數）。"""
    if not raw:
        return OfficialStapleConfig()
    raw_goods = raw.get("allowed_goods", list(DEFAULT_ALLOWED_GOODS))
    goods = tuple(str(g) for g in raw_goods if str(g))
    raw_em = raw.get("emergency_goods", list(DEFAULT_EMERGENCY_GOODS))
    em_goods = tuple(str(g) for g in raw_em if str(g))
    raw_con = raw.get("construction_goods", list(DEFAULT_CONSTRUCTION_GOODS))
    con_goods = tuple(str(g) for g in raw_con if str(g))
    idle_recheck = max(1, int(raw.get("idle_recheck_ticks", raw.get("idle_wait_ticks", 6))))
    idle_wait = max(1, int(raw.get("idle_wait_ticks", idle_recheck)))
    return OfficialStapleConfig(
        enabled=bool(raw.get("enabled", True)),
        allowed_goods=goods or DEFAULT_ALLOWED_GOODS,
        emergency_goods=em_goods or DEFAULT_EMERGENCY_GOODS,
        emergency_stock_days=Fraction(str(raw.get("emergency_stock_days", "7"))),
        emergency_target_stock_days=Fraction(
            str(raw.get("emergency_target_stock_days", "14"))
        ),
        dest_safety_stock_days=Fraction(str(raw.get("dest_safety_stock_days", "16"))),
        origin_min_reserve_days=Fraction(str(raw.get("origin_min_reserve_days", "4"))),
        construction_goods=con_goods or DEFAULT_CONSTRUCTION_GOODS,
        construction_dest_max_days=Fraction(
            str(raw.get("construction_dest_max_days", raw.get("dest_safety_stock_days", "16")))
        ),
        construction_origin_min_days=Fraction(
            str(raw.get("construction_origin_min_days", "5"))
        ),
        idle_recheck_ticks=idle_recheck,
        idle_wait_ticks=idle_wait,
        min_margin_ratio_bps=int(raw.get("min_margin_ratio_bps", 0)),
        min_cargo_ratio_bps=int(raw.get("min_cargo_ratio_bps", 500)),
    )


class OfficialStapleService:
    """獨立 O(1) 雙港官督民生點對點漕船服務。"""

    def __init__(
        self,
        config: OfficialStapleConfig,
        trader_routes: Mapping[str, tuple[str, str]],
        trader_display_names: Mapping[str, str] | None = None,
    ) -> None:
        self._config = config
        self._trader_routes: dict[str, tuple[str, str]] = {
            str(tid): (str(pair[0]), str(pair[1]))
            for tid, pair in trader_routes.items()
            if len(pair) == 2
        }
        self._trader_display_names: dict[str, str] = dict(trader_display_names or {})
        self._next_action_tick: dict[str, int] = {}
        self._idle_pending_return: dict[str, bool] = {}
        self.total_trips: int = 0
        self.total_units_moved_raw: int = 0
        self.emergency_trips: int = 0
        self.emergency_units_moved_raw: int = 0

    @property
    def config(self) -> OfficialStapleConfig:
        return self._config

    @property
    def official_trader_ids(self) -> frozenset[str]:
        return frozenset(self._trader_routes.keys())

    def display_name_of(self, trader_id: str) -> str:
        return self._trader_display_names.get(trader_id, trader_id)

    def route_ports_of(self, trader_id: str) -> tuple[str, str] | None:
        return self._trader_routes.get(trader_id)

    def handles_trader_id(self, trader_id: str) -> bool:
        return self._config.enabled and trader_id in self._trader_routes

    def handles_fleet(self, fleet: Fleet) -> bool:
        return self.handles_trader_id(fleet.owner_account.entity_id)

    def total_units_moved(self, qty_scale: int = 1000) -> Fraction:
        return Fraction(self.total_units_moved_raw, max(1, qty_scale))

    def snapshot_state(self) -> dict[str, Any]:
        return {
            "next_action_tick": dict(self._next_action_tick),
            "idle_pending_return": dict(self._idle_pending_return),
            "total_trips": self.total_trips,
            "total_units_moved_raw": self.total_units_moved_raw,
            "emergency_trips": self.emergency_trips,
            "emergency_units_moved_raw": self.emergency_units_moved_raw,
        }

    def restore_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        nt = state.get("next_action_tick", {})
        if isinstance(nt, Mapping):
            self._next_action_tick = {str(k): int(v) for k, v in nt.items()}
        ipr = state.get("idle_pending_return", {})
        if isinstance(ipr, Mapping):
            self._idle_pending_return = {str(k): bool(v) for k, v in ipr.items()}
        self.total_trips = int(state.get("total_trips", 0))
        self.total_units_moved_raw = int(state.get("total_units_moved_raw", 0))
        self.emergency_trips = int(state.get("emergency_trips", 0))
        self.emergency_units_moved_raw = int(state.get("emergency_units_moved_raw", 0))

    def _stock_days(
        self, world: MultiCityWorld, port_id: str, good_id: str
    ) -> tuple[Fraction, Quantity, Fraction]:
        city = world.get_city(port_id)
        qty = city.city_warehouse.quantity_of(good_id)
        ref = city.market.pricing_reference_rate.consumption_of(good_id)
        if ref <= 0:
            return Fraction(9999, 1), qty, Fraction(0, 1)
        return qty.to_fraction() / ref, qty, ref

    def _one_way_voyage_days(
        self, world: MultiCityWorld, fleet: Fleet, origin_id: str, dest_id: str
    ) -> Fraction:
        try:
            route = world.sea_chart.shortest_route(origin_id, dest_id)
            spd = fleet.effective_speed_cells_per_tick(
                hull_config=world.hull_repair_manager.config
                if world.hull_repair_manager is not None
                else None
            )
            if spd <= 0:
                spd = fleet.speed_cells_per_tick
            ticks = compute_voyage_ticks(
                route.total_distance_cells,
                spd,
                min_voyage_ticks=world.config.min_voyage_ticks,
            )
            return Fraction(ticks, max(1, world.config.ticks_per_day))
        except Exception:
            return Fraction(1, 1)

    def _max_affordable_units(
        self,
        market: Any,
        good_id: str,
        max_units: int,
        cash_raw: int,
        qty_scale: int,
        counterparty: Any,
    ) -> int:
        if max_units <= 0 or cash_raw <= 0:
            return 0
        lo = 0
        hi = max_units
        best = 0
        while lo <= hi:
            mid = (lo + hi) // 2
            if mid <= 0:
                lo = mid + 1
                continue
            try:
                q = market.quote_buy(
                    good_id,
                    Quantity(raw=mid * qty_scale, scale=qty_scale),
                    counterparty=counterparty,
                )
                cost_raw = -q.counterparty_net_cash_delta.raw
                if cost_raw <= cash_raw:
                    best = mid
                    lo = mid + 1
                else:
                    hi = mid - 1
            except Exception:
                hi = mid - 1
        return best

    def _sell_all_allowed_at_port(
        self, world: MultiCityWorld, fleet: Fleet, port_id: str
    ) -> None:
        for gid in sorted(fleet.cargo_hold.list_goods()):
            qty = fleet.cargo_hold.quantity_of(gid)
            if qty.raw <= 0:
                continue
            try:
                world.sell_fleet_cargo_at_port(
                    fleet_id=fleet.fleet_id,
                    good_id=gid,
                    quantity=qty,
                    min_marginal_price=None,
                )
            except Exception:
                pass

    def _plan_loads(
        self,
        world: MultiCityWorld,
        origin_id: str,
        dest_id: str,
        fleet: Fleet,
    ) -> tuple[list[tuple[str, int]], bool]:
        """回傳 `(待買入清單 [(good_id, whole_units), ...], 是否為急診救命趟)`。"""
        orig_city = world.get_city(origin_id)
        dest_city = world.get_city(dest_id)
        q_scale = world.config.qty_scale
        cash_raw = world.ledger.balance_of(fleet.owner_account).raw
        if cash_raw <= 0:
            return [], False
        free_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        if free_space <= 0:
            return [], False

        voyage_days = self._one_way_voyage_days(world, fleet, origin_id, dest_id)
        allowed_set = set(self._config.allowed_goods)

        # 1. 檢查對岸是否有米／鹽急診斷糧（< emergency_stock_days）
        dest_has_any_emergency = False
        emergency_candidates: list[tuple[Fraction, str, int]] = []
        for gid in self._config.emergency_goods:
            if gid not in allowed_set:
                continue
            if gid not in orig_city.tracked_goods or gid not in dest_city.tracked_goods:
                continue
            dest_days, dest_qty, dest_ref = self._stock_days(world, dest_id, gid)
            if dest_ref <= 0 or dest_days >= self._config.emergency_stock_days:
                continue
            dest_has_any_emergency = True
            orig_days, orig_qty, orig_ref = self._stock_days(world, origin_id, gid)
            if orig_days <= self._config.origin_min_reserve_days:
                continue
            reserve_frac = (
                orig_ref * self._config.origin_min_reserve_days
                if orig_ref > 0
                else Fraction(0, 1)
            )
            avail_units = int(orig_qty.to_fraction() - reserve_frac)
            if avail_units <= 0:
                continue
            target_qty = dest_ref * (self._config.emergency_target_stock_days + voyage_days)
            needed_units = _ceil_fraction_to_int(target_qty - dest_qty.to_fraction())
            if needed_units <= 0:
                continue
            emergency_candidates.append((dest_days, gid, min(avail_units, needed_units)))

        if emergency_candidates:
            # 依缺口緊急度（可撐天數最小者優先）混裝米與鹽，無條件免除商業正毛利門檻
            emergency_candidates.sort(key=lambda item: (item[0], item[1]))
            picks: list[tuple[str, int]] = []
            rem_space = free_space
            rem_cash_raw = cash_raw
            for _, gid, max_need_units in emergency_candidates:
                unit_space = world.config.per_good_cargo_spaces.get(
                    gid, world.config.default_good_cargo_space
                )
                if unit_space <= 0:
                    unit_space = Fraction(1, 1)
                cap_units = int(rem_space // unit_space)
                limit_units = min(cap_units, max_need_units)
                buy_units = self._max_affordable_units(
                    orig_city.market,
                    gid,
                    limit_units,
                    rem_cash_raw,
                    q_scale,
                    fleet.owner_account,
                )
                if buy_units <= 0:
                    continue
                q = orig_city.market.quote_buy(
                    gid,
                    Quantity(raw=buy_units * q_scale, scale=q_scale),
                    counterparty=fleet.owner_account,
                )
                rem_cash_raw -= -q.counterparty_net_cash_delta.raw
                rem_space -= Fraction(buy_units, 1) * unit_space
                picks.append((gid, buy_units))
                if rem_space <= 0 or rem_cash_raw <= 0:
                    break
            if picks:
                return picks, True

        # 關鍵保護：對岸米／鹽皆無急診（>= 7 天）時絕不搶運米／鹽；
        # 若對岸有急診但本港亦無米／鹽餘裕可調，直接回傳空清單交由折返邏輯處理。
        if dest_has_any_emergency:
            return [], False

        # 2. 平時建材活水（僅 timber / bricks）：對岸 < 12 天、本港 > 6 天且扣雙向港稅後正毛利
        min_margin_bps = max(0, self._config.min_margin_ratio_bps)
        min_cargo_frac = Fraction(self._config.min_cargo_ratio_bps, BPS_DENOM)
        best_score = Fraction(-1, 1)
        best_pick: tuple[str, int] | None = None

        for gid in self._config.construction_goods:
            if gid not in allowed_set:
                continue
            if gid not in orig_city.tracked_goods or gid not in dest_city.tracked_goods:
                continue
            dest_days, _, _ = self._stock_days(world, dest_id, gid)
            if dest_days >= self._config.construction_dest_max_days:
                continue
            orig_days, orig_qty, orig_ref = self._stock_days(world, origin_id, gid)
            if orig_days <= self._config.construction_origin_min_days:
                continue
            reserve_frac = (
                orig_ref * self._config.construction_origin_min_days
                if orig_ref > 0
                else Fraction(0, 1)
            )
            avail_units = int(orig_qty.to_fraction() - reserve_frac)
            if avail_units <= 0:
                continue
            unit_space = world.config.per_good_cargo_spaces.get(
                gid, world.config.default_good_cargo_space
            )
            if unit_space <= 0:
                unit_space = Fraction(1, 1)
            cap_units = int(free_space // unit_space)
            limit_units = min(cap_units, avail_units)
            buy_units = self._max_affordable_units(
                orig_city.market,
                gid,
                limit_units,
                cash_raw,
                q_scale,
                fleet.owner_account,
            )
            if buy_units <= 0:
                continue
            if (
                Fraction(buy_units, 1) * unit_space
                < fleet.total_cargo_capacity * min_cargo_frac
            ):
                continue
            try:
                qty_obj = Quantity(raw=buy_units * q_scale, scale=q_scale)
                q_buy = orig_city.market.quote_buy(
                    gid, qty_obj, counterparty=fleet.owner_account
                )
                q_sell = dest_city.market.quote_sell(
                    gid, qty_obj, counterparty=fleet.owner_account
                )
                cost_raw = -q_buy.counterparty_net_cash_delta.raw
                rev_raw = q_sell.counterparty_net_cash_delta.raw
                profit_raw = rev_raw - cost_raw
                if cost_raw <= 0 or profit_raw <= 0:
                    continue
                if profit_raw * BPS_DENOM < cost_raw * min_margin_bps:
                    continue
                score = Fraction(profit_raw, cost_raw) + (
                    self._config.construction_dest_max_days - dest_days
                )
                if score > best_score:
                    best_score = score
                    best_pick = (gid, buy_units)
            except Exception:
                continue

        if best_pick is not None:
            return [best_pick], False
        return [], False

    def _dest_has_emergency_shortage(
        self, world: MultiCityWorld, dest_id: str
    ) -> bool:
        dest_city = world.get_city(dest_id)
        allowed_set = set(self._config.allowed_goods)
        for gid in self._config.emergency_goods:
            if gid not in allowed_set or gid not in dest_city.tracked_goods:
                continue
            d_days, _, d_ref = self._stock_days(world, dest_id, gid)
            if d_ref > 0 and d_days < self._config.emergency_stock_days:
                return True
        return False

    def handle_docked_fleet(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        tick_idx: int,
    ) -> bool:
        """處理單支停港官督漕船（O(1) 雙港判定）；回傳是否已處理（不落入 trader_ai）。"""
        from silver_sim.fleet import fleet_buy_from_market

        tid = fleet.owner_account.entity_id
        if not self.handles_trader_id(tid):
            return False
        if fleet.is_repairing(tick_idx):
            return True
        if tick_idx < fleet.earliest_departure_tick(world.config.port_min_stay_ticks):
            return True
        if tick_idx < self._next_action_tick.get(fleet.fleet_id, 0):
            return True

        pair = self._trader_routes[tid]
        if port_id == pair[0]:
            dest_id = pair[1]
        elif port_id == pair[1]:
            dest_id = pair[0]
        else:
            dest_id = pair[0]

        # 1. 抵港先行全額按正規市場售出隨船基礎物資
        if fleet.cargo_hold.list_goods():
            self._sell_all_allowed_at_port(world, fleet, port_id)

        # 1.5. 進港自動船塢維修（防紅燈禁航永久卡死，並避免紅燈期間原地買賣耗損）
        hull_mgr = world.hull_repair_manager
        if hull_mgr is not None and hull_mgr.config.enabled:
            hull_mgr.try_auto_repair_fleet(
                fleet,
                port_id,
                ledger=world.ledger,
                round_index=world.active_round_index,
                current_tick=tick_idx,
                port_min_stay_ticks=world.config.port_min_stay_ticks,
                allow_negative_buy=world.ledger.trader_allow_negative_buy,
                mandatory_only=False,
            )
            if fleet.is_repairing(tick_idx) or (
                fleet.min_hull_ratio <= hull_mgr.config.red_zone_mandatory_ratio
            ):
                self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                    1, self._config.idle_recheck_ticks
                )
                return True

        if not fleet.has_min_crew_to_depart:
            self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                1, self._config.idle_recheck_ticks
            )
            return True

        # 2. 評估本港至對岸：急診救命（米／鹽 < 7 天）優先，其次平時正毛利建材（木／磚 < 12 天）
        picks, is_emergency_trip = self._plan_loads(world, port_id, dest_id, fleet)
        loaded_any = False
        orig_city = world.get_city(port_id)
        q_scale = world.config.qty_scale
        for gid, buy_units in picks:
            if buy_units <= 0:
                continue
            try:
                receipt = fleet_buy_from_market(
                    fleet=fleet,
                    market=orig_city.market,
                    round_index=world.active_round_index,
                    current_tick=tick_idx,
                    good_id=gid,
                    quantity=Quantity(raw=buy_units * q_scale, scale=q_scale),
                    per_good_spaces=world.config.per_good_cargo_spaces,
                    default_good_cargo_space=world.config.default_good_cargo_space,
                )
                if receipt.quote.quantity.raw > 0:
                    loaded_any = True
                    self.total_units_moved_raw += receipt.quote.quantity.raw
                    if is_emergency_trip:
                        self.emergency_units_moved_raw += receipt.quote.quantity.raw
            except Exception:
                continue

        # 3. 若已裝貨直接起航對岸；若無貨可運，待命 idle_recheck_ticks 後主動折返對岸
        if loaded_any:
            self._idle_pending_return.pop(fleet.fleet_id, None)
        else:
            dest_urgent = self._dest_has_emergency_shortage(world, dest_id)
            already_waited = self._idle_pending_return.get(fleet.fleet_id, False)
            if not dest_urgent and not already_waited:
                self._idle_pending_return[fleet.fleet_id] = True
                self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                    1, self._config.idle_recheck_ticks
                )
                return True
            self._idle_pending_return.pop(fleet.fleet_id, None)

        if not fleet.has_min_crew_to_depart:
            self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                1, self._config.idle_recheck_ticks
            )
            return True

        try:
            world.depart_fleet_with_hooks(
                fleet_id=fleet.fleet_id,
                destination_port_id=dest_id,
                current_tick=tick_idx,
            )
            self.total_trips += 1
            if is_emergency_trip and loaded_any:
                self.emergency_trips += 1
            self._next_action_tick[fleet.fleet_id] = tick_idx + 1
        except Exception:
            self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                1, self._config.idle_recheck_ticks
            )
        return True
