"""《白銀世紀》G26/G26B/G33 官督民生點對點擺渡服務（OfficialStapleService）。

職責邊界：
1. 僅服務標記為 `official_staple` 之雙港固定漕船隊；每小時靠港僅 O(1) 讀取兩港
   `allowed_goods`（預設 18 種民生／特產／建材／工業原料，永久排除軍火 `weapons` / `cannons`）現況，
   完全繞過 `trader_ai` 尋路與 `trader_advisor` 週檢。
2. 走正規 `CityMarket` 買賣裝卸，100% 遵守金錢與貨物守恆。
3. G33 三帶水位走廊（僅於 `orig_days > dest_days + corridor_min_trigger_gap_days` 且官船現銀 > `min_safe_cash` 時評估）：
   - 工業純原料守門：`pure_industrial_goods` 嚴禁運往 `real_dest_cons <= 0` 的非中轉死港；
     中轉港無實際日耗時庫存上限為 `hub_industrial_relay_cap_days`（14 天）。
   - (A) 急診補缺防天花板：`dest_days < low_relief_trigger_days`（7.5 天），補向
     `min(low_relief_target_days + voyage_days, weighted_avg_days)`，起運港保留安全水位；
     `rice`/`salt` 低於 `emergency_stock_days`（7 天）維持免正毛利馳援，其餘貨物當官銀高於
     `low_relief_loss_absorption_cash`（55000）時容許吸收至多 6% 往返港稅磨損（`rev >= cost * 9400 / 10000`）。
   - (B) 起運港洩洪防地板：`orig_days > 25`（特產 33）且兩港差 >= `min_relay_gap_days`（5 天），
     推進 `glut_relay_gap_ratio`（0.50）× 兩港調和規模 × 水位差；官銀高於
     `glut_loss_absorption_cash`（65000）時容許吸收至多 6% 往返港稅磨損。
   - (C) 中段大落差平穩分流：兩港差 >= `mid_corridor_gap_days`（12 天）且扣雙向港稅後嚴格正毛利，
     輕柔平滑 `mid_corridor_smooth_ratio`（0.35）落差，保留 7.5～25 天小落差商業套利走廊。
4. 兩輪公平混裝：候選 >= 2 項時第一輪單品上限 `first_pass_max_cargo_ratio`（35%），第二輪依優先序補滿。
5. 雙向即時折返與 O(1) 駐站情報接力（僅轉遞 `observed_tick > 0` 的既有配對港快照，不破非全知紅線）。
6. 終身零擴編：禁止加船、禁止開新隊、禁止下單造船；完全排除於 `PolityGovernance` 商引與商首外。
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction
from typing import TYPE_CHECKING, Any, Mapping

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.sea_chart import compute_voyage_ticks

if TYPE_CHECKING:
    from silver_sim.fleet import Fleet
    from silver_sim.world import MultiCityWorld

BPS_DENOM = 10000
GAP_TIEBREAK_DIVISOR = 10
INFINITE_STOCK_DAYS = Fraction(9999, 1)
FORBIDDEN_GOODS: frozenset[str] = frozenset(("weapons", "cannons"))

DEFAULT_ALLOWED_GOODS: tuple[str, ...] = (
    "rice",
    "salt",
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
    "timber",
    "bricks",
    "ore",
    "hemp",
    "raw_silk",
    "tung_oil",
)
DEFAULT_EMERGENCY_GOODS: tuple[str, ...] = ("rice", "salt")
DEFAULT_CONSTRUCTION_GOODS: tuple[str, ...] = ("timber", "bricks")
DEFAULT_PURE_INDUSTRIAL_GOODS: tuple[str, ...] = (
    "ore",
    "hemp",
    "raw_silk",
    "tung_oil",
)
DEFAULT_STAPLE_RELAY_GOODS: tuple[str, ...] = ("rice", "salt")
DEFAULT_STAPLE_RELAY_HUB_PORTS: tuple[str, ...] = (
    "ningbo",
    "hongkong",
    "anping",
    "melaka",
    "nagasaki",
    "hoian",
    "manila",
    "makassar",
    "dengzhou",
    "yuegang",
    "busan",
    "ayutthaya",
    "batavia",
    "naha",
)
DEFAULT_HUB_RELAY_PORTS: tuple[str, ...] = (
    "ningbo",
    "hongkong",
    "anping",
    "melaka",
    "nagasaki",
    "hoian",
    "dengzhou",
    "busan",
    "naha",
    "yuegang",
    "manila",
    "makassar",
    "batavia",
    "ayutthaya",
    "brunei",
)

_MARGIN_EXEMPT = 0
_MARGIN_LOW_ABSORB = 1
_MARGIN_GLUT_ABSORB = 2
_MARGIN_POSITIVE = 3


def _ceil_fraction_to_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return (val.numerator + val.denominator - 1) // val.denominator


def _parse_frac(raw: Mapping[str, Any], key: str, default: str) -> Fraction:
    val = raw.get(key, default)
    if isinstance(val, Fraction):
        return val
    return Fraction(str(val))


def _parse_goods_tuple(
    raw: Mapping[str, Any],
    key: str,
    default: tuple[str, ...],
    *,
    strip_forbidden: bool = False,
) -> tuple[str, ...]:
    raw_items = raw.get(key, list(default))
    if not isinstance(raw_items, (list, tuple)):
        items = list(default)
    else:
        items = [str(g) for g in raw_items if str(g)]
    if strip_forbidden:
        items = [g for g in items if g not in FORBIDDEN_GOODS]
    return tuple(items) if items else default


@dataclass(frozen=True)
class OfficialStapleConfig:
    """官督民生擺渡純數值設定（全數自 `economy_rules.json#official_staple_service` 載入）。"""

    enabled: bool = True
    allowed_goods: tuple[str, ...] = DEFAULT_ALLOWED_GOODS
    emergency_goods: tuple[str, ...] = DEFAULT_EMERGENCY_GOODS
    emergency_stock_days: Fraction = Fraction(8, 1)
    emergency_target_stock_days: Fraction = Fraction(14, 1)
    dest_safety_stock_days: Fraction = Fraction(6, 1)
    origin_min_reserve_days: Fraction = Fraction(8, 1)
    construction_goods: tuple[str, ...] = DEFAULT_CONSTRUCTION_GOODS
    construction_dest_max_days: Fraction = Fraction(16, 1)
    construction_origin_min_days: Fraction = Fraction(5, 1)
    idle_recheck_ticks: int = 6
    idle_wait_ticks: int = 6
    min_margin_ratio_bps: int = 0
    min_cargo_ratio_bps: int = 500
    pure_industrial_goods: tuple[str, ...] = DEFAULT_PURE_INDUSTRIAL_GOODS
    hub_relay_ports: tuple[str, ...] = DEFAULT_HUB_RELAY_PORTS
    hub_industrial_relay_cap_days: Fraction = Fraction(12, 1)
    min_safe_cash: Fraction = Fraction(3000, 1)
    corridor_min_trigger_gap_days: Fraction = Fraction(3, 2)
    low_relief_trigger_days: Fraction = Fraction(15, 2)
    low_relief_target_days: Fraction = Fraction(11, 1)
    low_relief_origin_min_days: Fraction = Fraction(5, 1)
    low_relief_origin_gap_days: Fraction = Fraction(2, 1)
    hub_non_industrial_relief_days: Fraction = Fraction(13, 2)
    low_relief_loss_absorption_cash: Fraction = Fraction(55000, 1)
    low_relief_max_loss_ratio_bps: int = 9400
    high_glut_trigger_days: Fraction = Fraction(25, 1)
    high_glut_specialty_trigger_days: Fraction = Fraction(33, 1)
    min_relay_gap_days: Fraction = Fraction(8, 1)
    glut_relay_gap_ratio: Fraction = Fraction(1, 2)
    glut_loss_absorption_cash: Fraction = Fraction(65000, 1)
    glut_max_loss_ratio_bps: int = 9400
    mid_corridor_gap_days: Fraction = Fraction(12, 1)
    mid_corridor_smooth_ratio: Fraction = Fraction(7, 20)
    first_pass_max_cargo_ratio: Fraction = Fraction(7, 20)
    intel_relay_enabled: bool = True
    extra_port_stay_ticks: int = 0
    min_dispatch_units: int = 20
    critical_staple_exempt_days: Fraction = Fraction(4, 1)
    staple_relay_goods: tuple[str, ...] = DEFAULT_STAPLE_RELAY_GOODS
    staple_relay_hub_ports: tuple[str, ...] = DEFAULT_STAPLE_RELAY_HUB_PORTS
    staple_relay_hub_trigger_days: Fraction = Fraction(10, 1)
    staple_relay_hub_target_days: Fraction = Fraction(16, 1)
    staple_relay_hub_release_floor_days: Fraction = Fraction(5, 1)
    staple_relay_hub_origin_min_days: Fraction = Fraction(11, 1)
    staple_relay_hub_origin_reserve_days: Fraction = Fraction(9, 1)
    staple_relay_hub_release_min_gap_days: Fraction = Fraction(1, 1)
    commercial_emergency_stock_days: Fraction = Fraction(2, 1)
    commercial_emergency_target_stock_days: Fraction = Fraction(4, 1)
    commercial_origin_min_reserve_days: Fraction = Fraction(12, 1)
    commercial_route_cooldown_ticks: int = 72

    def __post_init__(self) -> None:
        if isinstance(self.extra_port_stay_ticks, bool) or not isinstance(
            self.extra_port_stay_ticks, int
        ):
            raise TypeError("extra_port_stay_ticks must be int")
        if self.extra_port_stay_ticks < 0:
            raise ValueError(
                f"extra_port_stay_ticks must be >= 0, got {self.extra_port_stay_ticks}"
            )
        if isinstance(self.min_dispatch_units, bool) or not isinstance(
            self.min_dispatch_units, int
        ):
            raise TypeError("min_dispatch_units must be int")
        if self.min_dispatch_units < 0:
            raise ValueError(
                f"min_dispatch_units must be >= 0, got {self.min_dispatch_units}"
            )
        if isinstance(self.commercial_route_cooldown_ticks, bool) or not isinstance(
            self.commercial_route_cooldown_ticks, int
        ):
            raise TypeError("commercial_route_cooldown_ticks must be int")
        if self.commercial_route_cooldown_ticks < 0:
            raise ValueError(
                f"commercial_route_cooldown_ticks must be >= 0, got {self.commercial_route_cooldown_ticks}"
            )


def parse_official_staple_config(raw: Mapping[str, Any] | None) -> OfficialStapleConfig:
    """自 JSON dict 解析 `OfficialStapleConfig`（嚴禁浮點數，永久排除軍火）。"""
    if not raw:
        return OfficialStapleConfig()
    idle_recheck = max(1, int(raw.get("idle_recheck_ticks", raw.get("idle_wait_ticks", 6))))
    idle_wait = max(1, int(raw.get("idle_wait_ticks", idle_recheck)))
    extra_port_stay = int(raw.get("extra_port_stay_ticks", 0))
    if extra_port_stay < 0:
        raise ValueError(
            f"extra_port_stay_ticks must be >= 0, got {extra_port_stay}"
        )
    min_dispatch_units = int(raw.get("min_dispatch_units", 20))
    if min_dispatch_units < 0:
        raise ValueError(
            f"min_dispatch_units must be >= 0, got {min_dispatch_units}"
        )
    commercial_cooldown = int(raw.get("commercial_route_cooldown_ticks", 72))
    if commercial_cooldown < 0:
        raise ValueError(
            f"commercial_route_cooldown_ticks must be >= 0, got {commercial_cooldown}"
        )
    return OfficialStapleConfig(
        enabled=bool(raw.get("enabled", True)),
        allowed_goods=_parse_goods_tuple(
            raw, "allowed_goods", DEFAULT_ALLOWED_GOODS, strip_forbidden=True
        ),
        emergency_goods=_parse_goods_tuple(
            raw, "emergency_goods", DEFAULT_EMERGENCY_GOODS, strip_forbidden=True
        ),
        emergency_stock_days=_parse_frac(raw, "emergency_stock_days", "8"),
        emergency_target_stock_days=_parse_frac(
            raw, "emergency_target_stock_days", "14"
        ),
        dest_safety_stock_days=_parse_frac(raw, "dest_safety_stock_days", "6"),
        origin_min_reserve_days=_parse_frac(raw, "origin_min_reserve_days", "8"),
        construction_goods=_parse_goods_tuple(
            raw, "construction_goods", DEFAULT_CONSTRUCTION_GOODS, strip_forbidden=True
        ),
        construction_dest_max_days=_parse_frac(
            raw,
            "construction_dest_max_days",
            str(raw.get("dest_safety_stock_days", "16")),
        ),
        construction_origin_min_days=_parse_frac(
            raw, "construction_origin_min_days", "5"
        ),
        idle_recheck_ticks=idle_recheck,
        idle_wait_ticks=idle_wait,
        min_margin_ratio_bps=int(raw.get("min_margin_ratio_bps", 0)),
        min_cargo_ratio_bps=int(raw.get("min_cargo_ratio_bps", 500)),
        pure_industrial_goods=_parse_goods_tuple(
            raw,
            "pure_industrial_goods",
            DEFAULT_PURE_INDUSTRIAL_GOODS,
            strip_forbidden=True,
        ),
        hub_relay_ports=_parse_goods_tuple(
            raw, "hub_relay_ports", DEFAULT_HUB_RELAY_PORTS
        ),
        hub_industrial_relay_cap_days=_parse_frac(
            raw, "hub_industrial_relay_cap_days", "12"
        ),
        min_safe_cash=_parse_frac(raw, "min_safe_cash", "3000"),
        corridor_min_trigger_gap_days=_parse_frac(
            raw, "corridor_min_trigger_gap_days", "1.5"
        ),
        low_relief_trigger_days=_parse_frac(raw, "low_relief_trigger_days", "7.5"),
        low_relief_target_days=_parse_frac(raw, "low_relief_target_days", "11"),
        low_relief_origin_min_days=_parse_frac(
            raw, "low_relief_origin_min_days", "5"
        ),
        low_relief_origin_gap_days=_parse_frac(
            raw, "low_relief_origin_gap_days", "2"
        ),
        hub_non_industrial_relief_days=_parse_frac(
            raw, "hub_non_industrial_relief_days", "6.5"
        ),
        low_relief_loss_absorption_cash=_parse_frac(
            raw, "low_relief_loss_absorption_cash", "55000"
        ),
        low_relief_max_loss_ratio_bps=int(
            raw.get("low_relief_max_loss_ratio_bps", 9400)
        ),
        high_glut_trigger_days=_parse_frac(raw, "high_glut_trigger_days", "25"),
        high_glut_specialty_trigger_days=_parse_frac(
            raw, "high_glut_specialty_trigger_days", "33"
        ),
        min_relay_gap_days=_parse_frac(raw, "min_relay_gap_days", "8"),
        glut_relay_gap_ratio=_parse_frac(raw, "glut_relay_gap_ratio", "0.50"),
        glut_loss_absorption_cash=_parse_frac(
            raw, "glut_loss_absorption_cash", "65000"
        ),
        glut_max_loss_ratio_bps=int(raw.get("glut_max_loss_ratio_bps", 9400)),
        mid_corridor_gap_days=_parse_frac(raw, "mid_corridor_gap_days", "12"),
        mid_corridor_smooth_ratio=_parse_frac(
            raw, "mid_corridor_smooth_ratio", "0.35"
        ),
        first_pass_max_cargo_ratio=_parse_frac(
            raw, "first_pass_max_cargo_ratio", "0.35"
        ),
        intel_relay_enabled=bool(raw.get("intel_relay_enabled", True)),
        extra_port_stay_ticks=extra_port_stay,
        min_dispatch_units=min_dispatch_units,
        critical_staple_exempt_days=_parse_frac(
            raw, "critical_staple_exempt_days", "4"
        ),
        staple_relay_goods=_parse_goods_tuple(
            raw,
            "staple_relay_goods",
            DEFAULT_STAPLE_RELAY_GOODS,
            strip_forbidden=True,
        ),
        staple_relay_hub_ports=_parse_goods_tuple(
            raw, "staple_relay_hub_ports", DEFAULT_STAPLE_RELAY_HUB_PORTS
        ),
        staple_relay_hub_trigger_days=_parse_frac(
            raw, "staple_relay_hub_trigger_days", "10"
        ),
        staple_relay_hub_target_days=_parse_frac(
            raw, "staple_relay_hub_target_days", "16"
        ),
        staple_relay_hub_release_floor_days=_parse_frac(
            raw, "staple_relay_hub_release_floor_days", "5"
        ),
        staple_relay_hub_origin_min_days=_parse_frac(
            raw, "staple_relay_hub_origin_min_days", "11"
        ),
        staple_relay_hub_origin_reserve_days=_parse_frac(
            raw, "staple_relay_hub_origin_reserve_days", "9"
        ),
        staple_relay_hub_release_min_gap_days=_parse_frac(
            raw, "staple_relay_hub_release_min_gap_days", "1"
        ),
        commercial_emergency_stock_days=_parse_frac(
            raw, "commercial_emergency_stock_days", "2"
        ),
        commercial_emergency_target_stock_days=_parse_frac(
            raw, "commercial_emergency_target_stock_days", "4"
        ),
        commercial_origin_min_reserve_days=_parse_frac(
            raw, "commercial_origin_min_reserve_days", "12"
        ),
        commercial_route_cooldown_ticks=commercial_cooldown,
    )


@dataclass(frozen=True)
class _LoadCandidate:
    priority_tier: int
    urgency_score: Fraction
    good_id: str
    max_units: int
    unit_space: Fraction
    margin_mode: int
    is_emergency: bool
    is_critical_staple: bool = False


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
        self._commercial_cooldown_until: dict[str, int] = {}
        self._last_plan_tier1_goods: set[str] = set()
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
            "commercial_cooldown_until": dict(self._commercial_cooldown_until),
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
        ccu = state.get("commercial_cooldown_until", {})
        if isinstance(ccu, Mapping):
            self._commercial_cooldown_until = {str(k): int(v) for k, v in ccu.items()}
        else:
            self._commercial_cooldown_until = {}
        self.total_trips = int(state.get("total_trips", 0))
        self.total_units_moved_raw = int(state.get("total_units_moved_raw", 0))
        self.emergency_trips = int(state.get("emergency_trips", 0))
        self.emergency_units_moved_raw = int(state.get("emergency_units_moved_raw", 0))

    def _stock_bundle(
        self, world: MultiCityWorld, port_id: str, good_id: str
    ) -> tuple[Fraction, Quantity, Fraction, Fraction]:
        city = world.get_city(port_id)
        qty = city.city_warehouse.quantity_of(good_id)
        ref = city.market.pricing_reference_rate.consumption_of(good_id)
        real_cons = city.market.daily_consumption.consumption_of(good_id)
        if ref <= 0:
            return INFINITE_STOCK_DAYS, qty, Fraction(0, 1), real_cons
        return qty.to_fraction() / ref, qty, ref, real_cons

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

    def _check_margin(self, cost_raw: int, rev_raw: int, margin_mode: int) -> bool:
        if cost_raw <= 0:
            return False
        if margin_mode == _MARGIN_EXEMPT:
            return True
        if margin_mode == _MARGIN_LOW_ABSORB:
            return (
                rev_raw * BPS_DENOM
                >= cost_raw * self._config.low_relief_max_loss_ratio_bps
            )
        if margin_mode == _MARGIN_GLUT_ABSORB:
            return (
                rev_raw * BPS_DENOM
                >= cost_raw * self._config.glut_max_loss_ratio_bps
            )
        min_bps = max(0, self._config.min_margin_ratio_bps)
        return (
            rev_raw > cost_raw
            and (rev_raw - cost_raw) * BPS_DENOM >= cost_raw * min_bps
        )

    def _quote_round_trip(
        self,
        orig_market: Any,
        dest_market: Any,
        good_id: str,
        units: int,
        qty_scale: int,
        counterparty: Any,
    ) -> tuple[int, int] | None:
        if units <= 0:
            return None
        try:
            qty_obj = Quantity(raw=units * qty_scale, scale=qty_scale)
            q_buy = orig_market.quote_buy(good_id, qty_obj, counterparty=counterparty)
            q_sell = dest_market.quote_sell(good_id, qty_obj, counterparty=counterparty)
            cost_raw = -q_buy.counterparty_net_cash_delta.raw
            rev_raw = q_sell.counterparty_net_cash_delta.raw
            return cost_raw, rev_raw
        except Exception:
            return None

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

    def _relay_pair_intel(
        self,
        world: MultiCityWorld,
        current_port_id: str,
        other_port_id: str,
    ) -> None:
        """O(1) 駐站情報接力：僅將對岸牙行既有 `observed_tick > 0` 快照同步至本港牙行。"""
        if not self._config.intel_relay_enabled or current_port_id == other_port_id:
            return
        broker = world.intel_sync_hook
        if broker is None:
            return
        port_ledgers = getattr(broker, "_port_ledgers", None)
        if not isinstance(port_ledgers, dict):
            return
        other_ledger = port_ledgers.get(other_port_id)
        if not isinstance(other_ledger, dict):
            return
        other_snap = other_ledger.get(other_port_id)
        if other_snap is None or other_snap.observed_tick <= 0:
            return
        cur_ledger = port_ledgers.setdefault(current_port_id, {})
        existing = cur_ledger.get(other_port_id)
        if existing is None or other_snap.observed_tick > existing.observed_tick:
            cur_ledger[other_port_id] = other_snap
            prune = getattr(broker, "_prune_chalkboard_on_snapshot", None)
            if callable(prune):
                prune(current_port_id, other_port_id, other_snap.observed_tick)

    def _plan_loads(
        self,
        world: MultiCityWorld,
        origin_id: str,
        dest_id: str,
        fleet: Fleet,
        tick_idx: int = 0,
    ) -> tuple[list[tuple[str, int]], bool]:
        """G36B 極限斷貨救急（米鹽 < 6 天／商業品 < 2 天＋冷卻）＋ 米鹽雙品 8 大樞紐防斷糧中繼＋兩輪公平混裝。"""
        cfg = self._config
        orig_city = world.get_city(origin_id)
        dest_city = world.get_city(dest_id)
        q_scale = world.config.qty_scale
        m_scale = world.config.money_scale
        cash_raw = world.ledger.balance_of(fleet.owner_account).raw
        min_safe_cash_raw = Money.from_fraction(
            cfg.min_safe_cash, m_scale, rounding=MoneyRounding.CITY_RECEIVES
        ).raw
        glut_loss_cash_raw = Money.from_fraction(
            cfg.glut_loss_absorption_cash, m_scale, rounding=MoneyRounding.CITY_RECEIVES
        ).raw
        if cash_raw <= min_safe_cash_raw:
            return [], False

        free_space = fleet.remaining_cargo_space(
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_space=world.config.default_good_cargo_space,
        )
        if free_space <= 0:
            return [], False

        emergency_set = set(cfg.emergency_goods)
        staple_relay_set = set(cfg.staple_relay_goods)
        pure_ind_set = set(cfg.pure_industrial_goods)
        general_hub_set = set(cfg.hub_relay_ports)
        hub_set = set(cfg.staple_relay_hub_ports)
        orig_is_hub = origin_id in hub_set
        dest_is_hub = dest_id in hub_set
        cd_key = f"{fleet.owner_account.entity_id}|{dest_id}"
        commercial_on_cooldown = (
            tick_idx > 0
            and tick_idx < self._commercial_cooldown_until.get(cd_key, 0)
        )
        gap_tiebreak_div = Fraction(GAP_TIEBREAK_DIVISOR, 1)
        seen_goods: set[str] = set()
        candidates: list[_LoadCandidate] = []

        for gid in cfg.allowed_goods:
            if gid in seen_goods or gid in FORBIDDEN_GOODS:
                continue
            seen_goods.add(gid)
            if gid not in orig_city.tracked_goods or gid not in dest_city.tracked_goods:
                continue

            is_staple_relay = gid in staple_relay_set

            orig_days, orig_qty, orig_ref, _ = self._stock_bundle(world, origin_id, gid)
            dest_days, dest_qty, dest_ref, dest_real_cons = self._stock_bundle(
                world, dest_id, gid
            )
            if orig_ref <= 0 or dest_ref <= 0:
                continue

            orig_qty_frac = orig_qty.to_fraction()
            dest_qty_frac = dest_qty.to_fraction()
            gap_days = orig_days - dest_days

            priority_tier = -1
            urgency_score = Fraction(0, 1)
            needed_units = 0
            avail_units = 0
            margin_mode = _MARGIN_POSITIVE
            is_emergency = False
            is_critical_staple = False

            if is_staple_relay:
                # 條件 1（米鹽）：極限斷貨救急（目的港有實耗且庫存 < emergency_stock_days）
                if dest_real_cons > 0 and dest_days < cfg.emergency_stock_days:
                    if (
                        dest_is_hub
                        and orig_days > cfg.staple_relay_hub_origin_min_days
                    ):
                        # 1a：產地/富餘港 -> 缺糧樞紐港（米鹽直接補至樞紐目標水位 12 天，出發港保留 >= 9 天）
                        needed_units = _ceil_fraction_to_int(
                            dest_ref * cfg.staple_relay_hub_target_days - dest_qty_frac
                        )
                        avail_units = int(
                            orig_qty_frac
                            - orig_ref * cfg.staple_relay_hub_origin_reserve_days
                        )
                        if needed_units > 0 and avail_units > 0:
                            priority_tier = 0
                            margin_mode = _MARGIN_EXEMPT
                            is_emergency = True
                            is_critical_staple = dest_days < cfg.critical_staple_exempt_days
                            urgency_score = (
                                cfg.emergency_stock_days - dest_days
                            ) + gap_days / gap_tiebreak_div
                    elif (
                        orig_is_hub
                        and orig_days > cfg.staple_relay_hub_release_floor_days
                        and orig_days > dest_days + cfg.staple_relay_hub_release_min_gap_days
                    ):
                        # 1b：樞紐放糧救急（樞紐港最低可釋放至 5 天底線以救援二跳離島）
                        needed_units = _ceil_fraction_to_int(
                            dest_real_cons * cfg.emergency_target_stock_days - dest_qty_frac
                        )
                        avail_units = int(
                            orig_qty_frac
                            - orig_ref * cfg.staple_relay_hub_release_floor_days
                        )
                        if needed_units > 0 and avail_units > 0:
                            priority_tier = 0
                            margin_mode = _MARGIN_EXEMPT
                            is_emergency = True
                            is_critical_staple = dest_days < cfg.critical_staple_exempt_days
                            urgency_score = (
                                cfg.emergency_stock_days - dest_days
                            ) + gap_days / gap_tiebreak_div
                    elif orig_days > max(
                        cfg.origin_min_reserve_days,
                        dest_days + cfg.low_relief_origin_gap_days,
                    ):
                        # 1c：一般米鹽極限救急（出發港保留 >= 8 天）
                        needed_units = _ceil_fraction_to_int(
                            dest_real_cons * cfg.emergency_target_stock_days - dest_qty_frac
                        )
                        avail_units = int(
                            orig_qty_frac - orig_ref * cfg.origin_min_reserve_days
                        )
                        if needed_units > 0 and avail_units > 0:
                            priority_tier = 0
                            margin_mode = (
                                _MARGIN_EXEMPT
                                if gid in emergency_set
                                else _MARGIN_POSITIVE
                            )
                            is_emergency = True
                            is_critical_staple = (
                                dest_days < cfg.critical_staple_exempt_days
                            )
                            urgency_score = (
                                cfg.emergency_stock_days - dest_days
                            ) + gap_days / gap_tiebreak_div
            else:
                # 條件 1（商業/工程非民生品）：收斂至 <2 天急救、補至 4 天、起運保留 12 天且嚴格正毛利（僅此項受商業冷卻約束）
                if (
                    (not commercial_on_cooldown)
                    and dest_real_cons > 0
                    and dest_days < cfg.commercial_emergency_stock_days
                    and orig_days
                    > max(
                        cfg.commercial_origin_min_reserve_days,
                        dest_days + cfg.low_relief_origin_gap_days,
                    )
                ):
                    needed_units = _ceil_fraction_to_int(
                        dest_real_cons * cfg.commercial_emergency_target_stock_days
                        - dest_qty_frac
                    )
                    avail_units = int(
                        orig_qty_frac - orig_ref * cfg.commercial_origin_min_reserve_days
                    )
                    if needed_units > 0 and avail_units > 0:
                        priority_tier = 1
                        margin_mode = _MARGIN_POSITIVE
                        is_emergency = True
                        is_critical_staple = False
                        urgency_score = (
                            cfg.commercial_emergency_stock_days - dest_days
                        ) + gap_days / gap_tiebreak_div

            # 條件 2：米鹽雙品樞紐備糧（僅限 rice/salt，dest 為樞紐且 < 10 天，出發港 > 11 天）
            if (
                priority_tier < 0
                and is_staple_relay
                and dest_is_hub
                and dest_days < cfg.staple_relay_hub_trigger_days
                and orig_days > cfg.staple_relay_hub_origin_min_days
            ):
                needed_units = _ceil_fraction_to_int(
                    dest_ref * cfg.staple_relay_hub_target_days - dest_qty_frac
                )
                avail_units = int(
                    orig_qty_frac
                    - orig_ref * cfg.staple_relay_hub_origin_reserve_days
                )
                if needed_units > 0 and avail_units > 0:
                    priority_tier = 2
                    margin_mode = _MARGIN_EXEMPT
                    is_emergency = False
                    is_critical_staple = False
                    urgency_score = (
                        cfg.staple_relay_hub_trigger_days - dest_days
                    ) + gap_days / gap_tiebreak_div

            # 條件 3（G43-P8 回程消庫存洩洪）：一般貨 > 25 天／特產 > 24 天且兩港庫存天數差 >= 8 天，不受商業冷卻阻擋
            if priority_tier < 0:
                is_pure_ind = gid in pure_ind_set
                dest_is_general_hub = dest_id in general_hub_set
                ind_blocked = (
                    is_pure_ind
                    and dest_real_cons <= 0
                    and (
                        (not dest_is_general_hub)
                        or dest_days >= cfg.hub_industrial_relay_cap_days
                    )
                )
                if not ind_blocked:
                    is_orig_spec = orig_city.market.is_specialty(gid)
                    glut_trigger = (
                        cfg.high_glut_specialty_trigger_days
                        if is_orig_spec
                        else cfg.high_glut_trigger_days
                    )
                    if orig_days > glut_trigger and gap_days >= cfg.min_relay_gap_days:
                        harm_ref = (orig_ref * dest_ref) / (orig_ref + dest_ref)
                        transfer_frac = harm_ref * gap_days * cfg.glut_relay_gap_ratio
                        needed_units = _ceil_fraction_to_int(transfer_frac)
                        if is_pure_ind and dest_real_cons <= 0 and dest_is_general_hub:
                            cap_ind_u = _ceil_fraction_to_int(
                                dest_ref * cfg.hub_industrial_relay_cap_days
                                - dest_qty_frac
                            )
                            needed_units = min(needed_units, max(0, cap_ind_u))
                        avail_units = int(
                            orig_qty_frac - orig_ref * cfg.origin_min_reserve_days
                        )
                        if needed_units > 0 and avail_units > 0:
                            priority_tier = 3
                            margin_mode = (
                                _MARGIN_GLUT_ABSORB
                                if cash_raw > glut_loss_cash_raw
                                else _MARGIN_POSITIVE
                            )
                            is_emergency = False
                            is_critical_staple = False
                            urgency_score = gap_days

            if priority_tier < 0 or needed_units <= 0 or avail_units <= 0:
                continue

            max_units = min(needed_units, avail_units)
            if max_units <= 0:
                continue

            unit_space = world.config.per_good_cargo_spaces.get(
                gid, world.config.default_good_cargo_space
            )
            if unit_space <= 0:
                unit_space = Fraction(1, 1)
            cap_units = int(free_space // unit_space)
            if cap_units <= 0:
                continue

            probe_units = self._max_affordable_units(
                orig_city.market,
                gid,
                min(max_units, cap_units),
                cash_raw,
                q_scale,
                fleet.owner_account,
            )
            if probe_units <= 0:
                continue

            if margin_mode != _MARGIN_EXEMPT:
                rt = self._quote_round_trip(
                    orig_city.market,
                    dest_city.market,
                    gid,
                    probe_units,
                    q_scale,
                    fleet.owner_account,
                )
                if rt is None or not self._check_margin(rt[0], rt[1], margin_mode):
                    pass1_cap = max(
                        1,
                        int((free_space * cfg.first_pass_max_cargo_ratio) // unit_space),
                    )
                    small_u = min(probe_units, pass1_cap)
                    if small_u >= probe_units:
                        continue
                    rt_small = self._quote_round_trip(
                        orig_city.market,
                        dest_city.market,
                        gid,
                        small_u,
                        q_scale,
                        fleet.owner_account,
                    )
                    if rt_small is None or not self._check_margin(
                        rt_small[0], rt_small[1], margin_mode
                    ):
                        continue

            candidates.append(
                _LoadCandidate(
                    priority_tier=priority_tier,
                    urgency_score=urgency_score,
                    good_id=gid,
                    max_units=max_units,
                    unit_space=unit_space,
                    margin_mode=margin_mode,
                    is_emergency=is_emergency,
                    is_critical_staple=is_critical_staple,
                )
            )

        if not candidates:
            return [], False

        candidates.sort(
            key=lambda c: (
                c.priority_tier,
                0 if c.good_id in ("rice", "salt") else 1,
                -c.urgency_score,
                c.good_id,
            )
        )

        rem_space = free_space
        rem_cash_raw = cash_raw
        planned: dict[str, tuple[int, int]] = {}

        # 第一輪：候選 >= 2 項時，單品上限 35% 艙容防止單貨壟斷（Tier 0 米鹽救急豁免）
        if len(candidates) >= 2:
            pass1_space_cap = free_space * cfg.first_pass_max_cargo_ratio
            for cand in candidates:
                if rem_space <= 0 or rem_cash_raw <= 0:
                    break
                eff_space = (
                    rem_space
                    if (cand.priority_tier == 0 and cand.good_id in ("rice", "salt"))
                    or rem_space < pass1_space_cap
                    else pass1_space_cap
                )
                cap_u = min(cand.max_units, int(eff_space // cand.unit_space))
                buy_u = self._max_affordable_units(
                    orig_city.market,
                    cand.good_id,
                    cap_u,
                    rem_cash_raw,
                    q_scale,
                    fleet.owner_account,
                )
                if buy_u <= 0:
                    continue
                rt = self._quote_round_trip(
                    orig_city.market,
                    dest_city.market,
                    cand.good_id,
                    buy_u,
                    q_scale,
                    fleet.owner_account,
                )
                if rt is None or not self._check_margin(rt[0], rt[1], cand.margin_mode):
                    continue
                cost_raw = rt[0]
                if cost_raw > rem_cash_raw:
                    continue
                planned[cand.good_id] = (buy_u, cost_raw)
                rem_cash_raw -= cost_raw
                rem_space -= Fraction(buy_u, 1) * cand.unit_space

        # 第二輪：依相同優先序補滿剩餘艙容與需求上限
        for cand in candidates:
            if rem_space <= 0 or rem_cash_raw <= 0:
                break
            already_u, already_cost_raw = planned.get(cand.good_id, (0, 0))
            extra_need = cand.max_units - already_u
            if extra_need <= 0:
                continue
            extra_cap = int(rem_space // cand.unit_space)
            target_total = already_u + min(extra_need, extra_cap)
            if target_total <= already_u:
                continue
            budget_raw = rem_cash_raw + already_cost_raw
            new_total = self._max_affordable_units(
                orig_city.market,
                cand.good_id,
                target_total,
                budget_raw,
                q_scale,
                fleet.owner_account,
            )
            if new_total <= already_u:
                continue
            rt = self._quote_round_trip(
                orig_city.market,
                dest_city.market,
                cand.good_id,
                new_total,
                q_scale,
                fleet.owner_account,
            )
            if rt is None or not self._check_margin(rt[0], rt[1], cand.margin_mode):
                continue
            new_cost_raw = rt[0]
            if new_cost_raw > budget_raw:
                continue
            planned[cand.good_id] = (new_total, new_cost_raw)
            rem_cash_raw = budget_raw - new_cost_raw
            rem_space -= Fraction(new_total - already_u, 1) * cand.unit_space

        picks: list[tuple[str, int]] = []
        tier1_goods: set[str] = set()
        total_units = 0
        is_emergency_trip = False
        has_critical_staple = False
        for cand in candidates:
            entry = planned.get(cand.good_id)
            if entry is None or entry[0] <= 0:
                continue
            picks.append((cand.good_id, entry[0]))
            if cand.priority_tier == 1:
                tier1_goods.add(cand.good_id)
            total_units += entry[0]
            if cand.is_emergency:
                is_emergency_trip = True
            if cand.is_critical_staple:
                has_critical_staple = True

        self._last_plan_tier1_goods = tier1_goods

        if not picks:
            return [], False

        # 防蚊子船門檻：總件數 < min_dispatch_units（20）且不含 < 4 天米鹽危急斷糧時留港待命
        if total_units < cfg.min_dispatch_units and not has_critical_staple:
            return [], False

        return picks, is_emergency_trip

    def _dest_has_urgent_dispatch(self, world: MultiCityWorld, dest_id: str) -> bool:
        """對岸有米鹽急缺（< 6 天）／樞紐米鹽備糧（< 9 天）或非民生品急缺（< 2 天）時為緊急。"""
        cfg = self._config
        dest_city = world.get_city(dest_id)
        staple_relay_set = set(cfg.staple_relay_goods)
        dest_is_hub = dest_id in set(cfg.staple_relay_hub_ports)
        seen: set[str] = set()
        for gid in cfg.allowed_goods:
            if gid in seen or gid in FORBIDDEN_GOODS:
                continue
            seen.add(gid)
            if gid not in dest_city.tracked_goods:
                continue
            d_days, _, d_ref, d_real_cons = self._stock_bundle(world, dest_id, gid)
            if d_ref <= 0:
                continue
            if gid in staple_relay_set:
                if d_real_cons > 0 and d_days < cfg.emergency_stock_days:
                    return True
                if dest_is_hub and d_days < cfg.staple_relay_hub_trigger_days:
                    return True
            elif d_real_cons > 0 and d_days < cfg.commercial_emergency_stock_days:
                return True
        return False

    def handle_docked_fleet(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        tick_idx: int,
    ) -> bool:
        """處理單支停港官督漕船（O(1) 雙港判定＋情報接力）；回傳是否已處理（不落入 trader_ai）。"""
        from silver_sim.fleet import fleet_buy_from_market

        tid = fleet.owner_account.entity_id
        if not self.handles_trader_id(tid):
            return False

        pair = self._trader_routes[tid]
        if port_id == pair[0]:
            dest_id = pair[1]
        elif port_id == pair[1]:
            dest_id = pair[0]
        else:
            dest_id = pair[0]

        # O(1) 駐站情報接力（僅轉遞對岸既有 observed_tick > 0 快照）
        self._relay_pair_intel(world, port_id, dest_id)

        if fleet.is_repairing(tick_idx):
            return True
        if tick_idx < fleet.earliest_departure_tick(
            world.config.port_min_stay_ticks + self._config.extra_port_stay_ticks
        ):
            return True
        if tick_idx < self._next_action_tick.get(fleet.fleet_id, 0):
            return True

        # 1. 抵港先行全額按正規市場售出隨船物資
        if fleet.cargo_hold.list_goods():
            self._sell_all_allowed_at_port(world, fleet, port_id)

        # 1.5. 進港自動船塢維修（防紅燈禁航永久卡死）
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

        # 2. 評估 G36B 極限救急＋米鹽樞紐備糧放糧＋商業品冷卻收斂＋兩輪公平混裝（Tier 3 洩洪不受冷卻阻擋亦不觸發冷卻）
        picks, is_emergency_trip = self._plan_loads(
            world, port_id, dest_id, fleet, tick_idx=tick_idx
        )
        tier1_goods = set(self._last_plan_tier1_goods)
        loaded_any = False
        dispatched_commercial = False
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
                    if gid in tier1_goods:
                        dispatched_commercial = True
                    self.total_units_moved_raw += receipt.quote.quantity.raw
                    if is_emergency_trip:
                        self.emergency_units_moved_raw += receipt.quote.quantity.raw
            except Exception:
                continue

        # 3. 若已裝貨直接起航對岸；無貨時僅於對岸確有可裝救急／米鹽中繼貨單時才空船折返
        if loaded_any:
            self._idle_pending_return.pop(fleet.fleet_id, None)
        else:
            rev_picks, _ = self._plan_loads(
                world, dest_id, port_id, fleet, tick_idx=tick_idx
            )
            if not rev_picks:
                self._idle_pending_return.pop(fleet.fleet_id, None)
                self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                    1, self._config.idle_recheck_ticks
                )
                return True
            self._idle_pending_return.pop(fleet.fleet_id, None)

        try:
            world.depart_fleet_with_hooks(
                fleet_id=fleet.fleet_id,
                destination_port_id=dest_id,
                current_tick=tick_idx,
            )
            self.total_trips += 1
            if is_emergency_trip and loaded_any:
                self.emergency_trips += 1
            if dispatched_commercial and self._config.commercial_route_cooldown_ticks > 0:
                cd_key = f"{tid}|{dest_id}"
                self._commercial_cooldown_until[cd_key] = (
                    tick_idx + self._config.commercial_route_cooldown_ticks
                )
            self._next_action_tick[fleet.fleet_id] = tick_idx + 1
        except Exception:
            self._next_action_tick[fleet.fleet_id] = tick_idx + max(
                1, self._config.idle_recheck_ticks
            )
        return True
