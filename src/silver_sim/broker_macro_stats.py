"""G9C 雙邊核心日終宏觀統計引擎（18 所港口牙行公簿 ＋ 1 本玩家本號獨家私簿 ＝ 19 軌）。

設計鐵律：
1. 100% 純整數／Fraction 零浮點運算，對 AI 散商、市場價格與世界 RNG 零干擾。
2. 嚴格剔除 observed_tick == 0 之開局冷啟動假種子；無真實觀測港時以哨兵 -1 記槽且不遞增分母。
3. 僅於每日日終結算 Step 11 單次取樣，advance_tick() 每小時熱路徑零開銷。
4. 動態讀取全海圖海港清單與 active_in_simulation 活躍商品清單，嚴禁硬編碼港數或貨數。
5. 定長環形緩衝區搭配 O(1) 滑動累加器，支援 current / days_30 / days_360 / all_time 四週期查詢。
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING, Any

from silver_sim.broker_intel import BrokerIntelNetwork, owner_book_key
from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.fleet import FleetStatus
from silver_sim.ledger import AccountId, AccountType

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld

NO_SAMPLE_SENTINEL: int = -1
PORT_BOOK_PREFIX: str = "port:"
PLAYER_BOOK_ID: str = "owner:player"

PERIOD_CURRENT: str = "current"
PERIOD_DAYS_30: str = "days_30"
PERIOD_DAYS_360: str = "days_360"
PERIOD_ALL_TIME: str = "all_time"
VALID_PERIODS: tuple[str, ...] = (
    PERIOD_CURRENT,
    PERIOD_DAYS_30,
    PERIOD_DAYS_360,
    PERIOD_ALL_TIME,
)

BPS_SCALE: int = 10000
PCT_SCALE: int = 100
DEFAULT_SHORT_WINDOW_DAYS: int = 30
DEFAULT_LONG_WINDOW_DAYS: int = 360
DEFAULT_STALE_AGE_DAYS: int = 15
DEFAULT_PLAYER_ENTITY_ID: str = "player"


def port_book_id(city_id: str) -> str:
    """回傳指定海港牙行公簿之帳本鍵。"""
    return f"{PORT_BOOK_PREFIX}{city_id}"


def _div_half_up_int(num: int, den: int) -> int:
    """純整數 HALF_UP（遠離零四捨五入），den 必須 > 0。"""
    if den <= 0:
        raise ValueError(f"den must be > 0, got {den}")
    half = den // 2
    if num >= 0:
        return (num + half) // den
    return -((-num + half) // den)


def _frac_to_raw_half_up(value: Fraction, scale: int) -> int:
    """將 Fraction 以 HALF_UP 四捨五入換算為指定 scale 之純整數 raw。"""
    return _div_half_up_int(value.numerator * scale, value.denominator)


def _resolve_cargo_space(world: MultiCityWorld, good_id: str) -> Fraction:
    """讀取商品佔艙格數（未覆寫時取世界預設值）。"""
    sp = world.config.per_good_cargo_spaces.get(good_id)
    if sp is not None and sp > 0:
        return sp
    return world.config.default_good_cargo_space


@dataclass
class GoodRingSeries:
    """單一 (book_id, good_id) 之定長環形價格緩衝區與 O(1) 滑動累加器。"""

    long_window_days: int
    ring_price_raw: list[int] = field(default_factory=list)
    head_idx: int = 0
    recorded_days: int = 0
    rolling_sum_short_raw: int = 0
    rolling_valid_days_short: int = 0
    rolling_sum_long_raw: int = 0
    rolling_valid_days_long: int = 0
    all_time_sum_raw: int = 0
    all_time_valid_days: int = 0
    last_price_raw: int = NO_SAMPLE_SENTINEL

    def __post_init__(self) -> None:
        if not self.ring_price_raw:
            self.ring_price_raw = [NO_SAMPLE_SENTINEL] * self.long_window_days
        elif len(self.ring_price_raw) != self.long_window_days:
            raise ValueError(
                f"ring_price_raw length {len(self.ring_price_raw)} != {self.long_window_days}"
            )

    def push(self, price_raw: int, short_window_days: int) -> None:
        """日終 O(1) 推進一槽（無樣本傳入 NO_SAMPLE_SENTINEL = -1）。"""
        long_w = self.long_window_days
        if self.recorded_days >= long_w:
            old_long = self.ring_price_raw[self.head_idx]
            if old_long >= 0:
                self.rolling_sum_long_raw -= old_long
                self.rolling_valid_days_long -= 1

        if self.recorded_days >= short_window_days:
            idx_short = (self.head_idx - short_window_days) % long_w
            old_short = self.ring_price_raw[idx_short]
            if old_short >= 0:
                self.rolling_sum_short_raw -= old_short
                self.rolling_valid_days_short -= 1

        val = price_raw if price_raw >= 0 else NO_SAMPLE_SENTINEL
        self.ring_price_raw[self.head_idx] = val
        self.last_price_raw = val

        if val >= 0:
            self.rolling_sum_short_raw += val
            self.rolling_valid_days_short += 1
            self.rolling_sum_long_raw += val
            self.rolling_valid_days_long += 1
            self.all_time_sum_raw += val
            self.all_time_valid_days += 1

        self.head_idx = (self.head_idx + 1) % long_w
        self.recorded_days += 1

    def query_average(self, period: str) -> tuple[bool, int, int]:
        """回傳 (has_data, avg_price_raw, valid_days)。"""
        if period == PERIOD_CURRENT:
            if self.last_price_raw >= 0:
                return True, self.last_price_raw, 1
            return False, NO_SAMPLE_SENTINEL, 0
        if period == PERIOD_DAYS_30:
            if self.rolling_valid_days_short > 0:
                return (
                    True,
                    _div_half_up_int(
                        self.rolling_sum_short_raw, self.rolling_valid_days_short
                    ),
                    self.rolling_valid_days_short,
                )
            return False, NO_SAMPLE_SENTINEL, 0
        if period == PERIOD_DAYS_360:
            if self.rolling_valid_days_long > 0:
                return (
                    True,
                    _div_half_up_int(
                        self.rolling_sum_long_raw, self.rolling_valid_days_long
                    ),
                    self.rolling_valid_days_long,
                )
            return False, NO_SAMPLE_SENTINEL, 0
        if period == PERIOD_ALL_TIME:
            if self.all_time_valid_days > 0:
                return (
                    True,
                    _div_half_up_int(self.all_time_sum_raw, self.all_time_valid_days),
                    self.all_time_valid_days,
                )
            return False, NO_SAMPLE_SENTINEL, 0
        raise ValueError(f"Unsupported macro stats period: {period!r}")

    def export_state(self) -> dict[str, Any]:
        return {
            "ring_price_raw": list(self.ring_price_raw),
            "head_idx": self.head_idx,
            "recorded_days": self.recorded_days,
            "rolling_sum_short_raw": self.rolling_sum_short_raw,
            "rolling_valid_days_short": self.rolling_valid_days_short,
            "rolling_sum_long_raw": self.rolling_sum_long_raw,
            "rolling_valid_days_long": self.rolling_valid_days_long,
            "all_time_sum_raw": self.all_time_sum_raw,
            "all_time_valid_days": self.all_time_valid_days,
            "last_price_raw": self.last_price_raw,
        }

    @classmethod
    def from_state(cls, raw: Mapping[str, Any], long_window_days: int) -> GoodRingSeries:
        ring = [int(v) for v in raw.get("ring_price_raw", [])]
        if len(ring) != long_window_days:
            raise ValueError(
                f"Saved ring_price_raw length {len(ring)} != {long_window_days}"
            )
        return cls(
            long_window_days=long_window_days,
            ring_price_raw=ring,
            head_idx=int(raw.get("head_idx", 0)),
            recorded_days=int(raw.get("recorded_days", 0)),
            rolling_sum_short_raw=int(raw.get("rolling_sum_short_raw", 0)),
            rolling_valid_days_short=int(raw.get("rolling_valid_days_short", 0)),
            rolling_sum_long_raw=int(raw.get("rolling_sum_long_raw", 0)),
            rolling_valid_days_long=int(raw.get("rolling_valid_days_long", 0)),
            all_time_sum_raw=int(raw.get("all_time_sum_raw", 0)),
            all_time_valid_days=int(raw.get("all_time_valid_days", 0)),
            last_price_raw=int(raw.get("last_price_raw", NO_SAMPLE_SENTINEL)),
        )


@dataclass(frozen=True)
class _PortGoodObservation:
    port_id: str
    is_live: bool
    observed_tick: int
    price_raw: int
    stock_raw: int
    daily_cons_raw: int
    daily_prod_raw: int
    urgent_shortfall_raw: int


class BrokerMacroStatsEngine:
    """18 港牙行公簿＋玩家本號私簿之純整數日終宏觀統計引擎。"""

    def __init__(
        self,
        *,
        city_ids: Iterable[str],
        active_goods: Iterable[str],
        short_window_days: int = DEFAULT_SHORT_WINDOW_DAYS,
        long_window_days: int = DEFAULT_LONG_WINDOW_DAYS,
        stale_age_days: int = DEFAULT_STALE_AGE_DAYS,
        player_id: str = DEFAULT_PLAYER_ENTITY_ID,
    ) -> None:
        if short_window_days < 1:
            raise ValueError(f"short_window_days must be >= 1, got {short_window_days}")
        if long_window_days < short_window_days:
            raise ValueError(
                f"long_window_days ({long_window_days}) must be >= short_window_days ({short_window_days})"
            )
        if stale_age_days < 1:
            raise ValueError(f"stale_age_days must be >= 1, got {stale_age_days}")

        self._city_ids: tuple[str, ...] = tuple(sorted(set(city_ids)))
        self._active_goods: tuple[str, ...] = tuple(active_goods)
        self._short_window_days = int(short_window_days)
        self._long_window_days = int(long_window_days)
        self._stale_age_days = int(stale_age_days)
        self._player_id = player_id
        self._player_account = AccountId(AccountType.PLAYER, player_id)
        self._last_recorded_day: int = NO_SAMPLE_SENTINEL
        self._last_recorded_tick: int = NO_SAMPLE_SENTINEL

        self._book_ids: tuple[str, ...] = tuple(
            [port_book_id(cid) for cid in self._city_ids] + [PLAYER_BOOK_ID]
        )
        self._series: dict[str, dict[str, GoodRingSeries]] = {}
        self._init_empty_series()

    def _init_empty_series(self) -> None:
        self._series.clear()
        for bid in self._book_ids:
            self._series[bid] = {
                gid: GoodRingSeries(long_window_days=self._long_window_days)
                for gid in self._active_goods
            }

    @property
    def short_window_days(self) -> int:
        return self._short_window_days

    @property
    def long_window_days(self) -> int:
        return self._long_window_days

    @property
    def stale_age_days(self) -> int:
        return self._stale_age_days

    @property
    def city_ids(self) -> tuple[str, ...]:
        return self._city_ids

    @property
    def active_goods(self) -> tuple[str, ...]:
        return self._active_goods

    @property
    def book_ids(self) -> tuple[str, ...]:
        return self._book_ids

    @property
    def last_recorded_day(self) -> int:
        return self._last_recorded_day

    @property
    def last_recorded_tick(self) -> int:
        return self._last_recorded_tick

    def _player_account_ref(self) -> AccountId:
        return self._player_account

    def _player_live_ports(self, world: MultiCityWorld) -> set[str]:
        """玩家一級在場視野：有我方停泊船隊或已設本號商棧之海港集合。"""
        live: set[str] = set()
        for fl in world.fleet_registry.list_fleets():
            if (
                fl.owner_account == self._player_account
                and fl.status is FleetStatus.DOCKED
                and fl.current_port_id is not None
            ):
                live.add(fl.current_port_id)
        for cid in self._city_ids:
            if world.get_player_warehouse(cid, self._player_id) is not None:
                live.add(cid)
        return live

    def _broker_network(self, world: MultiCityWorld) -> BrokerIntelNetwork | None:
        hook = world.intel_sync_hook
        if isinstance(hook, BrokerIntelNetwork):
            return hook
        return None

    def _known_snapshot_map(
        self, world: MultiCityWorld, book_id: str
    ) -> tuple[set[str], dict[str, Any]]:
        """回傳 (live_ports, filtered_mailbag_snapshots_with_tick_gt_0)。"""
        bi = self._broker_network(world)
        if book_id == PLAYER_BOOK_ID:
            live_ports = self._player_live_ports(world)
            snaps: dict[str, Any] = {}
            if bi is not None:
                raw_snaps = bi.owner_ledger_snapshot(self._player_account)
                for cid, snap in raw_snaps.items():
                    if cid in live_ports:
                        continue
                    if snap is not None and snap.observed_tick > 0:
                        snaps[cid] = snap
            return live_ports, snaps

        if book_id.startswith(PORT_BOOK_PREFIX):
            own_cid = book_id[len(PORT_BOOK_PREFIX) :]
            live_ports = {own_cid} if own_cid in self._city_ids else set()
            snaps = {}
            if bi is not None and own_cid in self._city_ids:
                raw_snaps = bi.port_ledger_snapshot(own_cid)
                for cid, snap in raw_snaps.items():
                    if cid in live_ports:
                        continue
                    if snap is not None and snap.observed_tick > 0:
                        snaps[cid] = snap
            return live_ports, snaps

        raise ValueError(f"Unknown broker macro stats book_id: {book_id!r}")

    def _collect_live_port_good(
        self, world: MultiCityWorld, cid: str, gid: str, current_tick: int
    ) -> _PortGoodObservation | None:
        city = world.get_city(cid)
        market = city.market
        price_model: Any = market._price_model  # noqa: SLF001
        if gid not in price_model._profiles:  # noqa: SLF001
            return None
        money_scale = world.config.money_scale
        qty_scale = world.config.qty_scale
        price_raw = _frac_to_raw_half_up(market.current_price(gid), money_scale)
        stock_raw = city.city_warehouse.quantity_of(gid).raw
        cons_raw = _frac_to_raw_half_up(
            market.daily_consumption.consumption_of(gid), qty_scale
        )
        prod_frac = city.active_daily_production_by_good.get(gid, Fraction(0))
        prod_raw = _frac_to_raw_half_up(prod_frac, qty_scale)
        urgent_raw = 0
        for order in city.buy_order_book.active_orders_for_good(gid, market):
            urgent_raw += order.remaining_qty.raw
        return _PortGoodObservation(
            port_id=cid,
            is_live=True,
            observed_tick=current_tick,
            price_raw=price_raw,
            stock_raw=stock_raw,
            daily_cons_raw=cons_raw,
            daily_prod_raw=prod_raw,
            urgent_shortfall_raw=urgent_raw,
        )

    def _collect_snapshot_port_good(
        self,
        world: MultiCityWorld,
        cid: str,
        snap: Any,
        gid: str,
    ) -> _PortGoodObservation | None:
        money_scale = world.config.money_scale
        qty_scale = world.config.qty_scale
        if gid not in snap.price_model._profiles:  # noqa: SLF001
            return None
        price_frac = snap.current_price(gid)
        price_raw = _frac_to_raw_half_up(price_frac, money_scale)
        stock_raw = snap.stock_of(gid).raw
        cons_raw = _frac_to_raw_half_up(snap.true_consumption_of(gid), qty_scale)
        prod_raw = _frac_to_raw_half_up(snap.local_production_of(gid), qty_scale)
        urgent_raw = 0
        for entry in snap.buy_orders_of(gid):
            urgent_raw += entry.remaining_qty.raw
        return _PortGoodObservation(
            port_id=cid,
            is_live=False,
            observed_tick=snap.observed_tick,
            price_raw=price_raw,
            stock_raw=stock_raw,
            daily_cons_raw=cons_raw,
            daily_prod_raw=prod_raw,
            urgent_shortfall_raw=urgent_raw,
        )

    def _compute_weighted_price_raw(
        self, observations: list[_PortGoodObservation], qty_scale: int
    ) -> int:
        if not observations:
            return NO_SAMPLE_SENTINEL
        weighted_sum = 0
        total_weight = 0
        for obs in observations:
            w = max(qty_scale, obs.daily_cons_raw + obs.daily_prod_raw)
            weighted_sum += w * obs.price_raw
            total_weight += w
        if total_weight <= 0:
            return NO_SAMPLE_SENTINEL
        return _div_half_up_int(weighted_sum, total_weight)

    def _extra_official_procurement_shortfall_raw(
        self,
        world: MultiCityWorld,
        gid: str,
        live_ports: set[str],
        snap_ports: set[str],
    ) -> int:
        """對玩家私簿補計已達 Tier 1 以上通商圈之未探明港官府採辦急單（memo_02）。"""
        pg = world.polity_governance
        if pg is None:
            return 0
        extra = 0
        for cid in self._city_ids:
            if cid in live_ports or cid in snap_ports:
                continue
            tier = pg.standing_tier_for_city(self._player_account, cid)
            if tier < 1:
                continue
            city = world.get_city(cid)
            market = city.market
            for order in city.buy_order_book.active_orders_for_good(gid, market):
                if order.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT:
                    extra += order.remaining_qty.raw
        return extra

    def record_day_end(
        self, world: MultiCityWorld, *, day_index: int, current_tick: int
    ) -> None:
        """Step 11 每日日終單次取樣（熱路徑 advance_tick 不呼叫）。"""
        qty_scale = world.config.qty_scale
        for bid in self._book_ids:
            live_ports, snaps = self._known_snapshot_map(world, bid)
            book_series = self._series[bid]
            for gid in self._active_goods:
                obs_list: list[_PortGoodObservation] = []
                for cid in sorted(live_ports):
                    obs = self._collect_live_port_good(world, cid, gid, current_tick)
                    if obs is not None:
                        obs_list.append(obs)
                for cid in sorted(snaps.keys()):
                    obs = self._collect_snapshot_port_good(world, cid, snaps[cid], gid)
                    if obs is not None:
                        obs_list.append(obs)
                w_price_raw = self._compute_weighted_price_raw(obs_list, qty_scale)
                book_series[gid].push(w_price_raw, self._short_window_days)
        self._last_recorded_day = int(day_index)
        self._last_recorded_tick = int(current_tick)

    def _base_price_raw_of(self, world: MultiCityWorld, gid: str) -> int:
        first_city = world.get_city(self._city_ids[0])
        pm: Any = first_city.market._price_model  # noqa: SLF001
        prof = pm.profile_of(gid)
        return _frac_to_raw_half_up(prof.base_price, world.config.money_scale)

    def _book_coverage(
        self,
        world: MultiCityWorld,
        book_id: str,
        current_tick: int,
    ) -> dict[str, int]:
        live_ports, snaps = self._known_snapshot_map(world, book_id)
        tpd = max(1, world.config.ticks_per_day)
        known_count = len(live_ports) + len(snaps)
        total_age_days = 0
        for cid in snaps:
            age_ticks = max(0, current_tick - snaps[cid].observed_tick)
            total_age_days += age_ticks // tpd
        avg_age = (total_age_days // known_count) if known_count > 0 else 0
        return {
            "known_ports": known_count,
            "total_ports": len(self._city_ids),
            "live_ports": len(live_ports),
            "mailbag_ports": len(snaps),
            "avg_age_days": avg_age,
        }

    def build_book_summary(
        self,
        world: MultiCityWorld,
        book_id: str,
        period: str = PERIOD_CURRENT,
        *,
        current_tick: int | None = None,
    ) -> dict[str, Any]:
        """查詢指定帳本與週期之覆蓋度及全部活躍商品五大宏觀指標。"""
        if period not in VALID_PERIODS:
            raise ValueError(f"Unsupported period {period!r}, expected {VALID_PERIODS}")
        tick_now = world.current_tick if current_tick is None else int(current_tick)
        qty_scale = world.config.qty_scale
        live_ports, snaps = self._known_snapshot_map(world, book_id)
        snap_port_set = set(snaps.keys())
        coverage = self._book_coverage(world, book_id, tick_now)
        book_series = self._series[book_id]

        goods_out: list[dict[str, Any]] = []
        goods_by_id: dict[str, dict[str, Any]] = {}

        for gid in self._active_goods:
            obs_list: list[_PortGoodObservation] = []
            for cid in sorted(live_ports):
                obs = self._collect_live_port_good(world, cid, gid, tick_now)
                if obs is not None:
                    obs_list.append(obs)
            for cid in sorted(snaps.keys()):
                obs = self._collect_snapshot_port_good(world, cid, snaps[cid], gid)
                if obs is not None:
                    obs_list.append(obs)

            known_prod = 0
            known_cons = 0
            known_stock = 0
            known_urgent = 0
            min_buy_port: str = ""
            min_buy_px: int = NO_SAMPLE_SENTINEL
            max_sell_port: str = ""
            max_sell_px: int = NO_SAMPLE_SENTINEL

            for obs in obs_list:
                known_prod += obs.daily_prod_raw
                known_cons += obs.daily_cons_raw
                known_stock += obs.stock_raw
                known_urgent += obs.urgent_shortfall_raw
                if min_buy_port == "" or obs.price_raw < min_buy_px:
                    min_buy_port = obs.port_id
                    min_buy_px = obs.price_raw
                if max_sell_port == "" or obs.price_raw > max_sell_px:
                    max_sell_port = obs.port_id
                    max_sell_px = obs.price_raw

            if book_id == PLAYER_BOOK_ID:
                known_urgent += self._extra_official_procurement_shortfall_raw(
                    world, gid, live_ports, snap_port_set
                )

            net_daily = known_prod - known_cons
            no_cons = known_cons == 0
            days_of_supply = 0 if no_cons else (known_stock // known_cons)
            base_px_raw = self._base_price_raw_of(world, gid)

            if period == PERIOD_CURRENT:
                if obs_list:
                    has_data = True
                    avg_px_raw = self._compute_weighted_price_raw(obs_list, qty_scale)
                    valid_days = 1
                else:
                    has_data = False
                    avg_px_raw = NO_SAMPLE_SENTINEL
                    valid_days = 0
            else:
                has_data, avg_px_raw, valid_days = book_series[gid].query_average(
                    period
                )

            if has_data and base_px_raw > 0:
                delta_base = avg_px_raw - base_px_raw
                dev_bps = _div_half_up_int(delta_base * BPS_SCALE, base_px_raw)
                dev_pct = _div_half_up_int(delta_base * PCT_SCALE, base_px_raw)
            else:
                dev_bps = 0
                dev_pct = 0

            has_arb = (
                len(obs_list) >= 2
                and min_buy_port != ""
                and max_sell_port != ""
                and max_sell_port != min_buy_port
                and max_sell_px > min_buy_px
            )
            if has_arb:
                spread_raw = max_sell_px - min_buy_px
                sp = _resolve_cargo_space(world, gid)
                profit_per_space_raw = _div_half_up_int(
                    spread_raw * sp.denominator, sp.numerator
                )
            else:
                min_buy_port = "" if not has_arb else min_buy_port
                min_buy_px = NO_SAMPLE_SENTINEL if not has_arb else min_buy_px
                max_sell_port = "" if not has_arb else max_sell_port
                max_sell_px = NO_SAMPLE_SENTINEL if not has_arb else max_sell_px
                spread_raw = 0
                profit_per_space_raw = 0

            row: dict[str, Any] = {
                "good_id": gid,
                "has_data": has_data,
                "known_port_count": len(obs_list),
                "valid_days": valid_days,
                "base_price_raw": base_px_raw,
                "avg_price_raw": avg_px_raw,
                "deviation_bps": dev_bps,
                "deviation_pct": dev_pct,
                "known_daily_prod_raw": known_prod,
                "known_daily_cons_raw": known_cons,
                "net_daily_raw": net_daily,
                "known_total_stock_raw": known_stock,
                "no_consumption": no_cons,
                "days_of_supply": days_of_supply,
                "known_urgent_shortfall_raw": known_urgent,
                "has_arbitrage": has_arb,
                "min_buy_port_id": min_buy_port,
                "min_buy_price_raw": min_buy_px,
                "max_sell_port_id": max_sell_port,
                "max_sell_price_raw": max_sell_px,
                "spread_raw": spread_raw,
                "profit_per_space_raw": profit_per_space_raw,
            }
            goods_out.append(row)
            goods_by_id[gid] = row

        return {
            "book_id": book_id,
            "period": period,
            "current_tick": tick_now,
            "last_recorded_day": self._last_recorded_day,
            "coverage": coverage,
            "goods": goods_out,
            "goods_by_id": goods_by_id,
        }

    def build_dual_ledger_diff(
        self,
        world: MultiCityWorld,
        city_id: str,
        period: str = PERIOD_CURRENT,
        *,
        current_tick: int | None = None,
    ) -> dict[str, Any]:
        """對照指定海港公簿與玩家本號私簿之認知信息差。"""
        tick_now = world.current_tick if current_tick is None else int(current_tick)
        port_sum = self.build_book_summary(
            world, port_book_id(city_id), period, current_tick=tick_now
        )
        player_sum = self.build_book_summary(
            world, PLAYER_BOOK_ID, period, current_tick=tick_now
        )
        rows: list[dict[str, Any]] = []
        for gid in self._active_goods:
            pr = port_sum["goods_by_id"][gid]
            pl = player_sum["goods_by_id"][gid]
            both_data = bool(pr["has_data"]) and bool(pl["has_data"])
            if both_data:
                delta_px = int(pl["avg_price_raw"]) - int(pr["avg_price_raw"])
                denom = int(pr["avg_price_raw"])
                delta_bps = (
                    _div_half_up_int(delta_px * BPS_SCALE, denom) if denom > 0 else 0
                )
                delta_pct = (
                    _div_half_up_int(delta_px * PCT_SCALE, denom) if denom > 0 else 0
                )
            else:
                delta_px = 0
                delta_bps = 0
                delta_pct = 0
            rows.append(
                {
                    "good_id": gid,
                    "base_price_raw": int(pl["base_price_raw"]),
                    "port_has_data": bool(pr["has_data"]),
                    "player_has_data": bool(pl["has_data"]),
                    "both_have_data": both_data,
                    "port_avg_price_raw": int(pr["avg_price_raw"]),
                    "port_deviation_bps": int(pr["deviation_bps"]),
                    "port_deviation_pct": int(pr["deviation_pct"]),
                    "port_net_daily_raw": int(pr["net_daily_raw"]),
                    "player_avg_price_raw": int(pl["avg_price_raw"]),
                    "player_deviation_bps": int(pl["deviation_bps"]),
                    "player_deviation_pct": int(pl["deviation_pct"]),
                    "player_net_daily_raw": int(pl["net_daily_raw"]),
                    "delta_price_raw": delta_px,
                    "delta_pct_bps": delta_bps,
                    "delta_pct": delta_pct,
                    "delta_net_daily_raw": int(pl["net_daily_raw"])
                    - int(pr["net_daily_raw"]),
                    "player_has_arbitrage": bool(pl["has_arbitrage"]),
                    "player_min_buy_port_id": str(pl["min_buy_port_id"]),
                    "player_min_buy_price_raw": int(pl["min_buy_price_raw"]),
                    "player_max_sell_port_id": str(pl["max_sell_port_id"]),
                    "player_max_sell_price_raw": int(pl["max_sell_price_raw"]),
                    "player_profit_per_space_raw": int(pl["profit_per_space_raw"]),
                }
            )
        return {
            "city_id": city_id,
            "port_book_id": port_book_id(city_id),
            "player_book_id": PLAYER_BOOK_ID,
            "period": period,
            "current_tick": tick_now,
            "port_coverage": port_sum["coverage"],
            "player_coverage": player_sum["coverage"],
            "rows": rows,
        }

    def query_ring_series(self, book_id: str, good_id: str) -> GoodRingSeries:
        """供測試直接核對環形緩衝與滑動累加器內部狀態。"""
        return self._series[book_id][good_id]

    def export_save_state(self) -> dict[str, Any]:
        """匯出 100% 純整數可序列化狀態（供 WorldSave 與跨語言對拍）。"""
        books_out: dict[str, dict[str, Any]] = {}
        for bid in self._book_ids:
            books_out[bid] = {
                gid: self._series[bid][gid].export_state()
                for gid in self._active_goods
            }
        return {
            "short_window_days": self._short_window_days,
            "long_window_days": self._long_window_days,
            "stale_age_days": self._stale_age_days,
            "player_id": self._player_id,
            "last_recorded_day": self._last_recorded_day,
            "last_recorded_tick": self._last_recorded_tick,
            "active_goods": list(self._active_goods),
            "city_ids": list(self._city_ids),
            "books": books_out,
        }

    def restore_save_state(self, raw: Mapping[str, Any] | None) -> None:
        """還原存檔狀態；若傳入 None（舊版缺欄存檔），安全初始化空緩衝。"""
        if raw is None:
            self._init_empty_series()
            self._last_recorded_day = NO_SAMPLE_SENTINEL
            self._last_recorded_tick = NO_SAMPLE_SENTINEL
            return
        saved_long = int(raw.get("long_window_days", self._long_window_days))
        if saved_long != self._long_window_days:
            # 視窗尺寸變更時安全重置空緩衝避免讀錯索引
            self._init_empty_series()
            self._last_recorded_day = NO_SAMPLE_SENTINEL
            self._last_recorded_tick = NO_SAMPLE_SENTINEL
            return
        self._last_recorded_day = int(raw.get("last_recorded_day", NO_SAMPLE_SENTINEL))
        self._last_recorded_tick = int(
            raw.get("last_recorded_tick", NO_SAMPLE_SENTINEL)
        )
        books_raw = raw.get("books", {})
        self._init_empty_series()
        for bid in self._book_ids:
            b_in = books_raw.get(bid)
            if not isinstance(b_in, Mapping):
                continue
            for gid in self._active_goods:
                g_in = b_in.get(gid)
                if isinstance(g_in, Mapping):
                    self._series[bid][gid] = GoodRingSeries.from_state(
                        g_in, self._long_window_days
                    )


def owner_key_of_player(player_id: str = DEFAULT_PLAYER_ENTITY_ID) -> str:
    """回傳玩家業主帳本標準鍵（供外部呼叫與測試確認一致）。"""
    return owner_book_key(AccountId(AccountType.PLAYER, player_id))
