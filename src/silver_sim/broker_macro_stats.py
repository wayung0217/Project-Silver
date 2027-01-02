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
MAX_HISTORY_POINTS: int = 360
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
    """單一 (book_id, good_id) 之定長環形價格緩衝區、O(1) 滑動累加器與開局至今歷史曲線。"""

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
    history_days: list[int] = field(default_factory=list)
    history_prices_raw: list[int] = field(default_factory=list)

    def __post_init__(self) -> None:
        if not self.ring_price_raw:
            self.ring_price_raw = [NO_SAMPLE_SENTINEL] * self.long_window_days
        elif len(self.ring_price_raw) != self.long_window_days:
            raise ValueError(
                f"ring_price_raw length {len(self.ring_price_raw)} != {self.long_window_days}"
            )

    def push(
        self, price_raw: int, short_window_days: int, day_index: int = NO_SAMPLE_SENTINEL
    ) -> None:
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

        eff_day = day_index if day_index >= 0 else (self.recorded_days + 1)
        self.history_days.append(eff_day)
        self.history_prices_raw.append(val)
        if len(self.history_prices_raw) > MAX_HISTORY_POINTS:
            new_days: list[int] = [self.history_days[0]]
            new_px: list[int] = [self.history_prices_raw[0]]
            last_i = len(self.history_prices_raw) - 1
            for i in range(2, last_i, 2):
                new_days.append(self.history_days[i])
                new_px.append(self.history_prices_raw[i])
            new_days.append(self.history_days[last_i])
            new_px.append(self.history_prices_raw[last_i])
            self.history_days = new_days
            self.history_prices_raw = new_px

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

    def query_series_points(
        self, period: str, short_window_days: int = DEFAULT_SHORT_WINDOW_DAYS
    ) -> list[dict[str, int]]:
        """回傳指定週期之純整數歷史走勢點 [{day, price_raw}, ...]。"""
        out: list[dict[str, int]] = []
        if period == PERIOD_ALL_TIME:
            for d_val, p_val in zip(self.history_days, self.history_prices_raw, strict=False):
                out.append({"day": int(d_val), "price_raw": int(p_val)})
            return out
        if self.recorded_days <= 0:
            return out
        win = short_window_days if period == PERIOD_DAYS_30 else self.long_window_days
        if period == PERIOD_CURRENT:
            win = 1
        cnt = min(self.recorded_days, win)
        long_w = self.long_window_days
        start_day = max(1, self.recorded_days - cnt + 1)
        for i in range(cnt):
            slot = (self.head_idx - cnt + i) % long_w
            out.append({"day": start_day + i, "price_raw": int(self.ring_price_raw[slot])})
        return out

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
            "history_days": list(self.history_days),
            "history_prices_raw": list(self.history_prices_raw),
        }

    @classmethod
    def from_state(cls, raw: Mapping[str, Any], long_window_days: int) -> GoodRingSeries:
        ring = [int(v) for v in raw.get("ring_price_raw", [])]
        if len(ring) != long_window_days:
            raise ValueError(
                f"Saved ring_price_raw length {len(ring)} != {long_window_days}"
            )
        h_days = [int(v) for v in raw.get("history_days", [])]
        h_px = [int(v) for v in raw.get("history_prices_raw", [])]
        if len(h_days) != len(h_px):
            h_days = []
            h_px = []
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
            history_days=h_days,
            history_prices_raw=h_px,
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
        self._city_id_set: frozenset[str] = frozenset(self._city_ids)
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
        self._player_port_series: dict[str, dict[str, GoodRingSeries]] = {}
        self._player_port_recorded_days: int = 0
        self._player_visited_snapshots: dict[str, dict[str, Any]] = {}
        self._needs_legacy_visited_seed: bool = False
        self._init_empty_series()

    def _init_empty_series(self) -> None:
        self._series.clear()
        for bid in self._book_ids:
            self._series[bid] = {
                gid: GoodRingSeries(long_window_days=self._long_window_days)
                for gid in self._active_goods
            }
        self._init_empty_player_port_series()

    def _init_empty_player_port_series(self) -> None:
        self._player_port_series.clear()
        for cid in self._city_ids:
            self._player_port_series[cid] = {
                gid: GoodRingSeries(long_window_days=self._long_window_days)
                for gid in self._active_goods
            }
        self._player_port_recorded_days = 0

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

    @property
    def player_port_recorded_days(self) -> int:
        return self._player_port_recorded_days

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

    def _capture_player_live_visits(
        self, world: MultiCityWorld, current_tick: int
    ) -> None:
        """將本號當前停泊／設棧之即時海港一手快照寫入私簿留存池。"""
        if current_tick <= 0:
            return
        for cid in sorted(self._player_live_ports(world)):
            self.record_player_visit(world, cid, current_tick)

    def record_player_visit(
        self, world: MultiCityWorld, city_id: str, current_tick: int
    ) -> None:
        """記錄玩家親自停靠或駐守海港之純整數一手商情快照（純被動觀測）。"""
        if city_id not in self._city_ids or current_tick <= 0:
            return
        goods_map: dict[str, dict[str, int]] = {}
        for gid in self._active_goods:
            obs = self._collect_live_port_good(world, city_id, gid, current_tick)
            if obs is None:
                continue
            goods_map[gid] = {
                "price_raw": obs.price_raw,
                "stock_raw": obs.stock_raw,
                "daily_cons_raw": obs.daily_cons_raw,
                "daily_prod_raw": obs.daily_prod_raw,
                "urgent_shortfall_raw": obs.urgent_shortfall_raw,
            }
        self._player_visited_snapshots[city_id] = {
            "observed_tick": int(current_tick),
            "goods": goods_map,
        }

    def _collect_visited_port_good(
        self, cid: str, gid: str
    ) -> _PortGoodObservation | None:
        rec = self._player_visited_snapshots.get(cid)
        if not isinstance(rec, Mapping):
            return None
        obs_tick = int(rec.get("observed_tick", 0))
        if obs_tick <= 0:
            return None
        goods_map = rec.get("goods", {})
        if not isinstance(goods_map, Mapping):
            return None
        gd = goods_map.get(gid)
        if not isinstance(gd, Mapping):
            return None
        return _PortGoodObservation(
            port_id=cid,
            is_live=False,
            observed_tick=obs_tick,
            price_raw=int(gd.get("price_raw", NO_SAMPLE_SENTINEL)),
            stock_raw=int(gd.get("stock_raw", 0)),
            daily_cons_raw=int(gd.get("daily_cons_raw", 0)),
            daily_prod_raw=int(gd.get("daily_prod_raw", 0)),
            urgent_shortfall_raw=int(gd.get("urgent_shortfall_raw", 0)),
        )

    def _known_snapshot_map(
        self, world: MultiCityWorld, book_id: str
    ) -> tuple[set[str], dict[str, Any]]:
        """回傳 (live_ports, filtered_non_live_snapshots_with_tick_gt_0)。"""
        if book_id == PLAYER_BOOK_ID:
            if self._needs_legacy_visited_seed:
                self._needs_legacy_visited_seed = False
                self._capture_player_live_visits(world, world.current_tick)
            live_ports = self._player_live_ports(world)
            snaps: dict[str, Any] = {}
            for cid, rec in self._player_visited_snapshots.items():
                if cid in live_ports or cid not in self._city_ids:
                    continue
                if isinstance(rec, Mapping) and int(rec.get("observed_tick", 0)) > 0:
                    snaps[cid] = rec
            return live_ports, snaps

        bi = self._broker_network(world)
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
        self, observations: list[_PortGoodObservation], _qty_scale: int = 1
    ) -> int:
        """全圖已知均價：純整數 HALF_UP 算術平均（已知各港記錄市價總和 ÷ 已知港數）。"""
        if not observations:
            return NO_SAMPLE_SENTINEL
        total_price = 0
        for obs in observations:
            total_price += obs.price_raw
        return _div_half_up_int(total_price, len(observations))

    def _collect_non_live_obs(
        self, world: MultiCityWorld, book_id: str, cid: str, snap: Any, gid: str
    ) -> _PortGoodObservation | None:
        if book_id == PLAYER_BOOK_ID:
            return self._collect_visited_port_good(cid, gid)
        return self._collect_snapshot_port_good(world, cid, snap, gid)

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
        self._needs_legacy_visited_seed = False
        self._capture_player_live_visits(world, current_tick)
        for bid in self._book_ids:
            live_ports, snaps = self._known_snapshot_map(world, bid)
            book_series = self._series[bid]
            is_player_book = bid == PLAYER_BOOK_ID
            for gid in self._active_goods:
                obs_list: list[_PortGoodObservation] = []
                port_px_by_cid: dict[str, int] = {}
                for cid in sorted(live_ports):
                    obs = self._collect_live_port_good(world, cid, gid, current_tick)
                    if obs is not None:
                        obs_list.append(obs)
                        if is_player_book and obs.price_raw >= 0:
                            port_px_by_cid[cid] = obs.price_raw
                for cid in sorted(snaps.keys()):
                    obs = self._collect_non_live_obs(world, bid, cid, snaps[cid], gid)
                    if obs is not None:
                        obs_list.append(obs)
                        if is_player_book and obs.price_raw >= 0:
                            port_px_by_cid[cid] = obs.price_raw
                avg_px_raw = self._compute_weighted_price_raw(obs_list, qty_scale)
                book_series[gid].push(avg_px_raw, self._short_window_days, int(day_index))
                if is_player_book:
                    for cid in self._city_ids:
                        port_px = port_px_by_cid.get(cid, NO_SAMPLE_SENTINEL)
                        self._player_port_series[cid][gid].push(
                            port_px, self._short_window_days, int(day_index)
                        )
            if is_player_book:
                self._player_port_recorded_days += 1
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
            snap_obj = snaps[cid]
            obs_t = (
                int(snap_obj.get("observed_tick", 0))
                if isinstance(snap_obj, Mapping)
                else int(snap_obj.observed_tick)
            )
            age_ticks = max(0, current_tick - obs_t)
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
                obs = self._collect_non_live_obs(world, book_id, cid, snaps[cid], gid)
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

    def build_good_port_details(
        self,
        world: MultiCityWorld,
        book_id: str,
        good_id: str,
        *,
        current_tick: int | None = None,
    ) -> dict[str, Any]:
        """回傳指定帳本與單一貨品之全海圖逐港來源明細與可驗算合計。"""
        tick_now = world.current_tick if current_tick is None else int(current_tick)
        tpd = max(1, world.config.ticks_per_day)
        live_ports, snaps = self._known_snapshot_map(world, book_id)
        ports_out: list[dict[str, Any]] = []
        known_count = 0
        sum_prod = 0
        sum_cons = 0
        sum_stock = 0
        sum_urgent = 0
        sum_price = 0
        for cid in self._city_ids:
            obs: _PortGoodObservation | None = None
            source_kind = "unknown"
            if cid in live_ports:
                obs = self._collect_live_port_good(world, cid, good_id, tick_now)
                if obs is not None:
                    source_kind = "live"
            elif cid in snaps:
                obs = self._collect_non_live_obs(world, book_id, cid, snaps[cid], good_id)
                if obs is not None:
                    source_kind = "visited" if book_id == PLAYER_BOOK_ID else "mailbag"
            if obs is None:
                ports_out.append(
                    {
                        "port_id": cid,
                        "is_known": False,
                        "source_kind": "unknown",
                        "observed_tick": 0,
                        "age_days": 0,
                        "price_raw": NO_SAMPLE_SENTINEL,
                        "daily_prod_raw": 0,
                        "daily_cons_raw": 0,
                        "net_daily_raw": 0,
                        "stock_raw": 0,
                        "urgent_shortfall_raw": 0,
                    }
                )
            else:
                known_count += 1
                sum_prod += obs.daily_prod_raw
                sum_cons += obs.daily_cons_raw
                sum_stock += obs.stock_raw
                sum_urgent += obs.urgent_shortfall_raw
                sum_price += obs.price_raw
                age_days = max(0, tick_now - obs.observed_tick) // tpd if not obs.is_live else 0
                ports_out.append(
                    {
                        "port_id": cid,
                        "is_known": True,
                        "source_kind": source_kind,
                        "observed_tick": obs.observed_tick,
                        "age_days": age_days,
                        "price_raw": obs.price_raw,
                        "daily_prod_raw": obs.daily_prod_raw,
                        "daily_cons_raw": obs.daily_cons_raw,
                        "net_daily_raw": obs.daily_prod_raw - obs.daily_cons_raw,
                        "stock_raw": obs.stock_raw,
                        "urgent_shortfall_raw": obs.urgent_shortfall_raw,
                    }
                )
        avg_px_raw = _div_half_up_int(sum_price, known_count) if known_count > 0 else NO_SAMPLE_SENTINEL
        return {
            "book_id": book_id,
            "good_id": good_id,
            "current_tick": tick_now,
            "base_price_raw": self._base_price_raw_of(world, good_id),
            "known_port_count": known_count,
            "total_ports": len(self._city_ids),
            "sum_daily_prod_raw": sum_prod,
            "sum_daily_cons_raw": sum_cons,
            "sum_net_daily_raw": sum_prod - sum_cons,
            "sum_stock_raw": sum_stock,
            "sum_urgent_shortfall_raw": sum_urgent,
            "avg_price_raw": avg_px_raw,
            "ports": ports_out,
        }

    def query_series_points(
        self, book_id: str, good_id: str, period: str = PERIOD_DAYS_30
    ) -> list[dict[str, int]]:
        """查詢指定帳本與單一貨品之全圖已知均價折線點序列。"""
        ser = self._series.get(book_id, {}).get(good_id)
        if ser is None:
            return []
        return ser.query_series_points(period, self._short_window_days)

    def query_ring_series(self, book_id: str, good_id: str) -> GoodRingSeries:
        """供測試直接核對環形緩衝與滑動累加器內部狀態。"""
        return self._series[book_id][good_id]

    def query_player_port_ring_series(
        self, city_id: str, good_id: str
    ) -> GoodRingSeries | None:
        """供測試直接核對單港玩家私簿環形緩衝狀態。"""
        return self._player_port_series.get(city_id, {}).get(good_id)

    def query_filtered_player_series(
        self,
        good_id: str,
        selected_port_ids: Iterable[str],
        period: str = PERIOD_DAYS_30,
    ) -> list[dict[str, int]]:
        """依篩選港群查詢玩家私簿純整數日均價走勢（嚴守三級非全知與舊檔回退）。"""
        if period not in VALID_PERIODS:
            raise ValueError(f"Unsupported period {period!r}, expected {VALID_PERIODS}")

        raw_selected = [str(cid) for cid in selected_port_ids]
        raw_selected_empty = len(raw_selected) == 0
        selected_set = {cid for cid in raw_selected if cid in self._city_id_set}
        selected_valid = sorted(selected_set)

        # 舊版存檔無分港私簿歷史時，若篩選為空或涵蓋已知港，安全回退讀取既有 PLAYER_BOOK_ID 序列
        if self._player_port_recorded_days == 0:
            legacy_ser = self._series.get(PLAYER_BOOK_ID, {}).get(good_id)
            if legacy_ser is not None and legacy_ser.all_time_valid_days > 0:
                known_visited = {
                    cid
                    for cid, rec in self._player_visited_snapshots.items()
                    if cid in self._city_id_set
                    and isinstance(rec, Mapping)
                    and int(rec.get("observed_tick", 0)) > 0
                }
                covers_known = (
                    raw_selected_empty
                    or (bool(known_visited) and known_visited.issubset(selected_set))
                    or (not known_visited and self._city_id_set.issubset(selected_set))
                )
                if covers_known:
                    legacy_pts = legacy_ser.query_series_points(
                        period, self._short_window_days
                    )
                    return [
                        {"day": int(pt["day"]), "price_raw": int(pt["price_raw"])}
                        for pt in legacy_pts
                        if int(pt["price_raw"]) >= 0
                    ]
            return []

        if not selected_valid:
            return []

        sum_by_day: dict[int, int] = {}
        cnt_by_day: dict[int, int] = {}
        for cid in selected_valid:
            ser = self._player_port_series.get(cid, {}).get(good_id)
            if ser is None or ser.recorded_days <= 0:
                continue
            pts = ser.query_series_points(period, self._short_window_days)
            for pt in pts:
                px = int(pt["price_raw"])
                if px < 0:
                    continue
                d_val = int(pt["day"])
                sum_by_day[d_val] = sum_by_day.get(d_val, 0) + px
                cnt_by_day[d_val] = cnt_by_day.get(d_val, 0) + 1

        out: list[dict[str, int]] = []
        for d_val in sorted(sum_by_day.keys()):
            out.append(
                {
                    "day": d_val,
                    "price_raw": _div_half_up_int(sum_by_day[d_val], cnt_by_day[d_val]),
                }
            )
        return out

    def query_filtered_player_summary(
        self,
        world: MultiCityWorld,
        good_id: str,
        selected_port_ids: Iterable[str],
        period: str = PERIOD_CURRENT,
        *,
        current_tick: int | None = None,
    ) -> dict[str, Any]:
        """依篩選港群計算玩家私簿純整數彙總指標（嚴格剔除未探明與 observed_tick == 0 港）。"""
        if period not in VALID_PERIODS:
            raise ValueError(f"Unsupported period {period!r}, expected {VALID_PERIODS}")

        tick_now = world.current_tick if current_tick is None else int(current_tick)
        tpd = max(1, world.config.ticks_per_day)
        qty_scale = max(1, world.config.qty_scale)
        ref_price_raw = self._base_price_raw_of(world, good_id)

        selected_valid = sorted(
            {str(cid) for cid in selected_port_ids if str(cid) in self._city_id_set}
        )
        live_ports, snaps = self._known_snapshot_map(world, PLAYER_BOOK_ID)

        valid_port_count = 0
        sum_price_raw = 0
        daily_prod_sum_raw = 0
        daily_cons_sum_raw = 0
        sum_urgent_raw = 0
        min_port_id = ""
        min_price_raw = NO_SAMPLE_SENTINEL
        max_port_id = ""
        max_price_raw = NO_SAMPLE_SENTINEL
        oldest_intel_age_days = NO_SAMPLE_SENTINEL

        for cid in selected_valid:
            obs: _PortGoodObservation | None = None
            if cid in live_ports:
                obs = self._collect_live_port_good(world, cid, good_id, tick_now)
            elif cid in snaps:
                obs = self._collect_visited_port_good(cid, good_id)
            if obs is None or obs.price_raw < 0:
                continue

            valid_port_count += 1
            sum_price_raw += obs.price_raw
            daily_prod_sum_raw += obs.daily_prod_raw
            daily_cons_sum_raw += obs.daily_cons_raw
            sum_urgent_raw += obs.urgent_shortfall_raw

            if min_port_id == "" or obs.price_raw < min_price_raw:
                min_port_id = cid
                min_price_raw = obs.price_raw
            if max_port_id == "" or obs.price_raw > max_price_raw:
                max_port_id = cid
                max_price_raw = obs.price_raw

            age_days = (
                0 if obs.is_live else (max(0, tick_now - obs.observed_tick) // tpd)
            )
            if oldest_intel_age_days < 0 or age_days > oldest_intel_age_days:
                oldest_intel_age_days = age_days

        if valid_port_count > 0:
            avg_price_raw = _div_half_up_int(sum_price_raw, valid_port_count)
            if ref_price_raw > 0:
                avg_vs_ref_pct = _div_half_up_int(
                    (avg_price_raw - ref_price_raw) * PCT_SCALE, ref_price_raw
                )
            else:
                avg_vs_ref_pct = 0
        else:
            avg_price_raw = 0
            avg_vs_ref_pct = 0

        has_spread = (
            valid_port_count >= 2
            and min_port_id != ""
            and max_port_id != ""
            and max_port_id != min_port_id
            and max_price_raw > min_price_raw
        )
        if has_spread:
            spread_raw = max_price_raw - min_price_raw
            sp = _resolve_cargo_space(world, good_id)
            spread_per_cell_raw = _div_half_up_int(
                spread_raw * sp.denominator, sp.numerator
            )
        else:
            min_port_id = ""
            min_price_raw = NO_SAMPLE_SENTINEL
            max_port_id = ""
            max_price_raw = NO_SAMPLE_SENTINEL
            spread_raw = 0
            spread_per_cell_raw = 0

        return {
            "good_id": good_id,
            "period": period,
            "selected_port_count": len(selected_valid),
            "valid_port_count": valid_port_count,
            "avg_price_raw": avg_price_raw,
            "ref_price_raw": ref_price_raw,
            "avg_vs_ref_pct": avg_vs_ref_pct,
            "daily_prod_sum_raw": daily_prod_sum_raw,
            "daily_cons_sum_raw": daily_cons_sum_raw,
            "daily_net_balance_raw": daily_prod_sum_raw - daily_cons_sum_raw,
            "has_spread": has_spread,
            "min_port_id": min_port_id,
            "min_price_raw": min_price_raw,
            "max_port_id": max_port_id,
            "max_price_raw": max_price_raw,
            "spread_raw": spread_raw,
            "spread_per_cell_raw": spread_per_cell_raw,
            "buy_order_gap_qty": sum_urgent_raw // qty_scale,
            "oldest_intel_age_days": oldest_intel_age_days,
        }

    def export_save_state(self) -> dict[str, Any]:
        """匯出 100% 純整數可序列化狀態（供 WorldSave 與跨語言對拍）。"""
        books_out: dict[str, dict[str, Any]] = {}
        for bid in self._book_ids:
            books_out[bid] = {
                gid: self._series[bid][gid].export_state()
                for gid in self._active_goods
            }
        player_port_series_out: dict[str, dict[str, Any]] = {}
        if self._player_port_recorded_days > 0:
            for cid in self._city_ids:
                src_pm = self._player_port_series.get(cid, {})
                out_pm: dict[str, Any] = {}
                for gid in self._active_goods:
                    ser = src_pm.get(gid)
                    if ser is not None and ser.recorded_days > 0:
                        out_pm[gid] = ser.export_state()
                if out_pm:
                    player_port_series_out[cid] = out_pm
        visited_out: dict[str, dict[str, Any]] = {}
        for cid in sorted(self._player_visited_snapshots.keys()):
            rec = self._player_visited_snapshots[cid]
            goods_out: dict[str, dict[str, int]] = {}
            for gid in sorted(rec.get("goods", {}).keys()):
                gd = rec["goods"][gid]
                goods_out[gid] = {
                    "price_raw": int(gd["price_raw"]),
                    "stock_raw": int(gd["stock_raw"]),
                    "daily_cons_raw": int(gd["daily_cons_raw"]),
                    "daily_prod_raw": int(gd["daily_prod_raw"]),
                    "urgent_shortfall_raw": int(gd["urgent_shortfall_raw"]),
                }
            visited_out[cid] = {
                "observed_tick": int(rec["observed_tick"]),
                "goods": goods_out,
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
            "player_visited_snapshots": visited_out,
            "player_port_recorded_days": self._player_port_recorded_days,
            "player_port_series": player_port_series_out,
        }

    def restore_save_state(self, raw: Mapping[str, Any] | None) -> None:
        """還原存檔狀態；若傳入 None 或缺 player_visited_snapshots / player_port_series（舊版存檔），安全回退初始化。"""
        if raw is None:
            self._init_empty_series()
            self._player_visited_snapshots.clear()
            self._needs_legacy_visited_seed = True
            self._last_recorded_day = NO_SAMPLE_SENTINEL
            self._last_recorded_tick = NO_SAMPLE_SENTINEL
            return
        saved_long = int(raw.get("long_window_days", self._long_window_days))
        if saved_long != self._long_window_days:
            # 視窗尺寸變更時安全重置空緩衝避免讀錯索引
            self._init_empty_series()
            self._player_visited_snapshots.clear()
            self._needs_legacy_visited_seed = True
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
        pps_raw = raw.get("player_port_series")
        saved_pprd = int(raw.get("player_port_recorded_days", 0))
        max_rd = 0
        if isinstance(pps_raw, Mapping):
            for cid in self._city_ids:
                pm_in = pps_raw.get(cid)
                if not isinstance(pm_in, Mapping):
                    continue
                for gid in self._active_goods:
                    gs_in = pm_in.get(gid)
                    if isinstance(gs_in, Mapping):
                        restored_ser = GoodRingSeries.from_state(
                            gs_in, self._long_window_days
                        )
                        self._player_port_series[cid][gid] = restored_ser
                        if restored_ser.recorded_days > max_rd:
                            max_rd = restored_ser.recorded_days
        self._player_port_recorded_days = saved_pprd if saved_pprd > 0 else max_rd
        self._player_visited_snapshots.clear()
        if "player_visited_snapshots" in raw and isinstance(
            raw.get("player_visited_snapshots"), Mapping
        ):
            self._needs_legacy_visited_seed = False
            vis_raw = raw["player_visited_snapshots"]
            for cid, rec in vis_raw.items():
                if cid not in self._city_ids or not isinstance(rec, Mapping):
                    continue
                g_in_map = rec.get("goods", {})
                if not isinstance(g_in_map, Mapping):
                    continue
                g_out_map: dict[str, dict[str, int]] = {}
                for gid, gd in g_in_map.items():
                    if isinstance(gd, Mapping):
                        g_out_map[str(gid)] = {
                            "price_raw": int(gd.get("price_raw", NO_SAMPLE_SENTINEL)),
                            "stock_raw": int(gd.get("stock_raw", 0)),
                            "daily_cons_raw": int(gd.get("daily_cons_raw", 0)),
                            "daily_prod_raw": int(gd.get("daily_prod_raw", 0)),
                            "urgent_shortfall_raw": int(gd.get("urgent_shortfall_raw", 0)),
                        }
                self._player_visited_snapshots[str(cid)] = {
                    "observed_tick": int(rec.get("observed_tick", 0)),
                    "goods": g_out_map,
                }
        else:
            self._needs_legacy_visited_seed = True


def owner_key_of_player(player_id: str = DEFAULT_PLAYER_ENTITY_ID) -> str:
    """回傳玩家業主帳本標準鍵（供外部呼叫與測試確認一致）。"""
    return owner_book_key(AccountId(AccountType.PLAYER, player_id))
