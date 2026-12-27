"""《白銀世紀》G27 宿敵實業大商號總管（RivalTycoonDirector）。

職責範圍（純 Fraction／整數、零浮點、100% 決定性、嚴守非全知迷霧）：
1. 兩級格局：區域豪商（`general`，上限 4 商棧／1 實業專線）vs 遠洋巨賈（`wealthy`，上限 7 商棧／2 實業專線）。
2. 共用三方周轉金硬護欄（`compute_rival_capital_guard`）與防僵屍船隊自癒（閒置暫停投資＋同港安全整併）。
3. 每 15 日實業置產審查（非全知選址 → 開立 `TRADER` 私家商棧 → >=85% 住房率蓋民宅 → T2/T3 缺口加工坊與稀缺 T1 特產）。
4. 每 45 日（及新工坊竣工當日）`MerchantAutoRoute` 實業專線複審（虧損或斷料自動卸載退回 `TraderAI`）。
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction
from typing import TYPE_CHECKING, Any, Mapping

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
)
from silver_sim.construction import ConstructionStatus
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    FleetStatus,
    fleet_sell_to_market,
    transfer_fleet_to_warehouse,
)
from silver_sim.ledger import AccountId, AccountType
from silver_sim.rival_fleet_evolver import (
    IndustryProfile,
    PoliticsProfile,
    ResolvedRivalProfile,
    RivalTycoonConfig,
    TradeFleetProfile,
    compute_rival_capital_guard,
    resolve_rival_profile,
)
from silver_sim.settlement import ResidentClass
from silver_sim.warehouse import WarehouseOwnerType

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld

FNV_OFFSET_64: int = 0xCBF29CE484222325  # FNV-1a 64-bit offset basis（規格已定，跨語言 1:1）
FNV_PRIME_64: int = 0x100000001B3  # FNV-1a 64-bit prime（規格已定，跨語言 1:1）
MASK_64: int = 0xFFFFFFFFFFFFFFFF  # 64-bit unsigned wrap mask
MASK_63: int = 0x7FFFFFFFFFFFFFFF  # 63-bit positive modulo mask


def compute_deterministic_dwell_ticks(
    world_seed: int,
    arrival_tick: int,
    fleet_id: str,
    min_ticks: int,
    max_ticks: int,
) -> int:
    """跨語言（Python / GDScript）逐位元一致之 FNV-1a 64-bit 港口停泊延遲 tick 計算。"""
    if max_ticks <= 0 or arrival_tick <= 0:
        return 0
    lo = min(min_ticks, max_ticks)
    if lo < 0:
        lo = 0
    hi = max_ticks
    span = hi - lo + 1
    if span <= 1:
        return lo
    payload = f"{world_seed}:{arrival_tick}:{fleet_id}".encode("utf-8")
    h = FNV_OFFSET_64
    for b in payload:
        h = ((h ^ b) * FNV_PRIME_64) & MASK_64
    return lo + ((h & MASK_63) % span)


PRIORITY_T2_T3_GOODS: tuple[str, ...] = (
    "cloth",
    "tools",
    "liquor",
    "porcelain",
    "silk",
    "lacquerware",
    "tung_oil",
    "weapons",
    "cannons",
)
SCARCE_T1_GOODS: tuple[str, ...] = ("salt", "tea", "sugar", "hemp", "timber", "bricks", "ore")

DOCTRINE_GOOD_AFFINITY: Mapping[str, frozenset[str]] = {
    "industrial_monopolist": frozenset({"cloth", "tools", "porcelain", "silk", "lacquerware", "tung_oil"}),
    "ocean_galleon": frozenset({"silk", "porcelain", "tea", "sugar", "weapons", "cannons"}),
    "speculative_clipper": frozenset({"tea", "silk", "lacquerware", "liquor", "salt"}),
    "bulk_lifeline": frozenset({"cloth", "salt", "timber", "bricks", "tools", "liquor"}),
}


@dataclass(frozen=True)
class RivalRecipeEntry:
    recipe_id: str
    output_good_id: str
    tier: int
    worker_class: ResidentClass
    max_workers: int
    full_output_qty: Quantity
    full_input_demands: tuple[tuple[str, Quantity], ...]


@dataclass(frozen=True)
class RivalBuildCatalog:
    housing_standard_beds: int
    housing_build_days: int
    housing_required_materials: Mapping[str, Quantity]
    housing_cash_cost: Money
    workshop_build_days: int
    workshop_required_materials_by_tier: Mapping[int, Mapping[str, Quantity]]
    workshop_cash_cost_by_tier: Mapping[int, Money]
    recipes_by_output: Mapping[str, RivalRecipeEntry]
    base_prices: Mapping[str, Fraction]
    city_circles: Mapping[str, str]
    good_tiers: Mapping[str, int]


def _default_build_catalog_from_world(world: MultiCityWorld) -> RivalBuildCatalog | None:
    cat = getattr(world, "rival_build_catalog", None)
    return cat if isinstance(cat, RivalBuildCatalog) else None


def _estimate_materials_cost(
    mats: Mapping[str, Quantity], base_prices: Mapping[str, Fraction], qty_scale: int
) -> Fraction:
    total = Fraction(0, 1)
    for gid, q in mats.items():
        if q.raw > 0:
            total += Fraction(q.raw, qty_scale) * base_prices.get(gid, Fraction(10, 1))
    return total


class RivalTycoonDirector:
    """宿敵實業置產、專線調度與防僵屍自癒總管（Python 參考實作）。"""

    def __init__(
        self,
        config: RivalTycoonConfig,
        *,
        rival_doctrines: Mapping[str, str],
        rival_home_ports: Mapping[str, str],
        rival_starting_preset_id: str = "humble",
        build_catalog: RivalBuildCatalog | None = None,
        difficulty_preset: str = "",
        trade_fleet_profile: str = "",
        industry_profile: str = "",
        politics_profile: str = "",
    ) -> None:
        self._config = config
        self._rival_doctrines: dict[str, str] = dict(rival_doctrines)
        self._rival_home_ports: dict[str, str] = dict(rival_home_ports)
        self._starting_preset_id = rival_starting_preset_id
        self._build_catalog = build_catalog

        self._resolved_profile = resolve_rival_profile(
            config,
            difficulty_preset=difficulty_preset,
            trade_fleet=trade_fleet_profile,
            industry=industry_profile,
            politics=politics_profile,
        )
        self._difficulty_preset = self._resolved_profile.difficulty_preset
        self._trade_fleet_profile_id = self._resolved_profile.trade_fleet_id
        self._industry_profile_id = self._resolved_profile.industry_id
        self._politics_profile_id = self._resolved_profile.politics_id

        self._fleet_last_state: dict[str, tuple[str, bool, int]] = {}
        self._fleet_idle_days: dict[str, int] = {}
        self._investment_paused: dict[str, bool] = {}
        self._liner_assigned_day: dict[str, int] = {}
        self._last_workshop_count: dict[str, int] = {}
        self._last_consolidate_day: dict[str, int] = {}

        self._warehouses_established: int = 0
        self._workshops_started: int = 0
        self._workshops_t2_t3_started: int = 0
        self._workshops_t2_started: int = 0
        self._workshops_t3_started: int = 0
        self._workshops_started_by_good: dict[str, int] = {}
        self._housings_started: int = 0
        self._liners_assigned: int = 0
        self._liners_detached: int = 0
        self._orphan_liners_detached: int = 0
        self._liner_units_moved_raw: int = 0
        self._fleets_consolidated: int = 0
        self._properties_acquired: int = 0
        self._workshops_acquired: int = 0
        self._workshops_acquired_public: int = 0
        self._workshops_acquired_rival: int = 0
        self._housings_acquired: int = 0
        self._housings_acquired_public: int = 0
        self._housings_acquired_rival: int = 0
        self._private_inputs_procured_qty_raw: int = 0

    @property
    def config(self) -> RivalTycoonConfig:
        return self._config

    @property
    def active_rival_ids(self) -> tuple[str, ...]:
        return tuple(sorted(self._rival_doctrines.keys()))

    @property
    def difficulty_preset(self) -> str:
        return self._difficulty_preset

    @property
    def trade_fleet_profile(self) -> str:
        return self._trade_fleet_profile_id

    @property
    def industry_profile(self) -> str:
        return self._industry_profile_id

    @property
    def politics_profile(self) -> str:
        return self._politics_profile_id

    def resolved_profile(self) -> ResolvedRivalProfile:
        return self._resolved_profile

    def resolved_trade_fleet_profile(self) -> TradeFleetProfile:
        return self._resolved_profile.trade_fleet

    def resolved_industry_profile(self) -> IndustryProfile:
        return self._resolved_profile.industry

    def resolved_politics_profile(self) -> PoliticsProfile:
        return self._resolved_profile.politics

    def get_port_dwell_range(self) -> tuple[int, int]:
        tf = self._resolved_profile.trade_fleet
        return (int(tf.port_dwell_min_ticks), int(tf.port_dwell_max_ticks))

    def set_profiles(
        self,
        *,
        difficulty_preset: str = "",
        trade_fleet_profile: str = "",
        industry_profile: str = "",
        politics_profile: str = "",
    ) -> ResolvedRivalProfile:
        self._resolved_profile = resolve_rival_profile(
            self._config,
            difficulty_preset=difficulty_preset or self._difficulty_preset,
            trade_fleet=trade_fleet_profile,
            industry=industry_profile,
            politics=politics_profile,
        )
        self._difficulty_preset = self._resolved_profile.difficulty_preset
        self._trade_fleet_profile_id = self._resolved_profile.trade_fleet_id
        self._industry_profile_id = self._resolved_profile.industry_id
        self._politics_profile_id = self._resolved_profile.politics_id
        return self._resolved_profile

    @property
    def telemetry(self) -> dict[str, Any]:
        return {
            "difficulty_preset": self._difficulty_preset,
            "trade_fleet_profile": self._trade_fleet_profile_id,
            "industry_profile": self._industry_profile_id,
            "politics_profile": self._politics_profile_id,
            "warehouses_established": self._warehouses_established,
            "workshops_started": self._workshops_started,
            "workshops_t2_t3_started": self._workshops_t2_t3_started,
            "workshops_t2_started": self._workshops_t2_started,
            "workshops_t3_started": self._workshops_t3_started,
            "workshops_started_by_good": dict(self._workshops_started_by_good),
            "housings_started": self._housings_started,
            "liners_assigned": self._liners_assigned,
            "liners_detached": self._liners_detached,
            "orphan_liners_detached": self._orphan_liners_detached,
            "liner_units_moved_raw": self._liner_units_moved_raw,
            "fleets_consolidated": self._fleets_consolidated,
            "properties_acquired": self._properties_acquired,
            "workshops_acquired": self._workshops_acquired,
            "workshops_acquired_public": self._workshops_acquired_public,
            "workshops_acquired_rival": self._workshops_acquired_rival,
            "housings_acquired": self._housings_acquired,
            "housings_acquired_public": self._housings_acquired_public,
            "housings_acquired_rival": self._housings_acquired_rival,
            "private_inputs_procured_qty_raw": self._private_inputs_procured_qty_raw,
        }

    def set_build_catalog(self, catalog: RivalBuildCatalog | None) -> None:
        self._build_catalog = catalog

    def is_investment_paused(self, trader_id: str) -> bool:
        return bool(self._investment_paused.get(trader_id, False))

    def record_liner_action_qty_raw(self, fleet_id: str, qty_raw: int) -> None:
        if qty_raw > 0 and fleet_id in self._liner_assigned_day:
            self._liner_units_moved_raw += int(qty_raw)

    def snapshot_state(self) -> dict[str, Any]:
        return {
            "rival_doctrines": dict(self._rival_doctrines),
            "rival_home_ports": dict(self._rival_home_ports),
            "starting_preset_id": self._starting_preset_id,
            "difficulty_preset": self._difficulty_preset,
            "trade_fleet_profile": self._trade_fleet_profile_id,
            "industry_profile": self._industry_profile_id,
            "politics_profile": self._politics_profile_id,
            "fleet_idle_days": dict(self._fleet_idle_days),
            "investment_paused": dict(self._investment_paused),
            "liner_assigned_day": dict(self._liner_assigned_day),
            "last_workshop_count": dict(self._last_workshop_count),
            "last_consolidate_day": dict(self._last_consolidate_day),
            "warehouses_established": self._warehouses_established,
            "workshops_started": self._workshops_started,
            "workshops_t2_t3_started": self._workshops_t2_t3_started,
            "workshops_t2_started": self._workshops_t2_started,
            "workshops_t3_started": self._workshops_t3_started,
            "workshops_started_by_good": dict(self._workshops_started_by_good),
            "housings_started": self._housings_started,
            "liners_assigned": self._liners_assigned,
            "liners_detached": self._liners_detached,
            "orphan_liners_detached": self._orphan_liners_detached,
            "liner_units_moved_raw": self._liner_units_moved_raw,
            "fleets_consolidated": self._fleets_consolidated,
            "properties_acquired": self._properties_acquired,
            "workshops_acquired": self._workshops_acquired,
            "workshops_acquired_public": self._workshops_acquired_public,
            "workshops_acquired_rival": self._workshops_acquired_rival,
            "housings_acquired": self._housings_acquired,
            "housings_acquired_public": self._housings_acquired_public,
            "housings_acquired_rival": self._housings_acquired_rival,
            "private_inputs_procured_qty_raw": self._private_inputs_procured_qty_raw,
        }

    def to_save_dict(self) -> dict[str, Any]:
        return self.snapshot_state()

    def restore_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        if "starting_preset_id" in state:
            self._starting_preset_id = str(state["starting_preset_id"])
        if (
            "difficulty_preset" in state
            or "trade_fleet_profile" in state
            or "industry_profile" in state
            or "politics_profile" in state
        ):
            self._resolved_profile = resolve_rival_profile(
                self._config,
                difficulty_preset=str(state.get("difficulty_preset", self._difficulty_preset)),
                trade_fleet=str(state.get("trade_fleet_profile", "")),
                industry=str(state.get("industry_profile", "")),
                politics=str(state.get("politics_profile", "")),
            )
            self._difficulty_preset = self._resolved_profile.difficulty_preset
            self._trade_fleet_profile_id = self._resolved_profile.trade_fleet_id
            self._industry_profile_id = self._resolved_profile.industry_id
            self._politics_profile_id = self._resolved_profile.politics_id
        if isinstance(state.get("fleet_idle_days"), Mapping):
            self._fleet_idle_days = {str(k): int(v) for k, v in state["fleet_idle_days"].items()}
        if isinstance(state.get("investment_paused"), Mapping):
            self._investment_paused = {str(k): bool(v) for k, v in state["investment_paused"].items()}
        if isinstance(state.get("liner_assigned_day"), Mapping):
            self._liner_assigned_day = {str(k): int(v) for k, v in state["liner_assigned_day"].items()}
        if isinstance(state.get("last_workshop_count"), Mapping):
            self._last_workshop_count = {str(k): int(v) for k, v in state["last_workshop_count"].items()}
        if isinstance(state.get("last_consolidate_day"), Mapping):
            self._last_consolidate_day = {str(k): int(v) for k, v in state["last_consolidate_day"].items()}
        self._warehouses_established = int(state.get("warehouses_established", 0))
        self._workshops_started = int(state.get("workshops_started", 0))
        self._workshops_t2_t3_started = int(state.get("workshops_t2_t3_started", 0))
        self._workshops_t2_started = int(state.get("workshops_t2_started", 0))
        self._workshops_t3_started = int(state.get("workshops_t3_started", 0))
        if isinstance(state.get("workshops_started_by_good"), Mapping):
            self._workshops_started_by_good = {
                str(k): int(v) for k, v in state["workshops_started_by_good"].items()
            }
        self._housings_started = int(state.get("housings_started", 0))
        self._liners_assigned = int(state.get("liners_assigned", 0))
        self._liners_detached = int(state.get("liners_detached", 0))
        self._orphan_liners_detached = int(state.get("orphan_liners_detached", 0))
        self._liner_units_moved_raw = int(state.get("liner_units_moved_raw", 0))
        self._fleets_consolidated = int(state.get("fleets_consolidated", 0))
        self._properties_acquired = int(state.get("properties_acquired", 0))
        self._workshops_acquired = int(state.get("workshops_acquired", 0))
        self._workshops_acquired_public = int(state.get("workshops_acquired_public", 0))
        self._workshops_acquired_rival = int(state.get("workshops_acquired_rival", 0))
        self._housings_acquired = int(state.get("housings_acquired", 0))
        self._housings_acquired_public = int(state.get("housings_acquired_public", 0))
        self._housings_acquired_rival = int(state.get("housings_acquired_rival", 0))
        self._private_inputs_procured_qty_raw = int(state.get("private_inputs_procured_qty_raw", 0))

    def restore_save_dict(self, state: Mapping[str, Any] | None) -> None:
        self.restore_state(state)

    def _is_wealthy_tier(self, cash: Fraction) -> bool:
        return (
            self._starting_preset_id == "wealthy"
            or cash >= self._config.wealthy_cash_threshold
        )

    def _max_warehouses(self, cash: Fraction) -> int:
        ind = self._resolved_profile.industry
        return (
            ind.max_warehouses_wealthy
            if self._is_wealthy_tier(cash)
            else ind.max_warehouses_general
        )

    def _max_liners(self, cash: Fraction) -> int:
        ind = self._resolved_profile.industry
        return (
            ind.max_industrial_liner_fleets_wealthy
            if self._is_wealthy_tier(cash)
            else ind.max_industrial_liner_fleets_general
        )

    def _known_ports_for(self, world: MultiCityWorld, trader_id: str) -> set[str]:
        """嚴守非全知：僅含母港、自家已設商棧港、當前有駐船港、以及 BrokerIntel 已探明港。"""
        known: set[str] = set()
        hp = self._rival_home_ports.get(trader_id, "")
        if hp and hp in world.list_city_ids():
            known.add(hp)
        acct = AccountId(AccountType.TRADER, trader_id)
        for cid in world.list_city_ids():
            if world.get_trader_warehouse(cid, trader_id) is not None:
                known.add(cid)
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account == acct and fl.status is FleetStatus.DOCKED and fl.current_port_id:
                known.add(fl.current_port_id)
        intel_hook = world._intel_sync_hook  # noqa: SLF001
        snap_fn = getattr(intel_hook, "owner_ledger_snapshot", None) if intel_hook is not None else None
        if callable(snap_fn):
            ledger_map = snap_fn(acct)
            for cid, snap in ledger_map.items():
                if (
                    cid in world.list_city_ids()
                    and getattr(snap, "observed_tick", 0) > 0
                    and not getattr(snap, "is_unknown_fallback", False)
                ):
                    known.add(cid)
        return known

    def _trader_warehouse_ports(self, world: MultiCityWorld, trader_id: str) -> list[str]:
        return [
            cid
            for cid in world.list_city_ids()
            if world.get_trader_warehouse(cid, trader_id) is not None
        ]

    def _trader_workshops(self, world: MultiCityWorld, trader_id: str) -> list[tuple[str, Any]]:
        acct = AccountId(AccountType.TRADER, trader_id)
        out: list[tuple[str, Any]] = []
        for cid in world.list_city_ids():
            sim = world.get_city(cid)
            for ws in sim.workshops:
                if ws.owner_account == acct:
                    out.append((cid, ws))
        return out

    def _is_official_staple(self, world: MultiCityWorld, trader_id: str) -> bool:
        excl = getattr(world, "official_staple_trader_ids", ())
        if excl and trader_id in excl:
            return True
        fn = getattr(world, "is_official_staple_trader", None)
        return bool(callable(fn) and fn(trader_id))

    def _heal_stuck_fleet_route_and_cargo(
        self, world: MultiCityWorld, fl: Any, trader_id: str, day_index: int
    ) -> None:
        cur_port = fl.current_port_id or ""
        if world.get_player_auto_route(fl.fleet_id) is not None:
            world.clear_merchant_auto_route(fl.fleet_id)
            self._liner_assigned_day.pop(fl.fleet_id, None)
            self._liners_detached += 1
        world.set_fleet_dwell_until_tick(fl.fleet_id, 0)
        active_goods = sorted(fl.cargo_hold.list_active_goods())
        if not active_goods or not cur_port:
            return
        wh = world.get_trader_warehouse(cur_port, trader_id)
        if wh is not None:
            for gid in active_goods:
                avail_q = fl.cargo_hold.quantity_of(gid)
                if avail_q.raw > 0:
                    try:
                        transfer_fleet_to_warehouse(
                            fleet=fl,
                            warehouse=wh,
                            good_id=gid,
                            quantity=avail_q,
                        )
                    except Exception:
                        continue
            return
        sim = world.get_city(cur_port)
        acct = AccountId(AccountType.TRADER, trader_id)
        for gid in active_goods:
            avail_q = fl.cargo_hold.quantity_of(gid)
            if avail_q.raw <= 0:
                continue
            try:
                q = sim.market.quote_sell(gid, avail_q, counterparty=acct)
                if q.trade_amount.raw < q.city_tax_amount.raw + q.gov_tax_amount.raw:
                    continue
                fleet_sell_to_market(
                    fleet=fl,
                    market=sim.market,
                    round_index=day_index,
                    good_id=gid,
                    quantity=avail_q,
                )
            except Exception:
                continue

    def _choose_zombie_relocation_port(
        self,
        world: MultiCityWorld,
        trader_id: str,
        cur_port: str,
        has_cargo: bool,
        day_index: int,
        threshold: int,
    ) -> str:
        cands_all: list[tuple[Fraction, str]] = []
        cands_wh: list[tuple[Fraction, str]] = []
        for cid in world.list_city_ids():
            if cid == cur_port:
                continue
            try:
                route = world.sea_chart.shortest_route(cur_port, cid)
            except Exception:
                continue
            entry = (route.total_distance_cells, cid)
            cands_all.append(entry)
            if has_cargo and world.get_trader_warehouse(cid, trader_id) is not None:
                cands_wh.append(entry)
        pool = cands_wh if cands_wh else cands_all
        if not pool:
            return ""
        pool.sort(key=lambda item: (item[0], item[1]))
        span = min(4, len(pool))
        idx = (day_index // max(1, threshold)) % span
        return pool[idx][1]

    def _update_idle_and_heal_zombies(
        self, world: MultiCityWorld, day_index: int, tick_idx: int
    ) -> None:
        threshold = max(1, self._config.zombie_idle_days_threshold)
        all_fleets = list(world.fleet_registry.list_fleets())
        by_trader: dict[str, list[Any]] = {
            tid: []
            for tid in self.active_rival_ids
            if not self._is_official_staple(world, tid)
        }
        live_fids: set[str] = set()

        for fl in all_fleets:
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            tid = fl.owner_account.entity_id
            if tid not in by_trader:
                continue
            live_fids.add(fl.fleet_id)
            by_trader[tid].append(fl)
            cargo_sum = sum(fl.cargo_hold.quantity_of(g).raw for g in fl.cargo_hold.list_goods())
            cur_port = fl.current_port_id or ""
            active_voyage = fl.voyage is not None or fl.is_repairing(tick_idx) or fl.in_combat
            state = (cur_port, active_voyage, cargo_sum)
            prev = self._fleet_last_state.get(fl.fleet_id)
            if not active_voyage and prev == state and fl.status is FleetStatus.DOCKED:
                self._fleet_idle_days[fl.fleet_id] = self._fleet_idle_days.get(fl.fleet_id, 0) + 1
            else:
                self._fleet_idle_days[fl.fleet_id] = 0
            self._fleet_last_state[fl.fleet_id] = state

        for fid in list(self._fleet_idle_days.keys()):
            if fid not in live_fids:
                self._fleet_idle_days.pop(fid, None)
                self._fleet_last_state.pop(fid, None)
                self._liner_assigned_day.pop(fid, None)

        min_stay_ticks = int(world.config.port_min_stay_ticks)
        tavern_mgr = getattr(world, "tavern_manager", None)

        for tid in self.active_rival_ids:
            if tid not in by_trader:
                continue
            fls = sorted(by_trader[tid], key=lambda f: f.fleet_id)
            _, _, avail = compute_rival_capital_guard(world, tid, self._config)
            has_long_idle = any(self._fleet_idle_days.get(fl.fleet_id, 0) >= threshold for fl in fls)
            self._investment_paused[tid] = (avail <= 0) or has_long_idle

            # 階段 1：解除僵死船隊之卡住專線（含 pause_with_alert 停用殘留）、清除停泊鎖、安全卸載或變現滯留餘貨
            for fl in fls:
                if (
                    fl.status is FleetStatus.DOCKED
                    and fl.current_port_id
                    and not fl.is_repairing(tick_idx)
                    and not fl.in_combat
                    and fl.voyage is None
                    and self._fleet_idle_days.get(fl.fleet_id, 0) >= threshold
                ):
                    self._heal_stuck_fleet_route_and_cargo(world, fl, tid, day_index)

            # 階段 2：防僵屍自癒：同港有 >= 2 支閒置空艙自由船隊，安全併入較大船隊並移除冗餘空殼
            idle_by_port: dict[str, list[Any]] = {}
            for fl in fls:
                if (
                    fl.status is FleetStatus.DOCKED
                    and fl.current_port_id
                    and not fl.is_repairing(tick_idx)
                    and not fl.in_combat
                    and fl.voyage is None
                    and not world._has_active_auto_route(fl)  # noqa: SLF001
                    and sum(fl.cargo_hold.quantity_of(g).raw for g in fl.cargo_hold.list_goods()) == 0
                    and self._fleet_idle_days.get(fl.fleet_id, 0) >= threshold
                ):
                    idle_by_port.setdefault(fl.current_port_id, []).append(fl)

            removed_fids: set[str] = set()
            max_ships = max(1, self._resolved_profile.trade_fleet.max_ships_per_fleet)
            acct = AccountId(AccountType.TRADER, tid)
            for pid in sorted(idle_by_port.keys()):
                group = sorted(idle_by_port[pid], key=lambda f: (-len(f.ships), f.fleet_id))
                if len(group) < 2:
                    continue
                target = group[0]
                for donor in group[1:]:
                    if len(target.ships) >= max_ships:
                        break
                    if len(target.ships) + len(donor.ships) <= max_ships:
                        try:
                            donor_ships = list(donor.ships)
                            if world.accounting_engine is not None:
                                world.accounting_engine.retire_fleets_for_reorg(
                                    owner_account=acct, fleet_ids=(donor.fleet_id,)
                                )
                            world.fleet_registry.remove_fleet(donor.fleet_id)
                            for sh in donor_ships:
                                world.fleet_registry.add_ship_to_fleet(target.fleet_id, sh)
                                world.fleet_registry.reserve_ship_id(sh.ship_id)
                            self._fleet_idle_days.pop(donor.fleet_id, None)
                            self._fleet_last_state.pop(donor.fleet_id, None)
                            removed_fids.add(donor.fleet_id)
                            self._fleet_idle_days[target.fleet_id] = 0
                            self._fleets_consolidated += 1
                            self._last_consolidate_day[tid] = day_index
                        except Exception:
                            continue
                    else:
                        slots = max_ships - len(target.ships)
                        donor_ships = list(donor.ships)
                        if slots <= 0 or slots >= len(donor_ships):
                            continue
                        split_idx = len(donor_ships) - slots
                        kept_ships = tuple(donor_ships[:split_idx])
                        moved_ships = tuple(donor_ships[split_idx:])
                        target_ship_ids = {sh.ship_id for sh in target.ships}
                        if any(sh.ship_id in target_ship_ids for sh in moved_ships):
                            continue
                        try:
                            orig_donor_ships = donor.ships
                            target_ships_next = tuple(list(target.ships) + list(moved_ships))
                            donor.replace_ships(kept_ships)
                            try:
                                target.replace_ships(target_ships_next)
                            except Exception:
                                donor.replace_ships(orig_donor_ships)
                                raise
                            self._fleet_idle_days[donor.fleet_id] = 0
                            self._fleet_idle_days[target.fleet_id] = 0
                            self._fleets_consolidated += 1
                            self._last_consolidate_day[tid] = day_index
                        except Exception:
                            continue

            # 階段 3：對仍長期滯留（單隊或整併達上限後剩餘）之僵死船隊補齊水手並確定性派往鄰近活躍港交回 TraderAI
            for fl in fls:
                if fl.fleet_id in removed_fids:
                    continue
                if self._fleet_idle_days.get(fl.fleet_id, 0) < threshold:
                    continue
                if (
                    fl.status is not FleetStatus.DOCKED
                    or not fl.current_port_id
                    or fl.voyage is not None
                    or fl.in_combat
                    or fl.is_repairing(tick_idx)
                    or not fl.ships
                ):
                    continue
                cur_p = fl.current_port_id
                if not fl.has_min_crew_to_depart and tavern_mgr is not None and tavern_mgr.enabled:
                    try:
                        tavern_mgr.auto_resupply_docked_fleet(world, fl, cur_p, day_index)
                    except Exception:
                        pass
                if (
                    not fl.has_min_crew_to_depart
                    or fl.is_repairing(tick_idx)
                    or world.fleet_requires_mandatory_repair(fl)
                ):
                    continue
                if tick_idx < fl.earliest_departure_tick(min_stay_ticks):
                    continue
                c_sum_r = sum(fl.cargo_hold.quantity_of(g).raw for g in fl.cargo_hold.list_goods())
                dest_p = self._choose_zombie_relocation_port(
                    world, tid, cur_p, c_sum_r > 0, day_index, threshold
                )
                if not dest_p:
                    continue
                try:
                    world.depart_fleet_with_hooks(
                        fleet_id=fl.fleet_id,
                        destination_port_id=dest_p,
                        current_tick=tick_idx,
                    )
                    self._fleet_idle_days[fl.fleet_id] = 0
                    self._fleet_last_state[fl.fleet_id] = ("", True, c_sum_r)
                except Exception:
                    continue

    def _can_branch_to_port(
        self,
        world: MultiCityWorld,
        trader_id: str,
        cash: Fraction,
        city_id: str,
        cat: RivalBuildCatalog,
    ) -> bool:
        if self._is_wealthy_tier(cash):
            return True
        home = self._rival_home_ports.get(trader_id, "")
        if not home or city_id == home:
            return True
        hc = cat.city_circles.get(home, "")
        cc = cat.city_circles.get(city_id, "")
        if hc and cc and hc == cc:
            return True
        # 或海圖直連鄰港
        for lane in world.sea_chart.neighbors(home):
            if lane.to_node_id == city_id or lane.from_node_id == city_id:
                return True
        return False

    def _try_establish_branch_warehouse(
        self,
        world: MultiCityWorld,
        trader_id: str,
        cat: RivalBuildCatalog,
        known_ports: set[str],
        cash: Fraction,
        avail: Fraction,
        day_index: int,
    ) -> bool:
        if not self._resolved_profile.industry.industrial_expansion_enabled:
            return False
        owned_wh_ports = set(self._trader_warehouse_ports(world, trader_id))
        if len(owned_wh_ports) >= self._max_warehouses(cash):
            return False
        fee_frac = self._config.warehouse_establish_fee
        if avail < fee_frac:
            return False
        fee_raw = Money.from_fraction(
            fee_frac, world.config.money_scale, rounding=MoneyRounding.CITY_PAYS
        ).raw
        home = self._rival_home_ports.get(trader_id, "")

        # 優先開母港商棧，其次選已探明且允許設點的高價值港
        candidates: list[tuple[int, str]] = []
        for cid in sorted(known_ports):
            if cid in owned_wh_ports:
                continue
            if not self._can_branch_to_port(world, trader_id, cash, cid, cat):
                continue
            sim = world.get_city(cid)
            score = 0
            if cid == home:
                score += 1000
            score += len(sim.market.specialty_goods) * 100
            # 有直連海路加分
            if home and cid != home:
                for lane in world.sea_chart.neighbors(home):
                    if lane.to_node_id == cid or lane.from_node_id == cid:
                        score += 40
                        break
            candidates.append((-score, cid))
        if not candidates:
            return False
        candidates.sort()
        chosen = candidates[0][1]
        ok = world.establish_trader_warehouse(trader_id=trader_id, city_id=chosen, fee_raw=fee_raw)
        if ok:
            self._warehouses_established += 1
        return ok

    def _max_concurrent_constructions(self, cash: Fraction) -> int:
        return 2 if self._is_wealthy_tier(cash) else 1

    def _count_active_construction_sites(self, world: MultiCityWorld, trader_id: str) -> int:
        acct = AccountId(AccountType.TRADER, trader_id)
        cnt = 0
        for cid in world.list_city_ids():
            cm = world.get_city(cid).construction_manager
            if cm is None:
                continue
            for p in cm.active_projects():
                if p.owner_account == acct:
                    cnt += 1
        return cnt

    def _estimate_workshop_daily_net_margin(
        self,
        sim: Any,
        acct: AccountId,
        output_good_id: str,
        full_output_qty_raw: int,
        full_input_demands: tuple[tuple[str, Quantity], ...] | list[tuple[str, Quantity]],
        worker_class: ResidentClass,
        max_workers: int,
        tier: int,
        qty_scale: int,
    ) -> Fraction:
        """按當下公開市價（含實質港稅、工資與地租）估算單座工坊滿編日均邊際貢獻。"""
        mkt = sim.market
        eff_tax = mkt.effective_trade_tax_rate(counterparty=acct)
        rev = Fraction(full_output_qty_raw, qty_scale) * mkt.current_price(output_good_id)
        inp_cost = Fraction(0, 1)
        for ig, iq in full_input_demands:
            inp_cost += Fraction(iq.raw, qty_scale) * mkt.current_price(ig)
        inp_with_tax = inp_cost * (Fraction(1, 1) + eff_tax)
        wage_unit = sim.config.wages_by_class.get(worker_class, Fraction(0, 1))
        wage_cost = Fraction(max_workers, 1) * wage_unit
        land_rent_cost = Fraction(0, 1)
        if getattr(sim.config, "land_rent_enabled", False):
            rent_base = sim.config.workshop_land_rent_by_tier.get(tier, Fraction(0, 1))
            rent_mult = sim._effective_workshop_land_rent_multiplier(acct)  # noqa: SLF001
            land_rent_cost = rent_base * rent_mult
        return rev - inp_with_tax - wage_cost - land_rent_cost

    def _has_viable_input_supply(
        self,
        world: MultiCityWorld,
        trader_id: str,
        city_id: str,
        output_good_id: str,
        full_output_qty_raw: int,
        full_input_demands: tuple[tuple[str, Quantity], ...] | list[tuple[str, Quantity]],
        worker_class: ResidentClass,
        max_workers: int,
        tier: int,
        cash: Fraction,
    ) -> bool:
        """原料供應鏈盡職調查：每項原料須滿足本地市集充裕且加工為正，或自有產地商棧＋可用專線運力。"""
        if not full_input_demands:
            return True
        acct = AccountId(AccountType.TRADER, trader_id)
        sim = world.get_city(city_id)
        mkt = sim.market
        qty_scale = world.config.qty_scale
        buffer_days = self._config.workshop_input_buffer_days
        spot_margin = self._estimate_workshop_daily_net_margin(
            sim=sim,
            acct=acct,
            output_good_id=output_good_id,
            full_output_qty_raw=full_output_qty_raw,
            full_input_demands=full_input_demands,
            worker_class=worker_class,
            max_workers=max_workers,
            tier=tier,
            qty_scale=qty_scale,
        )
        spot_profitable = spot_margin > 0

        owned_wh_ports = self._trader_warehouse_ports(world, trader_id)
        trader_fleets = [
            f for f in world.fleet_registry.list_fleets() if f.owner_account == acct
        ]
        active_liners = [
            f for f in trader_fleets if world._has_active_auto_route(f)  # noqa: SLF001
        ]
        has_free_liner_cap = len(active_liners) < self._max_liners(cash)

        for ig, iq in full_input_demands:
            need_buf_raw = iq.raw * buffer_days
            # 路徑 A：當地公開市集現貨充裕且按當下市價（含稅、工資與地租）加工邊際為正
            if spot_profitable and mkt.max_buyable_quantity(ig).raw >= need_buf_raw:
                continue
            # 路徑 B：自身已於該原料產地港設有商棧，且尚有可用專線運力或既有專線直供本港
            has_origin_wh = any(
                cp != city_id and ig in world.get_city(cp).market.specialty_goods
                for cp in owned_wh_ports
            )
            if has_origin_wh:
                if has_free_liner_cap:
                    continue
                has_existing_supply_liner = False
                for fl in active_liners:
                    route = world.get_player_auto_route(fl.fleet_id)
                    if route is None:
                        continue
                    has_src = False
                    has_dst = False
                    for stop in route.stops:
                        for act in stop.actions:
                            if act.good_id != ig:
                                continue
                            if act.action_type in (
                                AutoRouteActionType.BUY_FROM_MARKET,
                                AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                            ):
                                has_src = True
                            if (
                                stop.port_id == city_id
                                and act.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE
                            ):
                                has_dst = True
                    if has_src and has_dst:
                        has_existing_supply_liner = True
                        break
                if has_existing_supply_liner:
                    continue
            return False
        return True

    def _procure_private_warehouse_inputs(
        self,
        world: MultiCityWorld,
        trader_id: str,
        day_index: int,
    ) -> None:
        """對稱補齊私家工坊閉環：每日從當地公開市集採購正毛利在職加工工坊之缺口原料存入私倉。"""
        acct = AccountId(AccountType.TRADER, trader_id)
        qty_scale = world.config.qty_scale
        m_scale = world.config.money_scale
        buffer_days = self._config.workshop_input_buffer_days
        _cash, _reserve, avail = compute_rival_capital_guard(world, trader_id, self._config)
        avail_raw = (avail.numerator * m_scale) // avail.denominator
        if avail_raw <= 0:
            return

        for cid in self._trader_warehouse_ports(world, trader_id):
            if avail_raw <= 0:
                break
            wh = world.get_trader_warehouse(cid, trader_id)
            if wh is None:
                continue
            sim = world.get_city(cid)
            mkt = sim.market
            target_raw_by_good: dict[str, int] = {}
            for ws in sim.workshops:
                if (
                    ws.owner_account != acct
                    or ws.is_mothballed
                    or not ws.full_input_demands
                ):
                    continue
                net_margin = self._estimate_workshop_daily_net_margin(
                    sim=sim,
                    acct=acct,
                    output_good_id=ws.output_good_id,
                    full_output_qty_raw=ws.full_output_qty.raw,
                    full_input_demands=ws.full_input_demands,
                    worker_class=ws.worker_class,
                    max_workers=ws.max_workers,
                    tier=ws.tier,
                    qty_scale=qty_scale,
                )
                if net_margin <= 0:
                    continue
                for ig, iq in ws.full_input_demands:
                    target_raw_by_good[ig] = (
                        target_raw_by_good.get(ig, 0) + iq.raw * buffer_days
                    )
            for gid in sorted(target_raw_by_good.keys()):
                if avail_raw <= 0:
                    break
                target_raw = target_raw_by_good[gid]
                have_raw = wh.quantity_of(gid).raw
                deficit_raw = target_raw - have_raw
                if deficit_raw <= 0:
                    continue
                max_mkt_raw = mkt.max_buyable_quantity(gid).raw
                buy_raw = min(deficit_raw, max_mkt_raw)
                buy_units = buy_raw // qty_scale
                if buy_units <= 0:
                    continue
                buy_q = Quantity(raw=buy_units * qty_scale, scale=qty_scale)
                q = mkt.quote_buy(gid, buy_q, counterparty=acct)
                cost_raw = -q.counterparty_net_cash_delta.raw
                if cost_raw > avail_raw:
                    est_units = (avail_raw * buy_units) // cost_raw if cost_raw > 0 else 0
                    chosen_units = 0
                    while est_units > 0:
                        cand_q = Quantity(raw=est_units * qty_scale, scale=qty_scale)
                        cand_quote = mkt.quote_buy(gid, cand_q, counterparty=acct)
                        cand_cost = -cand_quote.counterparty_net_cash_delta.raw
                        if cand_cost <= avail_raw:
                            chosen_units = est_units
                            buy_q = cand_q
                            cost_raw = cand_cost
                            break
                        est_units -= 1
                    if chosen_units <= 0:
                        continue
                try:
                    mkt.buy_from_city(
                        round_index=day_index,
                        buyer_account=acct,
                        good_id=gid,
                        quantity=buy_q,
                        buyer_warehouse=wh,
                    )
                    avail_raw = max(0, avail_raw - cost_raw)
                    self._private_inputs_procured_qty_raw += buy_q.raw
                except Exception:
                    continue

    def _clear_private_warehouse_surplus(
        self,
        world: MultiCityWorld,
        trader_id: str,
        day_index: int,
    ) -> None:
        """100% 玩家對等：將宿敵私家商棧中超出自用工坊備料與在建建材的剩餘成品售入當地港口市集，避免工坊只出不進導致現金流乾涸。"""
        acct = AccountId(AccountType.TRADER, trader_id)
        qty_scale = world.config.qty_scale
        input_buffer_days = self._config.workshop_input_buffer_days
        for cid in self._trader_warehouse_ports(world, trader_id):
            wh = world.get_trader_warehouse(cid, trader_id)
            if wh is None:
                continue
            sim = world.get_city(cid)
            reserve_raw: dict[str, int] = {}
            for ws in sim.workshops:
                if ws.owner_account == acct and not ws.is_mothballed:
                    for ig, iq in ws.full_input_demands:
                        reserve_raw[ig] = reserve_raw.get(ig, 0) + iq.raw * input_buffer_days
            cm = sim.construction_manager
            if cm is not None:
                for p in cm.active_projects():
                    if p.owner_account != acct:
                        continue
                    for mg, rq in p.required_materials:
                        rem_m = max(0, rq.raw - p.delivered_of(mg, qty_scale).raw)
                        if rem_m > 0:
                            reserve_raw[mg] = reserve_raw.get(mg, 0) + rem_m
            for gid in sorted(wh.list_goods()):
                have_raw = wh.quantity_of(gid).raw
                keep_raw = reserve_raw.get(gid, 0)
                excess_raw = have_raw - keep_raw
                sell_raw = (excess_raw // qty_scale) * qty_scale
                if sell_raw <= 0:
                    continue
                sell_q = Quantity(raw=sell_raw, scale=qty_scale)
                q = sim.market.quote_sell(gid, sell_q, counterparty=acct)
                if q.trade_amount.raw <= q.city_tax_amount.raw + q.gov_tax_amount.raw:
                    continue
                sim.market.sell_to_city(
                    round_index=day_index,
                    seller_account=acct,
                    good_id=gid,
                    quantity=sell_q,
                    seller_warehouse=wh,
                )

    def _try_start_housing(
        self,
        world: MultiCityWorld,
        trader_id: str,
        cat: RivalBuildCatalog,
        wh_ports: list[str],
        cash: Fraction,
        avail: Fraction,
        day_index: int,
    ) -> bool:
        if not self._resolved_profile.industry.industrial_expansion_enabled:
            return False
        if self._count_active_construction_sites(world, trader_id) >= self._max_concurrent_constructions(cash):
            return False
        acct = AccountId(AccountType.TRADER, trader_id)
        est_mat_cost = _estimate_materials_cost(
            cat.housing_required_materials, cat.base_prices, world.config.qty_scale
        )
        cash_cost_frac = cat.housing_cash_cost.to_fraction()
        total_need = cash_cost_frac + (est_mat_cost * Fraction(3, 2))
        if avail < total_need:
            return False
        occ_threshold = self._config.housing_trigger_occupancy_ratio

        for cid in wh_ports:
            sim = world.get_city(cid)
            cm = sim.construction_manager
            if cm is None:
                continue
            # 同一港口同時最多 1 個該商號在建民宅
            if any(
                p.owner_account == acct and p.housing_spec is not None
                for p in cm.active_projects()
            ):
                continue
            total_beds = sim.total_beds
            total_pop = sim.total_population
            if total_beds <= 0:
                continue
            if Fraction(total_pop, total_beds) < occ_threshold:
                continue
            hq = cm.housing_zone_quota
            if hq is None or hq.next_ring_for_beds(cat.housing_standard_beds) is None:
                continue
            wh = world.get_trader_warehouse(cid, trader_id)
            if wh is None:
                continue
            try:
                proj = sim.start_housing_construction(
                    owner_account=acct,
                    owner_warehouse=wh,
                    beds=cat.housing_standard_beds,
                    required_materials=cat.housing_required_materials,
                    base_prices=cat.base_prices,
                    total_build_days=cat.housing_build_days,
                    cash_cost=cat.housing_cash_cost,
                    round_index=day_index,
                )
                grid = world.city_grid_of(cid) if hasattr(world, "city_grid_of") else None
                if grid is not None:
                    bid = proj.housing_spec.building_id if proj.housing_spec is not None else proj.project_id
                    grid.place_construction_site(
                        job_id=proj.project_id,
                        target_kind="housing",
                        target_sub_id=bid,
                        owner_id=trader_id,
                        good_id="",
                        tier=1,
                        variant=1,
                        w=2,
                        h=2,
                    )
                self._housings_started += 1
                return True
            except Exception:
                continue
        return False

    def _free_workers_for_class(self, sim: Any, w_cls: ResidentClass) -> int:
        pop = sim.populations.get(w_cls, 0)
        use_active = bool(self._config.use_active_workers_for_greenfield_check)
        used = sum(
            (ws.active_workers if use_active else ws.max_workers)
            for ws in sim.workshops
            if not ws.is_mothballed and ws.worker_class is w_cls
        )
        return max(0, pop - used)

    def _can_build_greenfield_for_class(
        self, world: MultiCityWorld, sim: Any, w_cls: ResidentClass, max_workers: int
    ) -> bool:
        same_ws = [
            ws
            for ws in sim.workshops
            if not ws.is_mothballed and ws.worker_class is w_cls
        ]
        ce = getattr(world, "_city_expansion_handler", None)
        ce_cfg = getattr(ce, "config", None) if ce is not None else None
        if same_ws and ce_cfg is not None:
            sum_active = sum(ws.active_workers for ws in same_ws)
            sum_cap = sum(ws.effective_max_workers for ws in same_ws)
            min_occ = ce_cfg.existing_workshop_min_occupancy_ratio
            if sum_cap <= 0 or Fraction(sum_active, sum_cap) < min_occ:
                return False

        free_w = self._free_workers_for_class(sim, w_cls)
        if w_cls in (ResidentClass.MIDDLE, ResidentClass.ELITE) and ce_cfg is not None:
            lower_cls = (
                ResidentClass.POOR if w_cls is ResidentClass.MIDDLE else ResidentClass.MIDDLE
            )
            sat_cfg = getattr(sim.config, "satisfaction_config", None)
            pop_cfg = getattr(sim.config, "population_flow_config", None)
            if sat_cfg is not None and pop_cfg is not None:
                if sim.satisfactions.get(lower_cls, Fraction(0, 1)) >= sat_cfg.migration_threshold:
                    lower_pop = sim.populations.get(lower_cls, 0)
                    proj_frac = (
                        Fraction(lower_pop, 1)
                        * pop_cfg.daily_upgrade_rate_cap
                        * Fraction(ce_cfg.upgrade_base_lookahead_days, 1)
                    )
                    free_w += proj_frac.numerator // proj_frac.denominator
        return free_w >= max(1, max_workers // 2)

    def _try_start_workshop(
        self,
        world: MultiCityWorld,
        trader_id: str,
        cat: RivalBuildCatalog,
        wh_ports: list[str],
        cash: Fraction,
        avail: Fraction,
        day_index: int,
    ) -> bool:
        ind = self._resolved_profile.industry
        if not ind.industrial_expansion_enabled:
            return False
        if self._count_active_construction_sites(world, trader_id) >= self._max_concurrent_constructions(cash):
            return False
        acct = AccountId(AccountType.TRADER, trader_id)
        doc = self._rival_doctrines.get(trader_id, "bulk_lifeline")
        aff_goods = DOCTRINE_GOOD_AFFINITY.get(doc, frozenset())
        qty_scale = world.config.qty_scale
        ce = getattr(world, "_city_expansion_handler", None)
        ce_cfg = getattr(ce, "config", None) if ce is not None else None

        best_score = Fraction(-10**9, 1)
        best_pick: tuple[str, RivalRecipeEntry] | None = None

        for cid in wh_ports:
            sim = world.get_city(cid)
            cm = sim.construction_manager
            if cm is None:
                continue
            if any(
                p.owner_account == acct and p.workshop_spec is not None
                for p in cm.active_projects()
            ):
                continue
            if sum(1 for ws in sim.workshops if ws.owner_account == acct) >= ind.greenfield_max_workshops_per_city:
                continue
            mkt = sim.market
            for gid in sorted(cat.recipes_by_output.keys()):
                rec = cat.recipes_by_output[gid]
                if gid not in sim.tracked_goods and gid not in mkt.specialty_goods:
                    continue
                is_t2_t3 = rec.tier >= 2 or gid in PRIORITY_T2_T3_GOODS
                if not is_t2_t3 and gid not in mkt.specialty_goods:
                    continue
                # 檢查可用工人餘裕（含預瞻期可晉升勞力與既有同階工坊 80% 滿編護欄）
                if not self._can_build_greenfield_for_class(
                    world, sim, rec.worker_class, rec.max_workers
                ):
                    continue
                req_mats = cat.workshop_required_materials_by_tier.get(rec.tier)
                cash_cost = cat.workshop_cash_cost_by_tier.get(rec.tier)
                if req_mats is None or cash_cost is None:
                    continue
                est_mat = _estimate_materials_cost(req_mats, cat.base_prices, qty_scale)
                if avail < cash_cost.to_fraction() + (
                    est_mat * self._config.greenfield_materials_buffer_multiplier
                ):
                    continue
                # 計算毛利與毛利率護欄
                out_px = mkt.current_price(gid)
                base_px = cat.base_prices.get(gid, Fraction(0, 1))
                rev = Fraction(rec.full_output_qty.raw, qty_scale) * out_px
                inp_cost = Fraction(0, 1)
                for ig, iq in rec.full_input_demands:
                    inp_cost += Fraction(iq.raw, qty_scale) * mkt.current_price(ig)
                margin = rev - inp_cost
                if rev <= 0 or margin <= 0:
                    continue
                if ce_cfg is not None and (margin / rev) < ce_cfg.min_expansion_margin_ratio:
                    continue
                # 以 Market 內建五段價格帶（含 _pricing_reference_rate 與特產加寬保護）判斷缺口與過剩
                band = int(mkt.current_band(gid))
                is_high_px = (
                    ce_cfg is not None
                    and base_px > 0
                    and out_px >= base_px * ce_cfg.high_price_ratio_of_base
                )
                is_shortage = band <= self._config.greenfield_shortage_band_threshold
                if band > self._config.greenfield_max_price_band and not is_high_px:
                    continue
                if self._config.greenfield_require_shortage_or_high_price and not (
                    is_shortage or is_high_px
                ):
                    continue
                if rec.full_input_demands and not self._has_viable_input_supply(
                    world=world,
                    trader_id=trader_id,
                    city_id=cid,
                    output_good_id=gid,
                    full_output_qty_raw=rec.full_output_qty.raw,
                    full_input_demands=rec.full_input_demands,
                    worker_class=rec.worker_class,
                    max_workers=rec.max_workers,
                    tier=rec.tier,
                    cash=cash,
                ):
                    continue
                score = margin
                if is_t2_t3:
                    score += self._config.greenfield_t2_t3_score_bonus
                if gid in aff_goods:
                    score += self._config.greenfield_doctrine_affinity_bonus
                if is_shortage:
                    score += self._config.greenfield_shortage_score_bonus
                if score > best_score:
                    best_score = score
                    best_pick = (cid, rec)

        if best_pick is None:
            return False
        cid, rec = best_pick
        sim = world.get_city(cid)
        wh = world.get_trader_warehouse(cid, trader_id)
        if wh is None:
            return False
        req_mats = cat.workshop_required_materials_by_tier[rec.tier]
        cash_cost = cat.workshop_cash_cost_by_tier[rec.tier]
        try:
            proj = sim.start_workshop_construction(
                owner_account=acct,
                owner_warehouse=wh,
                worker_class=rec.worker_class,
                max_workers=rec.max_workers,
                output_good_id=rec.output_good_id,
                full_output_qty=rec.full_output_qty,
                full_input_demands=rec.full_input_demands,
                required_materials=req_mats,
                base_prices=cat.base_prices,
                total_build_days=cat.workshop_build_days,
                cash_cost=cash_cost,
                round_index=day_index,
                recipe_id=rec.recipe_id,
                tier=rec.tier,
            )
            grid = world.city_grid_of(cid) if hasattr(world, "city_grid_of") else None
            if grid is not None:
                wid = proj.workshop_spec.workshop_id if proj.workshop_spec is not None else proj.project_id
                grid.place_construction_site(
                    job_id=proj.project_id,
                    target_kind="workshop",
                    target_sub_id=wid,
                    owner_id=trader_id,
                    good_id=rec.output_good_id,
                    tier=rec.tier,
                    variant=1,
                    w=2,
                    h=2,
                )
            self._workshops_started += 1
            if rec.tier >= 2 or rec.output_good_id in PRIORITY_T2_T3_GOODS:
                self._workshops_t2_t3_started += 1
            if rec.tier == 2:
                self._workshops_t2_started += 1
            elif rec.tier >= 3:
                self._workshops_t3_started += 1
            self._workshops_started_by_good[rec.output_good_id] = (
                self._workshops_started_by_good.get(rec.output_good_id, 0) + 1
            )
            return True
        except Exception:
            return False

    def _review_liners(
        self,
        world: MultiCityWorld,
        trader_id: str,
        known_ports: set[str],
        cash: Fraction,
        day_index: int,
        tick_idx: int,
        force_assign: bool = False,
    ) -> None:
        acct = AccountId(AccountType.TRADER, trader_id)
        workshops = self._trader_workshops(world, trader_id)
        trader_fleets = sorted(
            (f for f in world.fleet_registry.list_fleets() if f.owner_account == acct),
            key=lambda f: f.fleet_id,
        )
        active_liners = [f for f in trader_fleets if world._has_active_auto_route(f)]  # noqa: SLF001

        # 1) 卸載虧損超過 45 日或已無工坊之專線
        detached_now: set[str] = set()
        if not force_assign:
            for fl in list(active_liners):
                assigned_d = self._liner_assigned_day.get(fl.fleet_id, day_index)
                if not workshops:
                    world.clear_merchant_auto_route(fl.fleet_id)
                    self._liner_assigned_day.pop(fl.fleet_id, None)
                    self._liners_detached += 1
                    active_liners.remove(fl)
                    detached_now.add(fl.fleet_id)
                    continue
                if day_index - assigned_d >= self._config.liner_review_interval_days:
                    route = world.get_player_auto_route(fl.fleet_id)
                    if route is not None:
                        b = route.route_pnl_bucket
                        net = (
                            int(b.get("sales_revenue_raw", 0))
                            - int(b.get("cogs_raw", 0))
                            - int(b.get("trade_tax_raw", 0))
                            - int(b.get("crew_wages_raw", 0))
                            - int(b.get("ship_repair_raw", 0))
                            - int(b.get("lighterage_fee_raw", 0))
                        )
                        if net < 0 or self._fleet_idle_days.get(fl.fleet_id, 0) >= self._config.zombie_idle_days_threshold:
                            world.clear_merchant_auto_route(fl.fleet_id)
                            self._liner_assigned_day.pop(fl.fleet_id, None)
                            self._liners_detached += 1
                            active_liners.remove(fl)
                            detached_now.add(fl.fleet_id)

        # 2) 指派空閒船隊掛載 MerchantAutoRoute 服務自家工坊鏈（排除當輪剛卸載或已停滯超門檻之船隊，交回 TraderAI 脫困）
        if not self._resolved_profile.industry.industrial_expansion_enabled:
            return
        cap = self._max_liners(cash)
        if not workshops or len(active_liners) >= cap:
            return
        free_fleets = [
            f
            for f in trader_fleets
            if f.status is FleetStatus.DOCKED
            and not f.is_repairing(tick_idx)
            and not f.in_combat
            and f.ships
            and f.fleet_id not in detached_now
            and self._fleet_idle_days.get(f.fleet_id, 0) < self._config.zombie_idle_days_threshold
            and not world._has_active_auto_route(f)  # noqa: SLF001
            and sum(f.cargo_hold.quantity_of(g).raw for g in f.cargo_hold.list_goods()) == 0
        ]
        if not free_fleets:
            return
        ws_port, ws = sorted(
            workshops, key=lambda pair: (-pair[1].tier, pair[0], pair[1].output_good_id)
        )[0]
        if world.get_trader_warehouse(ws_port, trader_id) is None:
            return
        out_gid = ws.output_good_id
        other_ports = sorted(p for p in known_ports if p != ws_port and p in world.list_city_ids())
        if not other_ports:
            return

        if ws.full_input_demands:
            in_gid = ws.full_input_demands[0][0]
            raw_port = other_ports[0]
            for cp in other_ports:
                if in_gid in world.get_city(cp).market.specialty_goods:
                    raw_port = cp
                    break
            stops = (
                AutoRouteStop(
                    port_id=raw_port,
                    actions=(
                        AutoRouteAction(action_type=AutoRouteActionType.SELL_TO_MARKET, good_id=out_gid),
                        AutoRouteAction(action_type=AutoRouteActionType.BUY_FROM_MARKET, good_id=in_gid),
                    ),
                ),
                AutoRouteStop(
                    port_id=ws_port,
                    actions=(
                        AutoRouteAction(action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE, good_id=in_gid),
                        AutoRouteAction(action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE, good_id=out_gid),
                    ),
                ),
            )
        else:
            dest_port = other_ports[0]
            for cp in other_ports:
                if out_gid not in world.get_city(cp).market.specialty_goods:
                    dest_port = cp
                    break
            stops = (
                AutoRouteStop(
                    port_id=ws_port,
                    actions=(
                        AutoRouteAction(action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE, good_id=out_gid),
                    ),
                ),
                AutoRouteStop(
                    port_id=dest_port,
                    actions=(
                        AutoRouteAction(action_type=AutoRouteActionType.SELL_TO_MARKET, good_id=out_gid),
                    ),
                ),
            )

        chosen_fl = free_fleets[0]
        route = PlayerAutoRoute(
            stops=stops,
            sea_chart=world.sea_chart,
            start_stop_index=0,
            enabled=True,
        )
        world.set_merchant_auto_route(chosen_fl.fleet_id, route)
        self._liner_assigned_day[chosen_fl.fleet_id] = day_index
        self._liners_assigned += 1

    def _city_grid_has_buildable_plot(
        self, world: MultiCityWorld, city_id: str, kind: str
    ) -> bool:
        grid = world.city_grid_of(city_id) if hasattr(world, "city_grid_of") else None
        if grid is None:
            return True
        return grid.choose_ward_placement(kind=kind, w=2, h=2) is not None

    def detach_orphaned_liners_for_trader(
        self,
        world: MultiCityWorld,
        trader_id: str,
        *,
        city_id: str | None = None,
        lost_input_goods: frozenset[str] | set[str] | None = None,
        lost_output_good: str | None = None,
    ) -> int:
        acct = AccountId(AccountType.TRADER, trader_id)
        trader_fleets = sorted(
            (f for f in world.fleet_registry.list_fleets() if f.owner_account == acct),
            key=lambda f: f.fleet_id,
        )
        owned_inputs_cache: dict[str, set[str]] = {}
        owned_outputs_cache: dict[str, set[str]] = {}

        def _ensure_city_goods(cid: str) -> None:
            if cid in owned_inputs_cache:
                return
            ins: set[str] = set()
            outs: set[str] = set()
            sim = world.get_city(cid)
            for ws in sim.workshops:
                if ws.owner_account == acct:
                    outs.add(ws.output_good_id)
                    for ig, _iq in ws.full_input_demands:
                        ins.add(ig)
            owned_inputs_cache[cid] = ins
            owned_outputs_cache[cid] = outs

        detached = 0
        for fl in trader_fleets:
            if not world._has_active_auto_route(fl):  # noqa: SLF001
                continue
            route = world.get_player_auto_route(fl.fleet_id)
            if route is None:
                continue
            is_orphan = False
            for stop in route.stops:
                if city_id is not None and stop.port_id != city_id:
                    continue
                if stop.port_id not in world.list_city_ids():
                    continue
                _ensure_city_goods(stop.port_id)
                for act in stop.actions:
                    if act.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
                        if (lost_input_goods is None or act.good_id in lost_input_goods) and (
                            act.good_id not in owned_inputs_cache[stop.port_id]
                        ):
                            is_orphan = True
                            break
                    elif act.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE:
                        if (lost_output_good is None or act.good_id == lost_output_good) and (
                            act.good_id not in owned_outputs_cache[stop.port_id]
                        ):
                            is_orphan = True
                            break
                if is_orphan:
                    break
            if is_orphan:
                world.clear_merchant_auto_route(fl.fleet_id)
                self._liner_assigned_day.pop(fl.fleet_id, None)
                self._fleet_idle_days[fl.fleet_id] = 0
                self._liners_detached += 1
                self._orphan_liners_detached += 1
                detached += 1
        return detached

    def on_workshop_ownership_lost(
        self,
        world: MultiCityWorld,
        prev_owner_id: str,
        city_id: str,
        lost_input_goods: frozenset[str] | set[str],
        lost_output_good: str,
    ) -> int:
        detached = self.detach_orphaned_liners_for_trader(
            world,
            prev_owner_id,
            city_id=city_id,
            lost_input_goods=lost_input_goods,
            lost_output_good=lost_output_good,
        )
        self._last_workshop_count[prev_owner_id] = len(
            self._trader_workshops(world, prev_owner_id)
        )
        return detached

    def _try_acquire_property(
        self,
        world: MultiCityWorld,
        trader_id: str,
        wh_ports: list[str],
        avail: Fraction,
        *,
        distressed_only: bool,
        cash: Fraction | None = None,
    ) -> bool:
        from silver_sim.property_acquisition import VALUATION_BASIS_NAV_FLOOR

        if not self._config.property_acquisition_enabled:
            return False
        if not wh_ports or avail <= 0:
            return False
        acct = AccountId(AccountType.TRADER, trader_id)
        if cash is None:
            cash, _res, _av = compute_rival_capital_guard(world, trader_id, self._config)
        m_scale = world.config.money_scale
        avail_raw = (avail.numerator * m_scale) // avail.denominator
        if avail_raw <= 0:
            return False
        pg = world.polity_governance
        req_tier = (
            int(pg.config.min_tier_for_property)
            if (pg is not None and pg.enabled)
            else 0
        )
        prefer_gf = bool(self._config.prefer_greenfield_when_land_available)
        min_tier_gf = int(self._config.opportunistic_mna_min_tier_when_land_available)
        doc = self._rival_doctrines.get(trader_id, "bulk_lifeline")
        aff_goods = DOCTRINE_GOOD_AFFINITY.get(doc, frozenset())

        best_key: tuple[int, int, str, str, str] | None = None
        best_pick: tuple[str, str, str, bool] | None = None

        for cid in sorted(wh_ports):
            if pg is not None and pg.enabled:
                if pg.standing_tier_for_city(acct, cid) < req_tier:
                    continue
            sim = world.get_city(cid)
            has_ws_plot = self._city_grid_has_buildable_plot(world, cid, "workshop")
            has_h_plot = self._city_grid_has_buildable_plot(world, cid, "housing")
            if not distressed_only and has_ws_plot and has_h_plot:
                continue
            # 1) 檢索可收購工坊（若空地尚存且啟用 Greenfield First，場景 B 僅狙擊高階不良資產，場景 A 須工坊地塊已滿）
            allow_ws_in_port = distressed_only or (not has_ws_plot)
            if allow_ws_in_port:
                for ws in sim.workshops:
                    if ws.owner_account.account_type is AccountType.PLAYER:
                        continue
                    if ws.owner_account == acct:
                        continue
                    if distressed_only and prefer_gf and has_ws_plot and ws.tier < min_tier_gf:
                        continue
                    q = world.quote_workshop_acquisition(acct, cid, ws.workshop_id)
                    if not q.can_acquire or q.final_price_raw > avail_raw:
                        continue
                    is_distressed = q.valuation_basis == VALUATION_BASIS_NAV_FLOOR
                    is_public = ws.owner_account.account_type in (
                        AccountType.CITY,
                        AccountType.CITY_LORD,
                        AccountType.CITY_TREASURY,
                    )
                    if distressed_only:
                        if not is_distressed:
                            continue
                        if (not is_public) and (not ws.is_mothballed):
                            continue
                        if ws.output_good_id not in aff_goods and ws.output_good_id not in PRIORITY_T2_T3_GOODS:
                            continue
                    else:
                        if not (is_public or is_distressed):
                            continue
                    if ws.full_input_demands and not self._has_viable_input_supply(
                        world=world,
                        trader_id=trader_id,
                        city_id=cid,
                        output_good_id=ws.output_good_id,
                        full_output_qty_raw=ws.full_output_qty.raw,
                        full_input_demands=ws.full_input_demands,
                        worker_class=ws.worker_class,
                        max_workers=ws.max_workers,
                        tier=ws.tier,
                        cash=cash,
                    ):
                        continue
                    score = 0
                    if is_distressed:
                        score += 500
                    if ws.output_good_id in aff_goods:
                        score += 250
                    if ws.tier >= 2:
                        score += 180
                    if ws.active_workers > 0 and not ws.is_mothballed:
                        score += 120
                    if q.zone_ring == "inner_core":
                        score += 80
                    elif q.zone_ring == "city_outer":
                        score += 40
                    if is_public:
                        score += 60
                    cand_key = (-score, q.final_price_raw, cid, "workshop", ws.workshop_id)
                    if best_key is None or cand_key < best_key:
                        best_key = cand_key
                        best_pick = ("workshop", cid, ws.workshop_id, is_public)

            # 2) Scene A（滿民宅地塊突圍）亦檢索民宅
            if not distressed_only and (not has_h_plot):
                for hb in sim.housing_buildings:
                    if hb.owner_account.account_type is AccountType.PLAYER:
                        continue
                    if hb.owner_account == acct:
                        continue
                    q_h = world.quote_housing_acquisition(acct, cid, hb.building_id)
                    if not q_h.can_acquire or q_h.final_price_raw > avail_raw:
                        continue
                    is_distressed_h = q_h.valuation_basis == VALUATION_BASIS_NAV_FLOOR
                    is_public_h = hb.owner_account.account_type in (
                        AccountType.CITY,
                        AccountType.CITY_LORD,
                        AccountType.CITY_TREASURY,
                    )
                    if not (is_public_h or is_distressed_h):
                        continue
                    score_h = 100
                    if is_distressed_h:
                        score_h += 200
                    if is_public_h:
                        score_h += 60
                    if q_h.zone_ring == "inner_core":
                        score_h += 60
                    cand_key_h = (-score_h, q_h.final_price_raw, cid, "housing", hb.building_id)
                    if best_key is None or cand_key_h < best_key:
                        best_key = cand_key_h
                        best_pick = ("housing", cid, hb.building_id, is_public_h)

        if best_pick is None:
            return False
        kind, cid_p, tid_p, is_pub_pick = best_pick
        if kind == "workshop":
            res = world.execute_workshop_acquisition(acct, cid_p, tid_p)
            if res.ok:
                self._properties_acquired += 1
                self._workshops_acquired += 1
                if is_pub_pick:
                    self._workshops_acquired_public += 1
                else:
                    self._workshops_acquired_rival += 1
                return True
        else:
            res = world.execute_housing_acquisition(acct, cid_p, tid_p)
            if res.ok:
                self._properties_acquired += 1
                self._housings_acquired += 1
                if is_pub_pick:
                    self._housings_acquired_public += 1
                else:
                    self._housings_acquired_rival += 1
                return True
        return False

    def on_day_end(self, world: MultiCityWorld, day_index: int, tick_idx: int) -> None:
        if not self._config.enabled or not self._config.director_enabled:
            return
        # 關鍵紅線：即使 maritime_only（關閉實業擴張），仍必須每日常駐防僵屍自癒與投資暫停巡檢
        self._update_idle_and_heal_zombies(world, day_index, tick_idx)

        ind = self._resolved_profile.industry
        if not ind.industrial_expansion_enabled:
            for tid in self.active_rival_ids:
                self.detach_orphaned_liners_for_trader(world, tid)
            return

        cat = self._build_catalog or _default_build_catalog_from_world(world)
        ind_interval = ind.industrial_review_interval_days
        ind_due = (ind_interval > 0 and day_index > 0 and day_index % ind_interval == 0)
        liner_due = (day_index > 0 and day_index % self._config.liner_review_interval_days == 0)
        prefer_gf = bool(self._config.prefer_greenfield_when_land_available)

        for tid in self.active_rival_ids:
            # 每日巡檢孤兒專線、從當地市集補齊在職加工工坊缺口原料，並將超額產出售回市集
            self.detach_orphaned_liners_for_trader(world, tid)
            self._procure_private_warehouse_inputs(world, tid, day_index)
            self._clear_private_warehouse_surplus(world, tid, day_index)

            workshops_now = len(self._trader_workshops(world, tid))
            prev_ws = self._last_workshop_count.get(tid, workshops_now)
            ws_completed = workshops_now > prev_ws
            self._last_workshop_count[tid] = workshops_now

            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
            known_ports = self._known_ports_for(world, tid) if (ind_due or liner_due or ws_completed) else set()

            if ind_due and cat is not None and not self.is_investment_paused(tid) and avail > 0:
                wh_ports = self._trader_warehouse_ports(world, tid)
                # 1) 若尚未達商棧上限且資金充裕，優先開母港或關鍵分號商棧
                did_act = self._try_establish_branch_warehouse(
                    world, tid, cat, known_ports, cash, avail, day_index
                )
                if did_act:
                    cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
                    wh_ports = self._trader_warehouse_ports(world, tid)

                if prefer_gf:
                    # 2) G29 Greenfield First：有空地優先新建民宅與缺口工坊
                    if not did_act and wh_ports:
                        did_act = self._try_start_housing(world, tid, cat, wh_ports, cash, avail, day_index)
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
                    if not did_act and wh_ports:
                        did_act = self._try_start_workshop(world, tid, cat, wh_ports, cash, avail, day_index)
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
                    # 3) 場景 B：空地充裕時僅狙擊 tier >= opportunistic_mna_min_tier 之 nav_floor 不良資產
                    if not did_act and wh_ports:
                        did_act = self._try_acquire_property(
                            world, tid, wh_ports, avail, distressed_only=True, cash=cash
                        )
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
                else:
                    # 舊順序：先不良抄底再新建
                    if not did_act and wh_ports:
                        did_act = self._try_acquire_property(
                            world, tid, wh_ports, avail, distressed_only=True, cash=cash
                        )
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
                    if not did_act and wh_ports:
                        did_act = self._try_start_housing(world, tid, cat, wh_ports, cash, avail, day_index)
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
                    if not did_act and wh_ports:
                        did_act = self._try_start_workshop(world, tid, cat, wh_ports, cash, avail, day_index)
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)

                # 4) G27B 場景 A：滿地塊突圍，改為收購坊廂公產或非商首不良資產
                if not did_act and wh_ports:
                    self._try_acquire_property(
                        world, tid, wh_ports, avail, distressed_only=False, cash=cash
                    )

            if liner_due or ws_completed:
                self._review_liners(
                    world, tid, known_ports, cash, day_index, tick_idx, force_assign=ws_completed
                )
