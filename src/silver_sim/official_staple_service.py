"""《白銀世紀》G26 官督民生點對點擺渡服務（OfficialStapleService）。

職責邊界：
1. 僅服務標記為 `official_staple` 之雙港固定漕船隊；每小時靠港僅 O(1) 讀取兩港
   `rice / salt / timber / bricks` 現況，完全繞過 `trader_ai` 尋路與 `trader_advisor` 週檢。
2. 走正規 `CityMarket` 買賣裝卸，100% 遵守金錢與貨物守恆。
3. 終身零擴編：禁止加船、禁止開新隊、禁止下單造船。
4. 完全排除於 `PolityGovernance` 商引點數與單港商首貢獻之外。
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction
from typing import TYPE_CHECKING, Any, Mapping

from silver_sim.fixed_point import Money, Quantity

if TYPE_CHECKING:
    from silver_sim.fleet import Fleet
    from silver_sim.world import MultiCityWorld

BPS_DENOM = 10000
DEFAULT_ALLOWED_GOODS: tuple[str, ...] = ("rice", "salt", "timber", "bricks")


@dataclass(frozen=True)
class OfficialStapleConfig:
    """官督民生擺渡純數值設定（全數自 `economy_rules.json#official_staple_service` 載入）。"""

    enabled: bool = True
    allowed_goods: tuple[str, ...] = DEFAULT_ALLOWED_GOODS
    dest_safety_stock_days: Fraction = Fraction(18, 1)
    origin_min_reserve_days: Fraction = Fraction(5, 1)
    idle_wait_ticks: int = 12
    min_margin_ratio_bps: int = 200
    min_cargo_ratio_bps: int = 500


def parse_official_staple_config(raw: Mapping[str, Any] | None) -> OfficialStapleConfig:
    """自 JSON dict 解析 `OfficialStapleConfig`（無浮點數）。"""
    if not raw:
        return OfficialStapleConfig()
    raw_goods = raw.get("allowed_goods", list(DEFAULT_ALLOWED_GOODS))
    goods = tuple(str(g) for g in raw_goods if str(g))
    return OfficialStapleConfig(
        enabled=bool(raw.get("enabled", True)),
        allowed_goods=goods or DEFAULT_ALLOWED_GOODS,
        dest_safety_stock_days=Fraction(str(raw.get("dest_safety_stock_days", "18"))),
        origin_min_reserve_days=Fraction(str(raw.get("origin_min_reserve_days", "5"))),
        idle_wait_ticks=int(raw.get("idle_wait_ticks", 12)),
        min_margin_ratio_bps=int(raw.get("min_margin_ratio_bps", 200)),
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
        self.total_trips: int = 0
        self.total_units_moved_raw: int = 0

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

    def snapshot_state(self) -> dict[str, Any]:
        return {
            "next_action_tick": dict(self._next_action_tick),
            "total_trips": self.total_trips,
            "total_units_moved_raw": self.total_units_moved_raw,
        }

    def restore_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        nt = state.get("next_action_tick", {})
        if isinstance(nt, Mapping):
            self._next_action_tick = {str(k): int(v) for k, v in nt.items()}
        self.total_trips = int(state.get("total_trips", 0))
        self.total_units_moved_raw = int(state.get("total_units_moved_raw", 0))

    def _stock_days(self, world: MultiCityWorld, port_id: str, good_id: str) -> tuple[Fraction, Quantity]:
        city = world.get_city(port_id)
        qty = city.city_warehouse.quantity_of(good_id)
        ref = city.market.pricing_reference_rate.consumption_of(good_id)
        if ref <= 0:
            return Fraction(9999, 1), qty
        return qty.to_fraction() / ref, qty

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

    def _pick_best_good_to_load(
        self,
        world: MultiCityWorld,
        origin_id: str,
        dest_id: str,
        fleet: Fleet,
    ) -> tuple[str, Quantity] | None:
        orig_city = world.get_city(origin_id)
        dest_city = world.get_city(dest_id)
        cash = world.ledger.balance_of(fleet.owner_account)
        if cash.raw <= 0:
            return None
        free_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        if free_space <= 0:
            return None

        best_score = Fraction(-1, 1)
        best_pick: tuple[str, Quantity] | None = None
        min_margin_frac = Fraction(self._config.min_margin_ratio_bps, BPS_DENOM)
        min_cargo_frac = Fraction(self._config.min_cargo_ratio_bps, BPS_DENOM)

        for gid in self._config.allowed_goods:
            if gid not in orig_city.tracked_goods or gid not in dest_city.tracked_goods:
                continue
            orig_days, orig_qty = self._stock_days(world, origin_id, gid)
            dest_days, _ = self._stock_days(world, dest_id, gid)
            if orig_days <= self._config.origin_min_reserve_days:
                continue

            orig_ref = orig_city.market.pricing_reference_rate.consumption_of(gid)
            reserve_qty_frac = orig_ref * self._config.origin_min_reserve_days if orig_ref > 0 else Fraction(0, 1)
            avail_frac = orig_qty.to_fraction() - reserve_qty_frac
            if avail_frac <= 0:
                continue

            unit_space = world.config.per_good_cargo_spaces.get(
                gid, world.config.default_good_cargo_space
            )
            if unit_space <= 0:
                unit_space = Fraction(1, 1)
            cap_qty = int(free_space // unit_space)
            buy_px = orig_city.market.current_price(gid)
            sell_px = dest_city.market.current_price(gid)
            if buy_px <= 0 or sell_px <= 0:
                continue

            is_safety_short = dest_days < self._config.dest_safety_stock_days
            has_margin = sell_px >= buy_px * (Fraction(1, 1) + min_margin_frac)
            if not is_safety_short and not has_margin:
                continue
            if is_safety_short and sell_px * Fraction(100, 1) < buy_px * Fraction(85, 1):
                # 嚴防嚴重倒貼破產，保留基本可持續平抑門檻
                continue

            affordable_qty = int(cash.to_fraction() // buy_px)
            load_units = min(cap_qty, int(avail_frac), affordable_qty)
            if load_units <= 0:
                continue
            if (
                Fraction(load_units, 1) * unit_space
                < fleet.total_cargo_capacity * min_cargo_frac
                and not is_safety_short
            ):
                continue

            urgency = max(
                Fraction(0, 1), self._config.dest_safety_stock_days - dest_days
            )
            margin = max(Fraction(0, 1), (sell_px - buy_px) / buy_px)
            score = urgency * Fraction(2, 1) + margin
            if score > best_score:
                best_score = score
                best_pick = (
                    gid,
                    Quantity.from_fraction_floor(
                        Fraction(load_units, 1), world.config.qty_scale
                    ),
                )
        return best_pick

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

        # 2. 評估本港至對岸之 4 項民生／建材需求，依安全庫存天數或正毛利裝載
        pick = self._pick_best_good_to_load(world, port_id, dest_id, fleet)
        loaded_any = False
        if pick is not None:
            gid, qty = pick
            orig_city = world.get_city(port_id)
            if qty.raw > 0:
                try:
                    # 預防價格曲線斜率造成總價微幅超支，取 85% 保守上限
                    buy_px = orig_city.market.current_price(gid)
                    cash_frac = world.ledger.balance_of(fleet.owner_account).to_fraction()
                    tax_mult = Fraction(103, 100)
                    max_q = int((cash_frac * Fraction(9, 10)) // (buy_px * tax_mult))
                    safe_raw = min(qty.raw, max_q * world.config.qty_scale)
                    if safe_raw > 0:
                        safe_qty = Quantity(raw=safe_raw, scale=world.config.qty_scale)
                        receipt = fleet_buy_from_market(
                            fleet=fleet,
                            market=orig_city.market,
                            round_index=world.active_round_index,
                            current_tick=tick_idx,
                            good_id=gid,
                            quantity=safe_qty,
                            per_good_spaces=world.config.per_good_cargo_spaces,
                            default_good_cargo_space=world.config.default_good_cargo_space,
                        )
                        if receipt.quote.quantity.raw > 0:
                            loaded_any = True
                            self.total_units_moved_raw += receipt.quote.quantity.raw
                except Exception:
                    loaded_any = False

        # 3. 若已裝貨直接起航對岸；若暫無貨可搬，視對岸是否缺糧決定空船巡檢或短暫待命
        if not loaded_any:
            dest_needs_check = False
            dest_tracked = world.get_city(dest_id).tracked_goods
            for gid in self._config.allowed_goods:
                if gid in dest_tracked:
                    d_days, _ = self._stock_days(world, dest_id, gid)
                    if d_days < self._config.dest_safety_stock_days:
                        dest_needs_check = True
                        break
            if not dest_needs_check:
                self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                    1, self._config.idle_wait_ticks
                )
                return True

        if not fleet.has_min_crew_to_depart:
            self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                1, self._config.idle_wait_ticks
            )
            return True

        try:
            world.depart_fleet_with_hooks(
                fleet_id=fleet.fleet_id,
                destination_port_id=dest_id,
                current_tick=tick_idx,
            )
            self.total_trips += 1
            self._next_action_tick[fleet.fleet_id] = tick_idx + 1
        except Exception:
            self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                1, self._config.idle_wait_ticks
            )
        return True
