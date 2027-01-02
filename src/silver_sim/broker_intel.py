"""F2 牙行延遲情報系統（完整版：16 港牙行情報簿＋業主私人情報簿＋靠港／出航隨船郵袋雙向同步＋連續均值回歸）。

規格依據：
- docs/design/economy_v10.md §7.3, §8.5, §11.E（嚴禁跨商偷窺、嚴禁 0-tick 跨海接力、連續均值回歸、
  全球即時廣播急單、B-1 顧問讀取本港牙行原生快照）
"""

from __future__ import annotations

import time
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.buy_orders import effective_buy_order_unit_price
from silver_sim.fixed_point import Quantity
from silver_sim.ledger import AccountId
from silver_sim.pricing import DailyConsumptionSnapshot
from silver_sim.trader_ai import (
    BuyOrderIntelEntry,
    CityMarketIntel,
    _clone_intel_with_stock_deltas,
    capture_live_city_intel,
)

if TYPE_CHECKING:
    from silver_sim.buy_orders import PortBuyOrderBook
    from silver_sim.fleet import Fleet
    from silver_sim.world import MultiCityWorld


def owner_book_key(owner_account: AccountId | str) -> str:
    """將業主識別轉為確定性字串鍵（嚴格區分帳號類型與 entity_id）。"""
    if isinstance(owner_account, AccountId):
        return f"{owner_account.account_type.value}:{owner_account.entity_id}"
    return owner_account


@dataclass(frozen=True)
class _LocalDepartureChalkEntry:
    """本港碼頭單筆出港報關粉筆註記（僅存於出發港牙行，絕不跨港同步）。"""

    departure_tick: int
    owner_key: str
    dest_port_id: str
    cargo_raw_by_good: tuple[tuple[str, int], ...]


@dataclass(frozen=True)
class BrokerIntelConfig:
    """F2 牙行延遲情報網參數（全由 data/economy_rules.json 集中載入）。"""

    enabled: bool = True
    seed_initial_world_snapshots: bool = True
    reversion_horizon_days: int = 30
    stale_specialty_target_days: Fraction = Fraction(28)
    stale_non_specialty_target_days: Fraction = Fraction(10)
    unknown_port_fallback_daily_demand: Fraction = Fraction(1)
    global_broadcast_buy_orders: bool = True
    enable_local_departure_chalkboard: bool = False
    local_departure_projection_weight: Fraction = Fraction(3, 4)
    local_departure_horizon_days: int = 7
    macro_stats_short_window_days: int = 30
    macro_stats_long_window_days: int = 360
    macro_stats_stale_age_days: int = 15

    def __post_init__(self) -> None:
        if not isinstance(self.enabled, bool):
            raise ValueError("enabled must be bool")
        if not isinstance(self.seed_initial_world_snapshots, bool):
            raise ValueError("seed_initial_world_snapshots must be bool")
        if self.reversion_horizon_days < 1:
            raise ValueError(
                f"reversion_horizon_days must be >= 1, got {self.reversion_horizon_days}"
            )
        if self.stale_specialty_target_days < 0:
            raise ValueError(
                f"stale_specialty_target_days must be >= 0, got {self.stale_specialty_target_days}"
            )
        if self.stale_non_specialty_target_days < 0:
            raise ValueError(
                "stale_non_specialty_target_days must be >= 0, "
                f"got {self.stale_non_specialty_target_days}"
            )
        if self.unknown_port_fallback_daily_demand <= 0:
            raise ValueError(
                "unknown_port_fallback_daily_demand must be > 0, "
                f"got {self.unknown_port_fallback_daily_demand}"
            )
        if not isinstance(self.global_broadcast_buy_orders, bool):
            raise ValueError("global_broadcast_buy_orders must be bool")
        if not isinstance(self.enable_local_departure_chalkboard, bool):
            raise ValueError("enable_local_departure_chalkboard must be bool")
        if (
            self.local_departure_projection_weight < 0
            or self.local_departure_projection_weight > 1
        ):
            raise ValueError(
                "local_departure_projection_weight must be in [0, 1], "
                f"got {self.local_departure_projection_weight}"
            )
        if self.local_departure_horizon_days < 1:
            raise ValueError(
                "local_departure_horizon_days must be >= 1, "
                f"got {self.local_departure_horizon_days}"
            )
        if self.macro_stats_short_window_days < 1:
            raise ValueError(
                "macro_stats_short_window_days must be >= 1, "
                f"got {self.macro_stats_short_window_days}"
            )
        if self.macro_stats_long_window_days < self.macro_stats_short_window_days:
            raise ValueError(
                "macro_stats_long_window_days must be >= macro_stats_short_window_days, "
                f"got {self.macro_stats_long_window_days} < {self.macro_stats_short_window_days}"
            )
        if self.macro_stats_stale_age_days < 1:
            raise ValueError(
                "macro_stats_stale_age_days must be >= 1, "
                f"got {self.macro_stats_stale_age_days}"
            )


@dataclass(frozen=True)
class BrokerPortAgeStats:
    """單一港口牙行對其餘外港之情報年齡摘要。"""

    port_id: str
    known_external_ports: int
    total_external_ports: int
    avg_external_age_days: Fraction
    max_external_age_days: Fraction
    oldest_external_port_id: str | None


@dataclass(frozen=True)
class BrokerIntelTelemetry:
    """全海圖牙行延遲情報健康度與同步計數遙測快照。"""

    arrival_sync_count: int
    departure_sync_count: int
    mailbag_deliveries: int
    port_snapshots_updated_by_mailbag: int
    owner_snapshots_pulled_from_port: int
    known_external_pairs: int
    total_external_pairs: int
    unknown_external_pairs: int
    avg_external_age_days: Fraction
    max_external_age_days: Fraction
    owner_count: int
    avg_owner_known_ports: Fraction
    per_port_stats: Mapping[str, BrokerPortAgeStats] = field(default_factory=dict)


class BrokerIntelNetwork:
    """完整版 F2 牙行延遲情報網路。

    同時實作：
    - FleetIntelSyncHook：於靠港瞬間與出航瞬間雙向同步（郵袋／港口牙行／業主情報簿）
    - MarketIntelProvider：供 B-1 大商賈顧問讀取本港牙行原生（未回歸）快照
    - OwnerAwareMarketIntelProvider：供散商／玩家依「本港即時＋自家業主簿∪本港牙行（連續均值回歸）＋全球急單」決策
    """

    def __init__(self, config: BrokerIntelConfig) -> None:
        self._config = config
        self._port_ledgers: dict[str, dict[str, CityMarketIntel]] = {}
        self._owner_ledgers: dict[str, dict[str, CityMarketIntel]] = {}
        self._carried_mailbags: dict[str, dict[str, CityMarketIntel]] = {}
        self._local_departures: dict[str, dict[str, list[_LocalDepartureChalkEntry]]] = {}
        self._phase_timings: dict[str, float] | None = None

        # 每 tick 重複比價時共用意義相同之均值回歸 CityMarketIntel 實例，避免冗餘浮點快取重建
        self._reverted_cache_tick: int = -1
        self._reverted_cache: dict[
            tuple[str, int, tuple[tuple[str, tuple[tuple[int, int, int], ...]], ...]],
            tuple[CityMarketIntel | None, CityMarketIntel],
        ] = {}
        self._live_orders_cache: dict[
            str,
            tuple[
                PortBuyOrderBook,
                int,
                DailyConsumptionSnapshot,
                tuple[tuple[str, int, Fraction | None], ...],
                dict[str, tuple[BuyOrderIntelEntry, ...]],
                tuple[tuple[str, tuple[tuple[int, int, int], ...]], ...],
            ],
        ] = {}

        # 累計統計計數器
        self._arrival_sync_count = 0
        self._departure_sync_count = 0
        self._mailbag_deliveries = 0
        self._port_snapshots_updated_by_mailbag = 0
        self._owner_snapshots_pulled_from_port = 0

    @property
    def config(self) -> BrokerIntelConfig:
        return self._config

    def set_phase_timings(self, timings: dict[str, float] | None) -> None:
        self._phase_timings = timings

    def initialize_world(
        self,
        world: MultiCityWorld,
        *,
        current_tick: int = 0,
    ) -> None:
        """開局初始化各港牙行簿與各船主情報簿；依設定決定是否播撒第 0 天基準快照。"""
        self._port_ledgers.clear()
        self._owner_ledgers.clear()
        self._carried_mailbags.clear()
        self._local_departures.clear()
        self._reverted_cache_tick = -1
        self._reverted_cache.clear()
        self._live_orders_cache.clear()
        self._arrival_sync_count = 0
        self._departure_sync_count = 0
        self._mailbag_deliveries = 0
        self._port_snapshots_updated_by_mailbag = 0
        self._owner_snapshots_pulled_from_port = 0

        city_ids = world.list_city_ids()
        for cid in city_ids:
            self._port_ledgers[cid] = {}

        owners: set[AccountId] = {
            fl.owner_account for fl in world.fleet_registry.list_fleets()
        }
        for acct in sorted(owners):
            self._owner_ledgers[owner_book_key(acct)] = {}

        if self._config.seed_initial_world_snapshots:
            baseline: dict[str, CityMarketIntel] = {
                cid: capture_live_city_intel(
                    world,
                    cid,
                    current_tick=current_tick,
                    include_buy_orders=True,
                )
                for cid in city_ids
            }
            for cid in city_ids:
                self._port_ledgers[cid] = dict(baseline)
            for key in list(self._owner_ledgers.keys()):
                self._owner_ledgers[key] = dict(baseline)

    def _record_sync_elapsed(self, t_start: float) -> None:
        if self._phase_timings is not None:
            self._phase_timings["tick_broker_intel_sync"] = (
                self._phase_timings.get("tick_broker_intel_sync", 0.0)
                + (time.perf_counter() - t_start)
            )

    def _get_owner_ledger_by_key(self, owner_key: str) -> dict[str, CityMarketIntel]:
        ledger = self._owner_ledgers.get(owner_key)
        if ledger is None:
            ledger = {}
            self._owner_ledgers[owner_key] = ledger
        return ledger

    def _resolve_owner_key_and_ledger(
        self, owner_account: str
    ) -> tuple[str, dict[str, CityMarketIntel] | None]:
        if owner_account in self._owner_ledgers:
            return owner_account, self._owner_ledgers[owner_account]
        if ":" not in owner_account:
            trader_key = f"trader:{owner_account}"
            if trader_key in self._owner_ledgers:
                return trader_key, self._owner_ledgers[trader_key]
            return trader_key, None
        return owner_account, None

    def _prune_chalkboard_on_snapshot(
        self, observer_port_id: str, target_port_id: str, new_observed_tick: int
    ) -> None:
        by_dest = self._local_departures.get(observer_port_id)
        if not by_dest:
            return
        entries = by_dest.get(target_port_id)
        if not entries:
            return
        kept = [e for e in entries if e.departure_tick > new_observed_tick]
        if kept:
            by_dest[target_port_id] = kept
        else:
            by_dest.pop(target_port_id, None)

    def on_fleet_arrival(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> None:
        """靠港瞬間同步：卸郵袋給目的港牙行 -> 拍當下到港港快照 -> 拉取港牙行最新外港至船主情報簿。"""
        t0 = time.perf_counter() if self._phase_timings is not None else 0.0
        port_ledger = self._port_ledgers.setdefault(port_id, {})
        owner_key = owner_book_key(fleet.owner_account)
        owner_ledger = self._get_owner_ledger_by_key(owner_key)

        mailbag = self._carried_mailbags.pop(fleet.fleet_id, None)
        if mailbag is not None:
            self._mailbag_deliveries += 1
            for cid, snap in mailbag.items():
                if cid == port_id:
                    continue
                existing = port_ledger.get(cid)
                if existing is None or snap.observed_tick > existing.observed_tick:
                    port_ledger[cid] = snap
                    self._port_snapshots_updated_by_mailbag += 1
                    self._prune_chalkboard_on_snapshot(
                        port_id, cid, snap.observed_tick
                    )

        live_port_snap = capture_live_city_intel(
            world,
            port_id,
            current_tick=current_tick,
            include_buy_orders=True,
        )
        existing_port = port_ledger.get(port_id)
        if (
            existing_port is None
            or live_port_snap.observed_tick >= existing_port.observed_tick
        ):
            port_ledger[port_id] = live_port_snap

        existing_owner_port = owner_ledger.get(port_id)
        if (
            existing_owner_port is None
            or live_port_snap.observed_tick >= existing_owner_port.observed_tick
        ):
            owner_ledger[port_id] = live_port_snap

        for cid, p_snap in port_ledger.items():
            if cid == port_id:
                continue
            o_snap = owner_ledger.get(cid)
            if o_snap is None or p_snap.observed_tick > o_snap.observed_tick:
                owner_ledger[cid] = p_snap
                self._owner_snapshots_pulled_from_port += 1

        self._arrival_sync_count += 1
        self._record_sync_elapsed(t0)

    def on_fleet_departure(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        origin_port_id: str,
        current_tick: int,
    ) -> None:
        """出航瞬間同步：重拍離港前最新本地快照寫入出發港牙行與業主簿 -> 拉取牙行較新快照 -> 封裝隨船郵袋。

        嚴禁將業主既有遠方外港快照倒寫回出發港牙行，防止 0-tick 跨海接力洩漏。
        """
        t0 = time.perf_counter() if self._phase_timings is not None else 0.0
        port_ledger = self._port_ledgers.setdefault(origin_port_id, {})
        owner_key = owner_book_key(fleet.owner_account)
        owner_ledger = self._get_owner_ledger_by_key(owner_key)

        live_origin_snap = capture_live_city_intel(
            world,
            origin_port_id,
            current_tick=current_tick,
            include_buy_orders=True,
        )
        existing_port = port_ledger.get(origin_port_id)
        if (
            existing_port is None
            or live_origin_snap.observed_tick >= existing_port.observed_tick
        ):
            port_ledger[origin_port_id] = live_origin_snap

        existing_owner_orig = owner_ledger.get(origin_port_id)
        if (
            existing_owner_orig is None
            or live_origin_snap.observed_tick >= existing_owner_orig.observed_tick
        ):
            owner_ledger[origin_port_id] = live_origin_snap

        for cid, p_snap in port_ledger.items():
            if cid == origin_port_id:
                continue
            o_snap = owner_ledger.get(cid)
            if o_snap is None or p_snap.observed_tick > o_snap.observed_tick:
                owner_ledger[cid] = p_snap
                self._owner_snapshots_pulled_from_port += 1

        self._carried_mailbags[fleet.fleet_id] = dict(owner_ledger)
        if (
            self._config.enable_local_departure_chalkboard
            and fleet.voyage is not None
        ):
            dest_port_id = fleet.voyage.route.destination_port_id
            cargo_items = tuple(
                (gid, q_raw)
                for gid in fleet.cargo_hold.list_active_goods()
                if (q_raw := fleet.cargo_hold.quantity_of(gid).raw) > 0
            )
            if cargo_items:
                horizon_ticks = (
                    self._config.local_departure_horizon_days
                    * world.config.ticks_per_day
                )
                min_keep_tick = current_tick - horizon_ticks
                by_dest = self._local_departures.setdefault(origin_port_id, {})
                entries = [
                    e
                    for e in by_dest.get(dest_port_id, ())
                    if e.departure_tick >= min_keep_tick
                ]
                entries.append(
                    _LocalDepartureChalkEntry(
                        departure_tick=current_tick,
                        owner_key=owner_key,
                        dest_port_id=dest_port_id,
                        cargo_raw_by_good=cargo_items,
                    )
                )
                by_dest[dest_port_id] = entries
        self._departure_sync_count += 1
        self._record_sync_elapsed(t0)

    def _live_buy_orders_for_city(
        self,
        world: MultiCityWorld,
        city_id: str,
    ) -> tuple[
        dict[str, tuple[BuyOrderIntelEntry, ...]],
        tuple[tuple[str, tuple[tuple[int, int, int], ...]], ...],
    ]:
        city = world.get_city(city_id)
        book = city.buy_order_book
        if book.is_empty():
            return {}, ()
        book_ver = book.version
        active_goods = book.sorted_active_good_ids()
        market = city.market
        city_wh = city.city_warehouse
        ref_rate = market.pricing_reference_rate
        goods_state = tuple(
            (gid, city_wh.quantity_of(gid).raw, market.min_buy_price_today(gid))
            for gid in active_goods
        )
        cached = self._live_orders_cache.get(city_id)
        if (
            cached is not None
            and cached[0] is book
            and cached[1] == book_ver
            and cached[2] is ref_rate
            and cached[3] == goods_state
        ):
            return cached[4], cached[5]

        buy_orders: dict[str, tuple[BuyOrderIntelEntry, ...]] = {}
        fingerprint_items: list[tuple[str, tuple[tuple[int, int, int], ...]]] = []
        for gid in active_goods:
            active = book.active_orders_for_good(gid, market)
            if not active:
                continue
            entries: list[BuyOrderIntelEntry] = []
            entry_keys: list[tuple[int, int, int]] = []
            for o in active:
                eff_px = effective_buy_order_unit_price(o, market)
                entries.append(
                    BuyOrderIntelEntry(
                        remaining_qty=o.remaining_qty,
                        effective_unit_price=eff_px,
                    )
                )
                entry_keys.append(
                    (
                        o.remaining_qty.raw,
                        eff_px.numerator,
                        eff_px.denominator,
                    )
                )
            buy_orders[gid] = tuple(entries)
            fingerprint_items.append((gid, tuple(entry_keys)))
        fp_tuple = tuple(fingerprint_items)
        self._live_orders_cache[city_id] = (
            book,
            book_ver,
            ref_rate,
            goods_state,
            buy_orders,
            fp_tuple,
        )
        return buy_orders, fp_tuple

    def _build_unknown_port_fallback(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        current_tick: int,
    ) -> CityMarketIntel:
        """對從未探明之未知港口，依靜態海圖屬性與安全預設日耗建構保底探索快照（嚴禁偷窺即時庫存與產線）。"""
        if self._reverted_cache_tick != current_tick:
            self._reverted_cache.clear()
            self._reverted_cache_tick = current_tick

        if self._config.global_broadcast_buy_orders:
            live_orders, orders_key = self._live_buy_orders_for_city(world, city_id)
        else:
            live_orders, orders_key = {}, ()

        cache_key = (f"__unknown__:{city_id}", -1, orders_key)
        cached_pair = self._reverted_cache.get(cache_key)
        if cached_pair is not None:
            return cached_pair[1]

        city = world.get_city(city_id)
        market = city.market
        tracked = sorted(city.tracked_goods)
        specialties = frozenset(g for g in tracked if market.is_specialty(g))
        fallback_rate = self._config.unknown_port_fallback_daily_demand
        rates = {g: fallback_rate for g in tracked}
        fallback_cons = DailyConsumptionSnapshot.from_mapping(rates)
        qty_scale = world.config.qty_scale
        stocks: dict[str, Quantity] = {}
        for gid in tracked:
            target_days = (
                self._config.stale_specialty_target_days
                if gid in specialties
                else self._config.stale_non_specialty_target_days
            )
            qty_frac = target_days * fallback_rate * Fraction(qty_scale, 1)
            raw_qty = max(0, qty_frac.numerator // qty_frac.denominator)
            stocks[gid] = Quantity(raw=raw_qty, scale=qty_scale)

        intel = CityMarketIntel(
            city_id=city_id,
            qty_scale=qty_scale,
            money_scale=world.config.money_scale,
            trade_tax_rate=market.trade_tax_rate,
            price_model=market._price_model,  # noqa: SLF001
            daily_consumption=fallback_cons,
            specialty_goods=specialties,
            stocks_by_good=stocks,
            observed_tick=0,
            buy_orders_by_good=live_orders,
            true_daily_consumption=fallback_cons,
            local_daily_production=None,
            total_population=None,
            active_workshop_counts_by_good=None,
            is_unknown_fallback=True,
        )
        self._reverted_cache[cache_key] = (None, intel)
        return intel

    def _revert_snapshot_for_trader(
        self,
        world: MultiCityWorld,
        raw_snap: CityMarketIntel,
        *,
        current_tick: int,
    ) -> CityMarketIntel:
        """對散商使用之外港過期快照套用連續庫存天數均值回歸，並視開關疊加全球即時急單。"""
        if self._reverted_cache_tick != current_tick:
            self._reverted_cache.clear()
            self._reverted_cache_tick = current_tick

        global_orders = self._config.global_broadcast_buy_orders
        orders: Mapping[str, tuple[BuyOrderIntelEntry, ...]]
        orders_key: tuple[object, ...]
        if global_orders:
            orders, orders_key = self._live_buy_orders_for_city(world, raw_snap.city_id)
        else:
            orders = raw_snap.buy_orders_by_good
            orders_key = ()

        cache_key = (raw_snap.city_id, id(raw_snap), orders_key)
        cached_pair = self._reverted_cache.get(cache_key)
        if cached_pair is not None and cached_pair[0] is raw_snap:
            return cached_pair[1]

        age_ticks = current_tick - raw_snap.observed_tick
        if age_ticks <= 0:
            if not global_orders or orders == raw_snap.buy_orders_by_good:
                self._reverted_cache[cache_key] = (raw_snap, raw_snap)
                return raw_snap
            reverted_snap = CityMarketIntel._from_derived(  # noqa: SLF001
                raw_snap,
                stocks_by_good=raw_snap.stocks_by_good,
                buy_orders_by_good=orders,
                is_unknown_fallback=raw_snap.is_unknown_fallback,
                stocks_same_keys=True,
            )
            self._reverted_cache[cache_key] = (raw_snap, reverted_snap)
            return reverted_snap

        horizon_ticks = (
            self._config.reversion_horizon_days * world.config.ticks_per_day
        )
        is_saturated = age_ticks >= horizon_ticks
        spec_target = self._config.stale_specialty_target_days
        non_spec_target = self._config.stale_non_specialty_target_days
        prep_key = (spec_target, non_spec_target)

        if is_saturated:
            sat_cache_key: object = (prep_key, global_orders, orders_key)
            sat_cached = raw_snap._saturated_reverted_cache  # noqa: SLF001
            if sat_cached is not None and sat_cached[0] == sat_cache_key:
                sat_intel = sat_cached[1]
                self._reverted_cache[cache_key] = (raw_snap, sat_intel)
                return sat_intel
        else:
            sat_cache_key = None

        qty_scale = raw_snap.qty_scale
        prep_cache = raw_snap._reversion_prep_cache  # noqa: SLF001
        if prep_cache is not None and prep_cache[0] == prep_key:
            _, prep_items, saturated_stocks = prep_cache
        else:
            built_prep: list[tuple[str, int, int, int, Quantity]] = []
            saturated_stocks = {}
            local_prod = raw_snap.local_daily_production
            for gid, orig_qty in raw_snap.stocks_by_good.items():
                cons_ref = raw_snap.consumption_of(gid)
                cn = cons_ref.numerator
                if cn <= 0:
                    built_prep.append((gid, orig_qty.raw, 0, 0, orig_qty))
                    saturated_stocks[gid] = orig_qty
                    continue
                is_prod = local_prod is not None and gid in local_prod
                target_days = spec_target if is_prod else non_spec_target
                t_num = target_days.numerator * cn * qty_scale
                t_den = target_days.denominator * cons_ref.denominator
                sat_raw = t_num // t_den
                if sat_raw < 0:
                    sat_raw = 0
                sat_qty = Quantity._from_trusted_raw(sat_raw, qty_scale)  # noqa: SLF001
                built_prep.append((gid, orig_qty.raw, t_num, t_den, sat_qty))
                saturated_stocks[gid] = sat_qty
            prep_items = tuple(built_prep)
            object.__setattr__(
                raw_snap,
                "_reversion_prep_cache",
                (prep_key, prep_items, saturated_stocks),
            )

        if is_saturated:
            new_stocks = saturated_stocks
        else:
            rem_ticks = horizon_ticks - age_ticks
            new_stocks = {}
            for gid, orig_raw, t_num, t_den, orig_or_sat in prep_items:
                if t_den == 0:
                    new_stocks[gid] = orig_or_sat
                    continue
                raw_val = (orig_raw * rem_ticks * t_den + t_num * age_ticks) // (
                    horizon_ticks * t_den
                )
                if raw_val < 0:
                    raw_val = 0
                new_stocks[gid] = Quantity._from_trusted_raw(raw_val, qty_scale)  # noqa: SLF001

        reverted_snap = CityMarketIntel._from_derived(  # noqa: SLF001
            raw_snap,
            stocks_by_good=new_stocks,
            buy_orders_by_good=orders,
            is_unknown_fallback=False,
            stocks_same_keys=True,
        )
        if is_saturated:
            object.__setattr__(
                raw_snap,
                "_saturated_reverted_cache",
                (sat_cache_key, reverted_snap),
            )
        self._reverted_cache[cache_key] = (raw_snap, reverted_snap)
        return reverted_snap

    # --- MarketIntelProvider（供 B-1 大商賈顧問讀取「本港牙行原生未回歸快照」）---

    def get_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> CityMarketIntel:
        """回傳本城即時市場，或本城港口牙行對外港之原生未回歸快照（不看散商私人情報簿）。"""
        if city_id == observer_port_id:
            return capture_live_city_intel(
                world,
                city_id,
                current_tick=current_tick,
                include_buy_orders=True,
            )
        port_ledger = self._port_ledgers.get(observer_port_id)
        if port_ledger is not None:
            raw_snap = port_ledger.get(city_id)
            if raw_snap is not None:
                return raw_snap
        return self._build_unknown_port_fallback(
            world,
            city_id,
            current_tick=current_tick,
        )

    def get_all_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        """僅回傳本城即時市場與本城牙行實際已知的外港原生快照（未知外港不列入，維持 B-1 小樣本保護）。"""
        result: dict[str, CityMarketIntel] = {
            observer_port_id: capture_live_city_intel(
                world,
                observer_port_id,
                current_tick=current_tick,
                include_buy_orders=True,
            )
        }
        port_ledger = self._port_ledgers.get(observer_port_id)
        if port_ledger is not None:
            for cid, snap in port_ledger.items():
                if cid != observer_port_id:
                    result[cid] = snap
        return result

    # --- OwnerAwareMarketIntelProvider（供散商／玩家讀取）---

    def _apply_local_departure_chalkboard(
        self,
        *,
        world: MultiCityWorld,
        observer_port_id: str,
        target_port_id: str,
        resolved_owner_key: str,
        base_snap: CityMarketIntel,
        current_tick: int,
    ) -> CityMarketIntel:
        """套用出發港牙行之本港出港報關粉筆註記（僅限他商、較所選快照更新且於有效視窗內）。"""
        if (
            not self._config.enable_local_departure_chalkboard
            or self._config.local_departure_projection_weight <= 0
        ):
            return base_snap
        by_dest = self._local_departures.get(observer_port_id)
        if not by_dest:
            return base_snap
        entries = by_dest.get(target_port_id)
        if not entries:
            return base_snap

        horizon_ticks = (
            self._config.local_departure_horizon_days * world.config.ticks_per_day
        )
        min_keep_tick = current_tick - horizon_ticks
        snap_tick = base_snap.observed_tick

        sum_raw_by_good: dict[str, int] = {}
        for entry in entries:
            if entry.owner_key == resolved_owner_key:
                continue
            if entry.departure_tick <= snap_tick:
                continue
            if entry.departure_tick < min_keep_tick or entry.departure_tick > current_tick:
                continue
            for gid, q_raw in entry.cargo_raw_by_good:
                sum_raw_by_good[gid] = sum_raw_by_good.get(gid, 0) + q_raw

        if not sum_raw_by_good:
            return base_snap

        weight = self._config.local_departure_projection_weight
        deltas_raw: dict[str, int] = {}
        for gid, tot_raw in sum_raw_by_good.items():
            add_raw = (tot_raw * weight.numerator) // weight.denominator
            if add_raw > 0:
                deltas_raw[gid] = add_raw
        if not deltas_raw:
            return base_snap
        return _clone_intel_with_stock_deltas(base_snap, deltas_raw)

    def get_trader_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,
        owner_account: str,
        current_tick: int,
    ) -> CityMarketIntel:
        """依「停靠港即時＋自家業主簿 ∪ 本港牙行（取較新）＋均值回歸＋可選粉筆註記＋全球急單」回傳散商估值快照。"""
        if city_id == observer_port_id:
            return capture_live_city_intel(
                world,
                city_id,
                current_tick=current_tick,
                include_buy_orders=True,
            )

        resolved_owner_key, owner_ledger = self._resolve_owner_key_and_ledger(
            owner_account
        )
        port_ledger = self._port_ledgers.get(observer_port_id)

        o_snap = owner_ledger.get(city_id) if owner_ledger is not None else None
        p_snap = port_ledger.get(city_id) if port_ledger is not None else None

        chosen: CityMarketIntel | None
        if o_snap is not None and p_snap is not None:
            chosen = o_snap if o_snap.observed_tick >= p_snap.observed_tick else p_snap
        else:
            chosen = o_snap if o_snap is not None else p_snap

        if chosen is None:
            base_snap = self._build_unknown_port_fallback(
                world,
                city_id,
                current_tick=current_tick,
            )
        else:
            base_snap = self._revert_snapshot_for_trader(
                world,
                chosen,
                current_tick=current_tick,
            )
        return self._apply_local_departure_chalkboard(
            world=world,
            observer_port_id=observer_port_id,
            target_port_id=city_id,
            resolved_owner_key=resolved_owner_key,
            base_snap=base_snap,
            current_tick=current_tick,
        )

    def get_all_trader_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        owner_account: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        """回傳全海圖所有港口在當前停靠港視角下對該散商可見之市場估值快照。"""
        return {
            cid: self.get_trader_city_intel(
                world,
                cid,
                observer_port_id=observer_port_id,
                owner_account=owner_account,
                current_tick=current_tick,
            )
            for cid in world.list_city_ids()
        }

    def get_guild_advisor_intels(
        self,
        world: MultiCityWorld,
        *,
        owner_account: str,
        legal_observer_port_ids: Iterable[str],
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        """依合法觀察港集合回傳商會戰略顧問可用之市場估值快照。

        - `legal_observer_port_ids` 內之港口（如母港辦事處與當下停港船所在港）回傳當下即時快照；
        - 其餘港口僅從「業主私人情報簿 ∪ 合法觀察港牙行簿」取最新快照並套用均值回歸；
        - 若 `legal_observer_port_ids` 為空（如自由商全船在海），嚴格只讀業主私人簿，絕不偷窺任何港口牙行。
        """
        legal_ports = frozenset(legal_observer_port_ids)
        _, owner_ledger = self._resolve_owner_key_and_ledger(owner_account)
        sorted_legal = tuple(sorted(legal_ports))
        result: dict[str, CityMarketIntel] = {}

        for cid in world.list_city_ids():
            if cid in legal_ports:
                result[cid] = capture_live_city_intel(
                    world,
                    cid,
                    current_tick=current_tick,
                    include_buy_orders=True,
                )
                continue

            best_snap = owner_ledger.get(cid) if owner_ledger is not None else None
            for pid in sorted_legal:
                p_ledger = self._port_ledgers.get(pid)
                p_snap = p_ledger.get(cid) if p_ledger is not None else None
                if p_snap is not None and (
                    best_snap is None or p_snap.observed_tick > best_snap.observed_tick
                ):
                    best_snap = p_snap

            if best_snap is None:
                result[cid] = self._build_unknown_port_fallback(
                    world,
                    cid,
                    current_tick=current_tick,
                )
            else:
                result[cid] = self._revert_snapshot_for_trader(
                    world,
                    best_snap,
                    current_tick=current_tick,
                )
        return result

    # --- 唯讀檢視與遙測 ---

    def port_ledger_snapshot(self, port_id: str) -> dict[str, CityMarketIntel]:
        """唯讀檢視指定港口牙行當下保管的各城原生快照。"""
        return dict(self._port_ledgers.get(port_id, {}))

    def owner_ledger_snapshot(
        self, owner_account: AccountId | str
    ) -> dict[str, CityMarketIntel]:
        """唯讀檢視指定業主當下保管的各城原生快照。"""
        if isinstance(owner_account, AccountId):
            key = owner_book_key(owner_account)
            return dict(self._owner_ledgers.get(key, {}))
        if owner_account in self._owner_ledgers:
            return dict(self._owner_ledgers[owner_account])
        trader_key = f"trader:{owner_account}"
        if trader_key in self._owner_ledgers:
            return dict(self._owner_ledgers[trader_key])
        return {}

    def local_departure_chalkboard_snapshot(
        self, observer_port_id: str, dest_port_id: str | None = None
    ) -> tuple[tuple[int, str, str, tuple[tuple[str, int], ...]], ...]:
        """唯讀檢視指定港口牙行當前保管之本港出港粉筆註記明細。"""
        by_dest = self._local_departures.get(observer_port_id)
        if not by_dest:
            return ()
        if dest_port_id is not None:
            entries = by_dest.get(dest_port_id, ())
            return tuple(
                (e.departure_tick, e.owner_key, e.dest_port_id, e.cargo_raw_by_good)
                for e in entries
            )
        all_items: list[tuple[int, str, str, tuple[tuple[str, int], ...]]] = []
        for d_id in sorted(by_dest.keys()):
            for e in by_dest[d_id]:
                all_items.append(
                    (e.departure_tick, e.owner_key, e.dest_port_id, e.cargo_raw_by_good)
                )
        return tuple(all_items)

    def fleet_mailbag_snapshot(self, fleet_id: str) -> dict[str, CityMarketIntel]:
        """唯讀檢視指定在途船隊隨船郵袋內容。"""
        return dict(self._carried_mailbags.get(fleet_id, {}))

    def world_intel_health_snapshot(
        self,
        world: MultiCityWorld,
        *,
        current_tick: int,
    ) -> BrokerIntelTelemetry:
        """計算全海圖 16 港牙行延遲情報年齡健康度摘要。"""
        city_ids = world.list_city_ids()
        ticks_per_day = world.config.ticks_per_day
        per_port: dict[str, BrokerPortAgeStats] = {}
        known_pairs = 0
        unknown_pairs = 0
        total_pairs = 0
        age_sum_days = Fraction(0)
        global_max_age_days = Fraction(0)

        for port_id in city_ids:
            ledger = self._port_ledgers.get(port_id, {})
            port_known = 0
            port_total_ext = 0
            port_age_sum = Fraction(0)
            port_max_age = Fraction(0)
            oldest_cid: str | None = None
            for ext_cid in city_ids:
                if ext_cid == port_id:
                    continue
                port_total_ext += 1
                total_pairs += 1
                snap = ledger.get(ext_cid)
                if snap is None:
                    unknown_pairs += 1
                    continue
                port_known += 1
                known_pairs += 1
                age_days = Fraction(
                    max(0, current_tick - snap.observed_tick),
                    ticks_per_day,
                )
                port_age_sum += age_days
                age_sum_days += age_days
                if oldest_cid is None or age_days > port_max_age:
                    port_max_age = age_days
                    oldest_cid = ext_cid
                if age_days > global_max_age_days:
                    global_max_age_days = age_days

            avg_port_age = (
                port_age_sum / port_known if port_known > 0 else Fraction(0)
            )
            per_port[port_id] = BrokerPortAgeStats(
                port_id=port_id,
                known_external_ports=port_known,
                total_external_ports=port_total_ext,
                avg_external_age_days=avg_port_age,
                max_external_age_days=port_max_age,
                oldest_external_port_id=oldest_cid,
            )

        avg_global_age = (
            age_sum_days / known_pairs if known_pairs > 0 else Fraction(0)
        )
        owner_count = len(self._owner_ledgers)
        avg_owner_known = (
            Fraction(sum(len(book) for book in self._owner_ledgers.values()), owner_count)
            if owner_count > 0
            else Fraction(0)
        )

        return BrokerIntelTelemetry(
            arrival_sync_count=self._arrival_sync_count,
            departure_sync_count=self._departure_sync_count,
            mailbag_deliveries=self._mailbag_deliveries,
            port_snapshots_updated_by_mailbag=self._port_snapshots_updated_by_mailbag,
            owner_snapshots_pulled_from_port=self._owner_snapshots_pulled_from_port,
            known_external_pairs=known_pairs,
            total_external_pairs=total_pairs,
            unknown_external_pairs=unknown_pairs,
            avg_external_age_days=avg_global_age,
            max_external_age_days=global_max_age_days,
            owner_count=owner_count,
            avg_owner_known_ports=avg_owner_known,
            per_port_stats=per_port,
        )
