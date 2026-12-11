"""F2 牙行延遲情報系統（完整版：16 港牙行情報簿＋業主私人情報簿＋靠港／出航隨船郵袋雙向同步＋連續均值回歸）。

規格依據：
- docs/design/economy_v10.md §7.3, §8.5, §11.E（嚴禁跨商偷窺、嚴禁 0-tick 跨海接力、連續均值回歸、
  全球即時廣播急單、B-1 顧問讀取本港牙行原生快照）
"""

from __future__ import annotations

import time
from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.buy_orders import BuyOrderPurpose, effective_buy_order_unit_price
from silver_sim.fixed_point import Quantity
from silver_sim.ledger import AccountId
from silver_sim.pricing import DailyConsumptionSnapshot
from silver_sim.trader_ai import (
    BuyOrderIntelEntry,
    CityMarketIntel,
    capture_live_city_intel,
)

if TYPE_CHECKING:
    from silver_sim.fleet import Fleet
    from silver_sim.world import MultiCityWorld


# 全球海圖公開廣播之港口收購單用途（L4A 第三步：城市糧食救援急單 RELIEF 僅隨牙行快照流轉，嚴禁全局廣播）
GLOBAL_BROADCAST_BUY_ORDER_PURPOSES: frozenset[BuyOrderPurpose] = frozenset(
    {BuyOrderPurpose.CONSTRUCTION}
)


def owner_book_key(owner_account: AccountId | str) -> str:
    """將業主識別轉為確定性字串鍵（嚴格區分帳號類型與 entity_id）。"""
    if isinstance(owner_account, AccountId):
        return f"{owner_account.account_type.value}:{owner_account.entity_id}"
    return owner_account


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
        self._phase_timings: dict[str, float] | None = None

        # 每 tick 重複比價時共用意義相同之均值回歸 CityMarketIntel 實例，避免冗餘浮點快取重建
        self._reverted_cache_tick: int = -1
        self._reverted_cache: dict[
            tuple[str, int, tuple[tuple[str, tuple[tuple[int, int, int], ...]], ...]],
            tuple[CityMarketIntel | None, CityMarketIntel],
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
        self._reverted_cache_tick = -1
        self._reverted_cache.clear()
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
        self._departure_sync_count += 1
        self._record_sync_elapsed(t0)

    def _live_broadcast_buy_orders_for_city(
        self,
        world: MultiCityWorld,
        city_id: str,
    ) -> tuple[
        dict[str, tuple[BuyOrderIntelEntry, ...]],
        tuple[tuple[str, tuple[tuple[int, int, int], ...]], ...],
    ]:
        """擷取指定城市目前對全海圖公開廣播之急單（排除僅隨牙行流轉之 RELIEF 等用途）。"""
        city = world.get_city(city_id)
        book = city.buy_order_book
        if book.is_empty():
            return {}, ()
        market = city.market
        city_wh_id = city.city_warehouse.warehouse_id
        buy_orders: dict[str, tuple[BuyOrderIntelEntry, ...]] = {}
        fingerprint_items: list[tuple[str, tuple[tuple[int, int, int], ...]]] = []
        for gid in sorted(book.active_good_ids()):
            active = [
                o
                for o in book.active_orders_for_good(gid, market)
                if o.purpose in GLOBAL_BROADCAST_BUY_ORDER_PURPOSES
            ]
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
                        purpose=o.purpose,
                        deposits_to_city_market=(
                            o.destination_warehouse_id == city_wh_id
                        ),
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
        return buy_orders, tuple(fingerprint_items)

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
            live_orders, orders_key = self._live_broadcast_buy_orders_for_city(
                world, city_id
            )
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
        """對散商使用之外港過期快照套用連續庫存天數均值回歸，並疊加「全球廣播急單 ＋ 牙行隨船收購單」。"""
        if self._reverted_cache_tick != current_tick:
            self._reverted_cache.clear()
            self._reverted_cache_tick = current_tick

        if self._config.global_broadcast_buy_orders:
            live_broadcast, orders_key = self._live_broadcast_buy_orders_for_city(
                world, raw_snap.city_id
            )
            merged_orders: dict[str, tuple[BuyOrderIntelEntry, ...]] = {}
            all_ord_gids = set(raw_snap.buy_orders_by_good.keys()) | set(
                live_broadcast.keys()
            )
            for gid in sorted(all_ord_gids):
                delayed_entries = [
                    e
                    for e in raw_snap.buy_orders_by_good.get(gid, ())
                    if e.purpose not in GLOBAL_BROADCAST_BUY_ORDER_PURPOSES
                ]
                bcast_entries = list(live_broadcast.get(gid, ()))
                combined = delayed_entries + bcast_entries
                if combined:
                    combined.sort(key=lambda e: e.effective_unit_price, reverse=True)
                    merged_orders[gid] = tuple(combined)
            orders = merged_orders
        else:
            orders = dict(raw_snap.buy_orders_by_good)
            orders_key = tuple(
                (
                    gid,
                    tuple(
                        (
                            e.remaining_qty.raw,
                            e.effective_unit_price.numerator,
                            e.effective_unit_price.denominator,
                        )
                        for e in entries
                    ),
                )
                for gid, entries in sorted(orders.items())
            )

        cache_key = (raw_snap.city_id, id(raw_snap), orders_key)
        cached_pair = self._reverted_cache.get(cache_key)
        if cached_pair is not None and cached_pair[0] is raw_snap:
            return cached_pair[1]

        age_ticks = max(0, current_tick - raw_snap.observed_tick)
        if age_ticks <= 0:
            if not self._config.global_broadcast_buy_orders or orders == dict(
                raw_snap.buy_orders_by_good
            ):
                self._reverted_cache[cache_key] = (raw_snap, raw_snap)
                return raw_snap
            reverted_snap = CityMarketIntel(
                city_id=raw_snap.city_id,
                qty_scale=raw_snap.qty_scale,
                money_scale=raw_snap.money_scale,
                trade_tax_rate=raw_snap.trade_tax_rate,
                price_model=raw_snap.price_model,
                daily_consumption=raw_snap.daily_consumption,
                specialty_goods=raw_snap.specialty_goods,
                stocks_by_good=raw_snap.stocks_by_good,
                observed_tick=raw_snap.observed_tick,
                buy_orders_by_good=orders,
                true_daily_consumption=raw_snap.true_daily_consumption,
                local_daily_production=raw_snap.local_daily_production,
                total_population=raw_snap.total_population,
                active_workshop_counts_by_good=raw_snap.active_workshop_counts_by_good,
                is_unknown_fallback=raw_snap.is_unknown_fallback,
            )
            self._reverted_cache[cache_key] = (raw_snap, reverted_snap)
            return reverted_snap

        age_days = Fraction(age_ticks, world.config.ticks_per_day)
        horizon = Fraction(self._config.reversion_horizon_days, 1)
        weight = Fraction(1, 1) if age_days >= horizon else (age_days / horizon)
        one_minus_w = Fraction(1, 1) - weight
        qty_scale = raw_snap.qty_scale
        qty_scale_frac = Fraction(qty_scale, 1)

        new_stocks: dict[str, Quantity] = {}
        for gid, orig_qty in raw_snap.stocks_by_good.items():
            cons_ref = raw_snap.consumption_of(gid)
            if cons_ref <= 0:
                new_stocks[gid] = orig_qty
                continue
            obs_days = orig_qty.to_fraction() / cons_ref
            target_days = (
                self._config.stale_specialty_target_days
                if raw_snap.local_production_of(gid) > 0
                else self._config.stale_non_specialty_target_days
            )
            reverted_days = obs_days * one_minus_w + target_days * weight
            reverted_raw_frac = reverted_days * cons_ref * qty_scale_frac
            raw_val = max(
                0, reverted_raw_frac.numerator // reverted_raw_frac.denominator
            )
            new_stocks[gid] = Quantity(raw=raw_val, scale=qty_scale)

        reverted_snap = CityMarketIntel(
            city_id=raw_snap.city_id,
            qty_scale=qty_scale,
            money_scale=raw_snap.money_scale,
            trade_tax_rate=raw_snap.trade_tax_rate,
            price_model=raw_snap.price_model,
            daily_consumption=raw_snap.daily_consumption,
            specialty_goods=raw_snap.specialty_goods,
            stocks_by_good=new_stocks,
            observed_tick=raw_snap.observed_tick,
            buy_orders_by_good=orders,
            true_daily_consumption=raw_snap.true_daily_consumption,
            local_daily_production=raw_snap.local_daily_production,
            total_population=raw_snap.total_population,
            active_workshop_counts_by_good=raw_snap.active_workshop_counts_by_good,
            is_unknown_fallback=False,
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

    def get_trader_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,
        owner_account: str,
        current_tick: int,
    ) -> CityMarketIntel:
        """依「停靠港即時＋自家業主簿 ∪ 本港牙行（取較新）＋均值回歸＋全球急單」回傳散商估值快照。"""
        if city_id == observer_port_id:
            return capture_live_city_intel(
                world,
                city_id,
                current_tick=current_tick,
                include_buy_orders=True,
            )

        owner_ledger = self._owner_ledgers.get(owner_account)
        if owner_ledger is None and ":" not in owner_account:
            owner_ledger = self._owner_ledgers.get(f"trader:{owner_account}")
        port_ledger = self._port_ledgers.get(observer_port_id)

        o_snap = owner_ledger.get(city_id) if owner_ledger is not None else None
        p_snap = port_ledger.get(city_id) if port_ledger is not None else None

        chosen: CityMarketIntel | None
        if o_snap is not None and p_snap is not None:
            chosen = o_snap if o_snap.observed_tick >= p_snap.observed_tick else p_snap
        else:
            chosen = o_snap if o_snap is not None else p_snap

        if chosen is None:
            return self._build_unknown_port_fallback(
                world,
                city_id,
                current_tick=current_tick,
            )
        return self._revert_snapshot_for_trader(
            world,
            chosen,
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
