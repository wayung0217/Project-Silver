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
    ACTION_MODE_AUTO,
    ACTION_MODE_FULL,
    CREW_REFILL_MIN,
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    clear_fleet_hold_safely,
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
    _deterministic_str_hash,
    compute_rival_capital_guard,
    resolve_rival_profile,
)
from silver_sim.sea_chart import compute_voyage_ticks
from silver_sim.settlement import ResidentClass
from silver_sim.warehouse import WarehouseOwnerType

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld

FNV_OFFSET_64: int = 0xCBF29CE484222325  # FNV-1a 64-bit offset basis（規格已定，跨語言 1:1）
FNV_PRIME_64: int = 0x100000001B3  # FNV-1a 64-bit prime（規格已定，跨語言 1:1）
MASK_64: int = 0xFFFFFFFFFFFFFFFF  # 64-bit unsigned wrap mask
MASK_63: int = 0x7FFFFFFFFFFFFFFF  # 63-bit positive modulo mask

# G38 W1A 宿敵專線模板、防扎堆評分與克制改建常數（集中管理，零硬編碼）
LINER_PREFIX_IND: str = "rival_ind_"
LINER_PREFIX_COM: str = "rival_com_"
MAX_TEMPLATE_A_INPUTS: int = 3
MAX_TEMPLATE_A_SUPPLIER_STOPS: int = 3
SUSTAINED_LOSS_MIN_LOOPS: int = 2
DEFAULT_REBUILD_COOLDOWN_DAYS: int = 90
DEFAULT_REBUILD_LOSS_WINDOW_DAYS: int = 30
DEFAULT_REBUILD_CASH_COST_MULT: Fraction = Fraction(1, 1)
DEFAULT_REBUILD_MAT_BUF_MULT: Fraction = Fraction(2, 1)
SAME_ROUTE_CROWDING_PENALTY: int = 150
OWN_WAREHOUSE_PAIR_BONUS: int = 200
ONE_WAREHOUSE_PAIR_BONUS: int = 80
CROSS_CIRCLE_BONUS: int = 100
DOCTRINE_GOOD_MATCH_BONUS: int = 60
SPECIALTY_SUPPLIER_BONUS: int = 1000
IN_STOCK_SUPPLIER_BONUS: int = 500
AVOID_PAIR_PENALTY: int = 10000
PERCENT_SCALE: int = 100
HASH_TIE_MOD: int = 100
DEFAULT_MAX_TRAMP_FLEETS: int = 2
DEFAULT_EMPTY_LOOP_REPLAN: int = 2
DEFAULT_LINER_REVIEW_INTERVAL_DAYS: int = 15
ZOMBIE_RELOC_POOL_SPAN: int = 4
HOUSING_MAT_BUF_NUM: int = 3
HOUSING_MAT_BUF_DEN: int = 2
REBUILD_SCORE_FLOOR: int = -(10**9)
# G38 W1A CI 修復：宿敵專線航程上限與距離扣分（單位：ticks / 評分點；對應 max_cargo_hold_ticks 比例）
DEFAULT_TRADER_MAX_CARGO_HOLD_TICKS: int = 336  # 無設定時備援最長持倉 tick 數（14 日）
LINER_MAX_ONE_WAY_HOLD_NUM: int = 2  # 優先專線單程航時上限比例分子（2/3 = 224 ticks = 約 9.3 日，對齊 Template A）
LINER_MAX_ONE_WAY_HOLD_DEN: int = 3  # 優先專線單程航時上限比例分母
TEMPLATE_B_DEST_MIN_BASE_PRICE_NUM: int = 1  # Template B 目的港防傾銷地板價分子（1/2 = 0.50x 基準價）
TEMPLATE_B_DEST_MIN_BASE_PRICE_DEN: int = 2  # Template B 目的港防傾銷地板價分母
LINER_FALLBACK_ONE_WAY_HOLD_NUM: int = 3  # 無近程港時之備援單程航時上限分子（3/4 = 252 ticks）
LINER_FALLBACK_ONE_WAY_HOLD_DEN: int = 4  # 無近程港時之備援單程航時上限分母
LINER_MAX_MULTI_STOP_DELIVERY_NUM: int = 2  # Template A 多站運料總航時上限分子（2/3 = 224 ticks）
LINER_MAX_MULTI_STOP_DELIVERY_DEN: int = 3  # Template A 多站運料總航時上限分母
LINER_DISTANCE_PENALTY_PER_DAY: int = 6  # Template B 航距每增 1 日之評分扣減（避免跨全圖馬拉松）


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
    "meat",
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
    "industrial_monopolist": frozenset({"meat", "raw_silk", "cloth", "tools", "porcelain", "silk", "lacquerware", "tung_oil"}),
    "ocean_galleon": frozenset({"spices", "meat", "silk", "porcelain", "tea", "sugar", "weapons", "cannons"}),
    "speculative_clipper": frozenset({"spices", "raw_silk", "tea", "silk", "lacquerware", "liquor", "salt"}),
    "bulk_lifeline": frozenset({"meat", "cloth", "salt", "timber", "bricks", "tools", "liquor"}),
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
        self._pending_clear_fleets: dict[str, bool] = {}
        self._port_hop_cache: dict[int, tuple[dict[str, frozenset[str]], dict[str, frozenset[str]]]] = {}

        self._warehouses_established: int = 0
        self._workshops_started: int = 0
        self._workshops_rebuilt: int = 0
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

    def get_max_goods_per_dispatch(self) -> int:
        tf = self._resolved_profile.trade_fleet
        return max(0, int(tf.max_goods_per_dispatch))

    def get_initial_fleet_review_day_range(self) -> tuple[int, int]:
        tf = self._resolved_profile.trade_fleet
        return (
            max(0, int(tf.initial_fleet_review_min_day_min)),
            max(0, int(tf.initial_fleet_review_min_day_max)),
        )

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
            "workshops_rebuilt": self._workshops_rebuilt,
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
            "pending_clear_fleets": dict(self._pending_clear_fleets),
            "warehouses_established": self._warehouses_established,
            "workshops_started": self._workshops_started,
            "workshops_rebuilt": self._workshops_rebuilt,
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
        raw_pending = state.get("pending_clear_fleets")
        self._pending_clear_fleets = (
            {str(k): bool(v) for k, v in raw_pending.items() if bool(v)}
            if isinstance(raw_pending, Mapping)
            else {}
        )
        self._warehouses_established = int(state.get("warehouses_established", 0))
        self._workshops_started = int(state.get("workshops_started", 0))
        self._workshops_rebuilt = int(state.get("workshops_rebuilt", 0))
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

    def _effective_liner_review_interval(self) -> int:
        tf = self._resolved_profile.trade_fleet
        return max(1, int(getattr(tf, "liner_review_interval_days", self._config.liner_review_interval_days)))

    def _effective_max_tramp_fleets(self) -> int:
        tf = self._resolved_profile.trade_fleet
        return max(0, int(getattr(tf, "max_tramp_fleets", self._config.max_tramp_fleets)))

    def _effective_empty_loop_replan_threshold(self) -> int:
        tf = self._resolved_profile.trade_fleet
        return max(
            1,
            int(
                getattr(
                    tf,
                    "liner_empty_loop_replan_threshold",
                    self._config.liner_empty_loop_replan_threshold,
                )
            ),
        )

    @staticmethod
    def _pair_key(port_a: str, port_b: str) -> str:
        return f"{port_a}|{port_b}" if port_a <= port_b else f"{port_b}|{port_a}"

    @classmethod
    def _route_primary_pair_key(cls, route: Any) -> str:
        ports: list[str] = []
        for stop in route.stops:
            pid = str(stop.port_id)
            if pid not in ports:
                ports.append(pid)
        if len(ports) >= 2:
            return cls._pair_key(ports[0], ports[1])
        return ""

    @staticmethod
    def _route_primary_good_id(route: Any) -> str:
        for stop in route.stops:
            for act in stop.actions:
                if act.good_id:
                    return str(act.good_id)
        return ""

    def _known_port_context(
        self, world: MultiCityWorld, trader_id: str
    ) -> tuple[set[str], set[str], dict[str, Any]]:
        """嚴守非全知：回傳 (known_ports, live_ports, snap_by_port)。"""
        valid_ids = set(world.list_city_ids())
        live_ports: set[str] = set()
        hp = self._rival_home_ports.get(trader_id, "")
        if hp and hp in valid_ids:
            live_ports.add(hp)
        acct = AccountId(AccountType.TRADER, trader_id)
        for cid in valid_ids:
            if world.get_trader_warehouse(cid, trader_id) is not None:
                live_ports.add(cid)
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account == acct and fl.status is FleetStatus.DOCKED and fl.current_port_id:
                if fl.current_port_id in valid_ids:
                    live_ports.add(fl.current_port_id)
        known: set[str] = set(live_ports)
        snap_by_port: dict[str, Any] = {}
        intel_hook = getattr(world, "_intel_sync_hook", None)  # noqa: SLF001
        snap_fn = getattr(intel_hook, "owner_ledger_snapshot", None) if intel_hook is not None else None
        if callable(snap_fn):
            ledger_map = snap_fn(acct)
            for cid, snap in ledger_map.items():
                if (
                    cid in valid_ids
                    and getattr(snap, "observed_tick", 0) > 0
                    and not getattr(snap, "is_unknown_fallback", False)
                ):
                    known.add(cid)
                    snap_by_port[cid] = snap
        return known, live_ports, snap_by_port

    def _known_ports_for(self, world: MultiCityWorld, trader_id: str) -> set[str]:
        """嚴守非全知：僅含母港、自家已設商棧港、當前有駐船港、以及 BrokerIntel 已探明港。"""
        known, _live, _snaps = self._known_port_context(world, trader_id)
        return known

    def _known_port_price(
        self,
        world: MultiCityWorld,
        live_ports: set[str],
        snap_by_port: Mapping[str, Any],
        pid: str,
        gid: str,
    ) -> Fraction | None:
        if pid in live_ports:
            sim = world.get_city(pid)
            if sim is None or gid not in sim.tracked_goods:
                return None
            px = sim.market.current_price(gid)
            return px if px > 0 else None
        snap = snap_by_port.get(pid)
        if snap is None:
            return None
        try:
            px_s = snap.current_price(gid)
            return px_s if px_s > 0 else None
        except Exception:
            return None

    def _known_port_is_specialty(
        self,
        world: MultiCityWorld,
        live_ports: set[str],
        snap_by_port: Mapping[str, Any],
        pid: str,
        gid: str,
    ) -> bool:
        if pid in live_ports:
            sim = world.get_city(pid)
            return bool(sim is not None and gid in sim.market.specialty_goods)
        snap = snap_by_port.get(pid)
        if snap is None:
            return False
        return bool(snap.is_specialty(gid))

    def _known_port_stock_raw(
        self,
        world: MultiCityWorld,
        live_ports: set[str],
        snap_by_port: Mapping[str, Any],
        pid: str,
        gid: str,
    ) -> int:
        if pid in live_ports:
            sim = world.get_city(pid)
            if sim is None:
                return 0
            return int(sim.market.max_buyable_quantity(gid).raw)
        snap = snap_by_port.get(pid)
        if snap is None:
            return 0
        q = snap.stock_of(gid)
        return int(q.raw if hasattr(q, "raw") else q)

    def _known_port_tradable_goods(
        self,
        world: MultiCityWorld,
        live_ports: set[str],
        snap_by_port: Mapping[str, Any],
        pid: str,
    ) -> list[str]:
        if pid in live_ports:
            sim = world.get_city(pid)
            return sorted(sim.tracked_goods) if sim is not None else []
        snap = snap_by_port.get(pid)
        if snap is None:
            return []
        return sorted(snap.list_tradable_goods())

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
        self, world: MultiCityWorld, fl: Any, trader_id: str, day_index: int, tick_idx: int = 0
    ) -> None:
        cur_port = fl.current_port_id or ""
        if world.get_player_auto_route(fl.fleet_id) is not None:
            world.clear_merchant_auto_route(fl.fleet_id)
            self._liner_assigned_day.pop(fl.fleet_id, None)
            self._liners_detached += 1
        world.set_fleet_dwell_until_tick(fl.fleet_id, 0)
        if cur_port:
            clear_fleet_hold_safely(world, fl, cur_port, tick_idx=tick_idx, is_liner=False)
            self._pending_clear_fleets.pop(fl.fleet_id, None)

    def _choose_zombie_relocation_port(
        self,
        world: MultiCityWorld,
        trader_id: str,
        cur_port: str,
        has_cargo: bool,
        day_index: int,
        threshold: int,
    ) -> str:
        # 嚴守非全知：僅限合法已知港口（母港 ∪ 自家商棧 ∪ 駐船港 ∪ BrokerIntel 已探明港）
        known_ports = self._known_ports_for(world, trader_id)
        cands_all: list[tuple[Fraction, str]] = []
        cands_wh: list[tuple[Fraction, str]] = []
        for cid in sorted(known_ports):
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
            hp = self._rival_home_ports.get(trader_id, "")
            if hp and hp != cur_port and hp in world.list_city_ids():
                try:
                    world.sea_chart.shortest_route(cur_port, hp)
                    return hp
                except Exception:
                    return ""
            return ""
        pool.sort(key=lambda item: (item[0], item[1]))
        span = min(ZOMBIE_RELOC_POOL_SPAN, len(pool))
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
                self._pending_clear_fleets.pop(fid, None)
        for fid in list(self._pending_clear_fleets.keys()):
            if fid not in live_fids:
                self._pending_clear_fleets.pop(fid, None)

        min_stay_ticks = int(world.config.port_min_stay_ticks)
        tavern_mgr = getattr(world, "tavern_manager", None)

        for tid in self.active_rival_ids:
            if tid not in by_trader:
                continue
            fls = sorted(by_trader[tid], key=lambda f: f.fleet_id)
            _, _, avail = compute_rival_capital_guard(world, tid, self._config)
            has_long_idle = any(self._fleet_idle_days.get(fl.fleet_id, 0) >= threshold for fl in fls)
            self._investment_paused[tid] = (avail <= 0) or has_long_idle

            # 階段 0：若先前在海拆線之船隊已靠港，安全卸貨／變現並解除待清旗標
            for fl in fls:
                if (
                    fl.fleet_id in self._pending_clear_fleets
                    and fl.status is FleetStatus.DOCKED
                    and fl.current_port_id
                    and not fl.in_combat
                ):
                    clear_fleet_hold_safely(
                        world, fl, fl.current_port_id, tick_idx=tick_idx, is_liner=False
                    )
                    self._pending_clear_fleets.pop(fl.fleet_id, None)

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
                    self._heal_stuck_fleet_route_and_cargo(world, fl, tid, day_index, tick_idx)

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

    def _get_port_hop_graph(
        self, world: MultiCityWorld
    ) -> tuple[dict[str, frozenset[str]], dict[str, frozenset[str]]]:
        from collections import deque

        wid = id(world.sea_chart)
        cached = self._port_hop_cache.get(wid)
        if cached is not None:
            return cached

        port_ids = set(world.list_city_ids())
        sc = world.sea_chart
        adj: dict[str, set[str]] = {}
        visited_nodes: set[str] = set()
        q: deque[str] = deque(sorted(port_ids))
        while q:
            u = q.popleft()
            if u in visited_nodes:
                continue
            visited_nodes.add(u)
            for lane in sc.neighbors(u):
                v = lane.to_node_id if lane.from_node_id == u else lane.from_node_id
                adj.setdefault(u, set()).add(v)
                adj.setdefault(v, set()).add(u)
                if v not in visited_nodes:
                    q.append(v)

        hop1: dict[str, frozenset[str]] = {}
        for p in port_ids:
            nbrs: set[str] = {n for n in adj.get(p, ()) if n in port_ids and n != p}
            for mid in adj.get(p, ()):
                if mid not in port_ids:
                    for n2 in adj.get(mid, ()):
                        if n2 in port_ids and n2 != p:
                            nbrs.add(n2)
            hop1[p] = frozenset(nbrs)

        hop2: dict[str, frozenset[str]] = {}
        for p in port_ids:
            n2_set: set[str] = set()
            for mid in hop1[p]:
                n2_set.update(hop1[mid])
            n2_set.discard(p)
            n2_set -= hop1[p]
            hop2[p] = frozenset(n2_set)

        res = (hop1, hop2)
        self._port_hop_cache[wid] = res
        return res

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
        hop1, hop2 = self._get_port_hop_graph(world)

        covered_specs: set[str] = set()
        for p in owned_wh_ports:
            covered_specs.update(world.get_city(p).market.specialty_goods)

        other_ai_ids = [tid for tid in self.active_rival_ids if tid != trader_id]

        # 去中心化分棧評分：母港 +1500、1-hop +220、2-hop +110、未覆蓋特產 * 55、他家 AI 商棧 * -150
        candidates: list[tuple[int, str]] = []
        for cid in sorted(known_ports):
            if cid in owned_wh_ports:
                continue
            if not self._can_branch_to_port(world, trader_id, cash, cid, cat):
                continue
            sim = world.get_city(cid)
            score = 0
            if cid == home:
                score += self._config.branch_wh_score_home
            elif home:
                if cid in hop1.get(home, frozenset()):
                    score += self._config.branch_wh_score_hop1
                elif cid in hop2.get(home, frozenset()):
                    score += self._config.branch_wh_score_hop2
            uncovered = sum(
                1 for g in sim.market.specialty_goods if g not in covered_specs
            )
            score += uncovered * self._config.branch_wh_score_uncovered_specialty
            other_cnt = sum(
                1 for oid in other_ai_ids if world.get_trader_warehouse(cid, oid) is not None
            )
            score -= other_cnt * self._config.branch_wh_penalty_other_ai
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
        ar_rules = getattr(world, "auto_route_rules", None)
        unload_target_days = (
            int(ar_rules.get("workshop_unload_target_days", 0))
            if isinstance(ar_rules, Mapping)
            else 0
        )
        effective_reserve_days = max(input_buffer_days, unload_target_days)
        for cid in self._trader_warehouse_ports(world, trader_id):
            wh = world.get_trader_warehouse(cid, trader_id)
            if wh is None:
                continue
            sim = world.get_city(cid)
            reserve_raw: dict[str, int] = {}
            for ws in sim.workshops:
                if ws.owner_account == acct and not ws.is_mothballed:
                    for ig, iq in ws.full_input_demands:
                        reserve_raw[ig] = reserve_raw.get(ig, 0) + iq.raw * effective_reserve_days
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
        """AI 綠地建坊勞力檢查：對齊統一市民勞動力池（貧民+中產+精英）。"""
        active_ws = [ws for ws in sim.workshops if not ws.is_mothballed]
        ce = getattr(world, "_city_expansion_handler", None)
        ce_cfg = getattr(ce, "config", None) if ce is not None else None
        if active_ws and ce_cfg is not None:
            sum_active = sum(ws.active_workers for ws in active_ws)
            sum_cap = sum(ws.effective_max_workers for ws in active_ws)
            min_occ = ce_cfg.existing_workshop_min_occupancy_ratio
            if sum_cap <= 0 or Fraction(sum_active, sum_cap) < min_occ:
                return False

        employable = (
            sim.populations.get(ResidentClass.POOR, 0)
            + sim.populations.get(ResidentClass.MIDDLE, 0)
            + sim.populations.get(ResidentClass.ELITE, 0)
        )
        use_active = bool(self._config.use_active_workers_for_greenfield_check)
        used = sum(
            (ws.active_workers if use_active else ws.max_workers)
            for ws in active_ws
        )
        free_w = max(0, employable - used)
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
                if gid not in mkt.specialty_goods:
                    continue
                rec = cat.recipes_by_output[gid]
                is_t2_t3 = rec.tier >= 2 or gid in PRIORITY_T2_T3_GOODS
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

    def _read_ce_rebuild_cfg(self, world: MultiCityWorld) -> dict[str, Any]:
        ce = getattr(world, "_city_expansion_handler", None)
        ce_cfg = getattr(ce, "config", None) if ce is not None else None
        if ce_cfg is None:
            return {
                "enabled": True,
                "cash_cost_mult": DEFAULT_REBUILD_CASH_COST_MULT,
                "cooldown_days": DEFAULT_REBUILD_COOLDOWN_DAYS,
                "loss_window_days": DEFAULT_REBUILD_LOSS_WINDOW_DAYS,
                "ai_mat_buf_mult": DEFAULT_REBUILD_MAT_BUF_MULT,
            }
        return {
            "enabled": bool(getattr(ce_cfg, "workshop_rebuild_enabled", True)),
            "cash_cost_mult": getattr(
                ce_cfg, "workshop_rebuild_cash_cost_multiplier", DEFAULT_REBUILD_CASH_COST_MULT
            ),
            "cooldown_days": max(
                0, int(getattr(ce_cfg, "workshop_rebuild_cooldown_days", DEFAULT_REBUILD_COOLDOWN_DAYS))
            ),
            "loss_window_days": max(
                1,
                int(
                    getattr(
                        ce_cfg, "workshop_rebuild_loss_window_days", DEFAULT_REBUILD_LOSS_WINDOW_DAYS
                    )
                ),
            ),
            "ai_mat_buf_mult": getattr(
                ce_cfg, "workshop_rebuild_ai_material_buffer_multiplier", DEFAULT_REBUILD_MAT_BUF_MULT
            ),
        }

    def _try_rebuild_workshop(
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
        rb_cfg = self._read_ce_rebuild_cfg(world)
        if not rb_cfg["enabled"]:
            return False
        rebuild_fn = getattr(world, "rebuild_workshop", None)
        if not callable(rebuild_fn):
            return False
        acct = AccountId(AccountType.TRADER, trader_id)
        doc = self._rival_doctrines.get(trader_id, "bulk_lifeline")
        aff_goods = DOCTRINE_GOOD_AFFINITY.get(doc, frozenset())
        qty_scale = world.config.qty_scale
        max_gf_ws = max(1, int(ind.greenfield_max_workshops_per_city))
        cooldown_days = int(rb_cfg["cooldown_days"])
        loss_window_days = int(rb_cfg["loss_window_days"])
        cash_mult: Fraction = rb_cfg["cash_cost_mult"]
        mat_buf_mult: Fraction = rb_cfg["ai_mat_buf_mult"]

        best_key: tuple[Fraction, str, str, str] | None = None
        best_pick: tuple[str, str, str] | None = None

        for cid in sorted(wh_ports):
            sim = world.get_city(cid)
            if sim is None:
                continue
            owned_ws_list = [ws for ws in sim.workshops if ws.owner_account == acct]
            if not owned_ws_list:
                continue
            has_ws_plot = self._city_grid_has_buildable_plot(world, cid, "workshop")
            if len(owned_ws_list) < max_gf_ws and has_ws_plot:
                continue
            mkt = sim.market
            for ws in owned_ws_list:
                last_acq = ws.last_acquired_day if ws.last_acquired_day is not None else 0
                base_day = max(int(getattr(ws, "completed_day", 0)), int(last_acq))
                if day_index - base_day < cooldown_days:
                    continue
                is_idle = bool(ws.is_mothballed) or int(ws.active_workers) == 0
                is_losing = False
                ebitda_fn = getattr(sim, "get_workshop_rolling_ebitda", None)
                if not is_idle and callable(ebitda_fn):
                    rec_days, sum_profit_raw = ebitda_fn(ws.workshop_id)
                    if int(rec_days) >= loss_window_days and int(sum_profit_raw) <= 0:
                        is_losing = True
                if not (is_idle or is_losing):
                    continue
                for gid in sorted(cat.recipes_by_output.keys()):
                    if gid == ws.output_good_id:
                        continue
                    if gid not in mkt.specialty_goods:
                        continue
                    rec = cat.recipes_by_output[gid]
                    is_t2_t3 = rec.tier >= 2 or gid in PRIORITY_T2_T3_GOODS
                    if not self._can_build_greenfield_for_class(
                        world, sim, rec.worker_class, rec.max_workers
                    ):
                        continue
                    req_mats = cat.workshop_required_materials_by_tier.get(rec.tier)
                    cash_cost = cat.workshop_cash_cost_by_tier.get(rec.tier)
                    if req_mats is None or cash_cost is None:
                        continue
                    est_mat = _estimate_materials_cost(req_mats, cat.base_prices, qty_scale)
                    need_cash = (cash_cost.to_fraction() * cash_mult) + (est_mat * mat_buf_mult)
                    if avail < need_cash:
                        continue
                    net_margin = self._estimate_workshop_daily_net_margin(
                        sim=sim,
                        acct=acct,
                        output_good_id=gid,
                        full_output_qty_raw=rec.full_output_qty.raw,
                        full_input_demands=rec.full_input_demands,
                        worker_class=rec.worker_class,
                        max_workers=rec.max_workers,
                        tier=rec.tier,
                        qty_scale=qty_scale,
                    )
                    if net_margin <= 0:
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
                    score = net_margin
                    if is_t2_t3:
                        score += self._config.greenfield_t2_t3_score_bonus
                    if gid in aff_goods:
                        score += self._config.greenfield_doctrine_affinity_bonus
                    if int(mkt.current_band(gid)) <= self._config.greenfield_shortage_band_threshold:
                        score += self._config.greenfield_shortage_score_bonus
                    cand_key = (-score, cid, ws.workshop_id, gid)
                    if best_key is None or cand_key < best_key:
                        best_key = cand_key
                        best_pick = (cid, ws.workshop_id, gid)

        if best_pick is None:
            return False
        cid_p, ws_id_p, target_gid = best_pick
        try:
            res = rebuild_fn(acct, cid_p, ws_id_p, target_gid)
            ok = False
            if isinstance(res, dict):
                ok = bool(res.get("ok", False))
            elif hasattr(res, "ok"):
                ok = bool(res.ok)
            else:
                ok = bool(res)
            if ok:
                self._workshops_rebuilt += 1
                return True
        except Exception:
            return False
        return False

    def _start_stop_index_for_fleet(self, fl: Any, stops: tuple[AutoRouteStop, ...]) -> int:
        cur_p = fl.current_port_id or ""
        for idx, st in enumerate(stops):
            if st.port_id == cur_p:
                return idx
        return 0

    @staticmethod
    def _max_cargo_hold_ticks(world: Any) -> int:
        tai = getattr(world, "trader_ai_handler", None)
        tai_cfg = getattr(tai, "config", None) if tai is not None else None
        val = getattr(tai_cfg, "max_cargo_hold_ticks", None) if tai_cfg is not None else None
        if val is not None and int(val) > 0:
            return int(val)
        wcfg = getattr(world, "config", None)
        val2 = getattr(wcfg, "trader_max_cargo_hold_ticks", None) if wcfg is not None else None
        if val2 is not None and int(val2) > 0:
            return int(val2)
        return DEFAULT_TRADER_MAX_CARGO_HOLD_TICKS

    @staticmethod
    def _est_fleet_leg_ticks(world: Any, fl: Any, port_a: str, port_b: str) -> int:
        sc = getattr(world, "sea_chart", None)
        if sc is None or fl is None or not port_a or not port_b or port_a == port_b:
            return -1
        try:
            rt = sc.shortest_route(port_a, port_b)
        except Exception:
            return -1
        spd = getattr(fl, "speed_cells_per_tick", None)
        if spd is None or spd <= 0:
            return -1
        wcfg = getattr(world, "config", None)
        min_vt = int(getattr(wcfg, "min_voyage_ticks", 1)) if wcfg is not None else 1
        return int(compute_voyage_ticks(rt.total_distance_cells, spd, min_voyage_ticks=min_vt))

    def _build_template_a_route(
        self,
        world: MultiCityWorld,
        trader_id: str,
        ws_port: str,
        ws: Any,
        other_ports: list[str],
        live_ports: set[str],
        snap_by_port: Mapping[str, Any],
        avoid_pairs: set[str],
        empty_thresh: int,
        fl: Any,
    ) -> PlayerAutoRoute | None:
        out_gid = str(ws.output_good_id)
        if not other_ports or world.get_trader_warehouse(ws_port, trader_id) is None:
            return None

        hold_ticks = self._max_cargo_hold_ticks(world)
        max_leg_ticks = (hold_ticks * LINER_MAX_ONE_WAY_HOLD_NUM) // LINER_MAX_ONE_WAY_HOLD_DEN
        fallback_leg_ticks = (
            hold_ticks * LINER_FALLBACK_ONE_WAY_HOLD_NUM
        ) // LINER_FALLBACK_ONE_WAY_HOLD_DEN
        max_delivery_ticks = (
            hold_ticks * LINER_MAX_MULTI_STOP_DELIVERY_NUM
        ) // LINER_MAX_MULTI_STOP_DELIVERY_DEN

        pref_ports: list[str] = []
        fb_ports: list[str] = []
        for cp in other_ports:
            leg_t = self._est_fleet_leg_ticks(world, fl, cp, ws_port)
            if leg_t <= 0 or leg_t > fallback_leg_ticks:
                continue
            fb_ports.append(cp)
            if leg_t <= max_leg_ticks:
                pref_ports.append(cp)
        cand_ports = pref_ports if pref_ports else fb_ports
        if not cand_ports:
            return None

        distinct_inputs: list[str] = []
        for ig, _iq in ws.full_input_demands:
            ig_s = str(ig)
            if ig_s not in distinct_inputs:
                distinct_inputs.append(ig_s)
            if len(distinct_inputs) >= MAX_TEMPLATE_A_INPUTS:
                break

        stops_list: list[AutoRouteStop] = []
        if distinct_inputs:
            by_supplier: dict[str, list[str]] = {}
            for in_gid in distinct_inputs:
                best_sup_key: tuple[int, Fraction, str] | None = None
                best_sup = ""
                for cp in cand_ports:
                    if cp not in by_supplier and len(by_supplier) >= MAX_TEMPLATE_A_SUPPLIER_STOPS:
                        continue
                    is_spec = self._known_port_is_specialty(world, live_ports, snap_by_port, cp, in_gid)
                    stk_raw = self._known_port_stock_raw(world, live_ports, snap_by_port, cp, in_gid)
                    px = self._known_port_price(world, live_ports, snap_by_port, cp, in_gid)
                    score = 0
                    if is_spec:
                        score += SPECIALTY_SUPPLIER_BONUS
                    if stk_raw > 0:
                        score += IN_STOCK_SUPPLIER_BONUS
                    if self._pair_key(ws_port, cp) in avoid_pairs:
                        score -= AVOID_PAIR_PENALTY
                    eff_px = px if px is not None else Fraction(10**9, 1)
                    ck = (-score, eff_px, cp)
                    if best_sup_key is None or ck < best_sup_key:
                        best_sup_key = ck
                        best_sup = cp
                if not best_sup:
                    continue
                by_supplier.setdefault(best_sup, []).append(in_gid)

            if not by_supplier:
                return None
            sup_ports = sorted(by_supplier.keys())
            if len(sup_ports) >= 2:
                chain_ticks = 0
                chain_ok = True
                for s_i in range(len(sup_ports) - 1):
                    seg_t = self._est_fleet_leg_ticks(world, fl, sup_ports[s_i], sup_ports[s_i + 1])
                    if seg_t <= 0:
                        chain_ok = False
                        break
                    chain_ticks += seg_t
                last_t = self._est_fleet_leg_ticks(world, fl, sup_ports[-1], ws_port)
                if last_t <= 0:
                    chain_ok = False
                else:
                    chain_ticks += last_t
                if not chain_ok or chain_ticks > max_delivery_ticks:
                    keep_port = min(
                        sup_ports,
                        key=lambda p: (self._est_fleet_leg_ticks(world, fl, p, ws_port), p),
                    )
                    sup_ports = [keep_port]
            all_chosen_inputs: list[str] = []
            for sp in sup_ports:
                acts: list[AutoRouteAction] = []
                out_is_spec_sp = self._known_port_is_specialty(
                    world, live_ports, snap_by_port, sp, out_gid
                )
                if len(sup_ports) == 1 or not out_is_spec_sp:
                    acts.append(
                        AutoRouteAction(
                            action_type=AutoRouteActionType.SELL_TO_MARKET,
                            good_id=out_gid,
                            mode=ACTION_MODE_AUTO,
                            protect_cost_basis=True,
                        )
                    )
                for in_gid in by_supplier[sp]:
                    acts.append(
                        AutoRouteAction(
                            action_type=AutoRouteActionType.BUY_FROM_MARKET,
                            good_id=in_gid,
                            mode=ACTION_MODE_AUTO,
                        )
                    )
                    if in_gid not in all_chosen_inputs:
                        all_chosen_inputs.append(in_gid)
                stops_list.append(AutoRouteStop(port_id=sp, actions=tuple(acts)))

            ws_acts: list[AutoRouteAction] = [
                AutoRouteAction(
                    action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                    good_id=in_gid,
                    mode=ACTION_MODE_AUTO,
                )
                for in_gid in all_chosen_inputs
            ]
            ws_acts.append(
                AutoRouteAction(
                    action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                    good_id=out_gid,
                    mode=ACTION_MODE_AUTO,
                )
            )
            stops_list.append(AutoRouteStop(port_id=ws_port, actions=tuple(ws_acts)))
        else:
            best_dest_key: tuple[int, Fraction, str] | None = None
            dest_port = ""
            for cp in cand_ports:
                is_spec_out = self._known_port_is_specialty(
                    world, live_ports, snap_by_port, cp, out_gid
                )
                px_out = self._known_port_price(world, live_ports, snap_by_port, cp, out_gid)
                score_d = 0 if is_spec_out else SPECIALTY_SUPPLIER_BONUS
                if self._pair_key(ws_port, cp) in avoid_pairs:
                    score_d -= AVOID_PAIR_PENALTY
                eff_out = px_out if px_out is not None else Fraction(0, 1)
                ck_d = (-score_d, -eff_out, cp)
                if best_dest_key is None or ck_d < best_dest_key:
                    best_dest_key = ck_d
                    dest_port = cp
            if not dest_port:
                return None
            stops_list = [
                AutoRouteStop(
                    port_id=ws_port,
                    actions=(
                        AutoRouteAction(
                            action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                            good_id=out_gid,
                            mode=ACTION_MODE_AUTO,
                        ),
                    ),
                ),
                AutoRouteStop(
                    port_id=dest_port,
                    actions=(
                        AutoRouteAction(
                            action_type=AutoRouteActionType.SELL_TO_MARKET,
                            good_id=out_gid,
                            mode=ACTION_MODE_AUTO,
                            protect_cost_basis=True,
                        ),
                    ),
                ),
            ]

        stops = tuple(stops_list)
        if len(stops) < 2:
            return None
        rname = f"{LINER_PREFIX_IND}{ws_port}_{out_gid}"
        return PlayerAutoRoute(
            stops=stops,
            sea_chart=world.sea_chart,
            start_stop_index=self._start_stop_index_for_fleet(fl, stops),
            enabled=True,
            crew_refill_mode=CREW_REFILL_MIN,
            auto_pause_on_empty_loops=True,
            empty_loop_pause_threshold=empty_thresh,
            route_name=rname,
        )

    def _build_template_b_route(
        self,
        world: MultiCityWorld,
        trader_id: str,
        cat: RivalBuildCatalog | None,
        known_ports: set[str],
        live_ports: set[str],
        snap_by_port: Mapping[str, Any],
        pair_counts: Mapping[str, int],
        avoid_pairs: set[str],
        empty_thresh: int,
        fl: Any,
    ) -> PlayerAutoRoute | None:
        sorted_known = sorted(p for p in known_ports if p in world.list_city_ids())
        if len(sorted_known) < 2:
            return None
        owned_wh = set(self._trader_warehouse_ports(world, trader_id))
        doc = self._rival_doctrines.get(trader_id, "bulk_lifeline")
        aff_goods = DOCTRINE_GOOD_AFFINITY.get(doc, frozenset())
        circles: Mapping[str, str] = (
            cat.city_circles
            if cat is not None and cat.city_circles
            else getattr(world, "city_circles", {})
        )

        hold_ticks = self._max_cargo_hold_ticks(world)
        max_leg_ticks = (hold_ticks * LINER_MAX_ONE_WAY_HOLD_NUM) // LINER_MAX_ONE_WAY_HOLD_DEN
        fallback_leg_ticks = (
            hold_ticks * LINER_FALLBACK_ONE_WAY_HOLD_NUM
        ) // LINER_FALLBACK_ONE_WAY_HOLD_DEN
        tpd = max(1, int(getattr(world.config, "ticks_per_day", 24)))

        goods_by_port: dict[str, list[str]] = {
            pid: self._known_port_tradable_goods(world, live_ports, snap_by_port, pid)
            for pid in sorted_known
        }

        best_pref_key: tuple[int, int, str, str] | None = None
        best_pref_pick: tuple[str, str, str, str] | None = None
        best_fb_key: tuple[int, int, str, str] | None = None
        best_fb_pick: tuple[str, str, str, str] | None = None

        for i in range(len(sorted_known)):
            pa = sorted_known[i]
            goods_a = set(goods_by_port.get(pa, ()))
            for j in range(i + 1, len(sorted_known)):
                pb = sorted_known[j]
                pk = self._pair_key(pa, pb)
                if pk in avoid_pairs and len(sorted_known) > 2:
                    continue
                common_goods = sorted(goods_a & set(goods_by_port.get(pb, ())))
                if not common_goods:
                    continue
                leg_ticks = self._est_fleet_leg_ticks(world, fl, pa, pb)
                if leg_ticks <= 0 or leg_ticks > fallback_leg_ticks:
                    continue

                best_ab_gid = ""
                best_ab_spread = 0
                best_ba_gid = ""
                best_ba_spread = 0
                cargo_spaces = getattr(world.config, "per_good_cargo_spaces", {})
                def_space = getattr(world.config, "default_good_cargo_space", Fraction(1, 1))
                sim_a_pm = world.get_city(pa).market.price_model
                sim_b_pm = world.get_city(pb).market.price_model
                for gid in common_goods:
                    px_a = self._known_port_price(world, live_ports, snap_by_port, pa, gid)
                    px_b = self._known_port_price(world, live_ports, snap_by_port, pb, gid)
                    if px_a is None or px_b is None or px_a <= 0 or px_b <= 0:
                        continue
                    unit_space = cargo_spaces.get(gid, def_space)
                    if unit_space is None or unit_space <= 0:
                        unit_space = Fraction(1, 1)
                    base_px: Fraction | None = None
                    if cat is not None and gid in cat.base_prices:
                        base_px = cat.base_prices[gid]
                    elif hasattr(sim_b_pm, "profile_of"):
                        base_px = sim_b_pm.profile_of(gid).base_price
                    elif hasattr(sim_a_pm, "profile_of"):
                        base_px = sim_a_pm.profile_of(gid).base_price
                    min_dest_ok_b = (
                        True
                        if base_px is None or base_px <= 0
                        else (px_b * TEMPLATE_B_DEST_MIN_BASE_PRICE_DEN > base_px * TEMPLATE_B_DEST_MIN_BASE_PRICE_NUM)
                    )
                    min_dest_ok_a = (
                        True
                        if base_px is None or base_px <= 0
                        else (px_a * TEMPLATE_B_DEST_MIN_BASE_PRICE_DEN > base_px * TEMPLATE_B_DEST_MIN_BASE_PRICE_NUM)
                    )
                    if px_b > px_a:
                        stk_a_raw = self._known_port_stock_raw(world, live_ports, snap_by_port, pa, gid)
                        if stk_a_raw <= 0 or not min_dest_ok_b:
                            continue
                        prof_per_space = (px_b - px_a) / unit_space
                        sp_ab = prof_per_space.numerator // prof_per_space.denominator
                        bonus_ab = DOCTRINE_GOOD_MATCH_BONUS if gid in aff_goods else 0
                        tot_ab = sp_ab + bonus_ab
                        if (not best_ab_gid) or (tot_ab > best_ab_spread) or (
                            tot_ab == best_ab_spread and gid < best_ab_gid
                        ):
                            best_ab_spread = tot_ab
                            best_ab_gid = gid
                    elif px_a > px_b:
                        stk_b_raw = self._known_port_stock_raw(world, live_ports, snap_by_port, pb, gid)
                        if stk_b_raw <= 0 or not min_dest_ok_a:
                            continue
                        prof_per_space_ba = (px_a - px_b) / unit_space
                        sp_ba = prof_per_space_ba.numerator // prof_per_space_ba.denominator
                        bonus_ba = DOCTRINE_GOOD_MATCH_BONUS if gid in aff_goods else 0
                        tot_ba = sp_ba + bonus_ba
                        if (not best_ba_gid) or (tot_ba > best_ba_spread) or (
                            tot_ba == best_ba_spread and gid < best_ba_gid
                        ):
                            best_ba_spread = tot_ba
                            best_ba_gid = gid

                if not best_ab_gid and not best_ba_gid:
                    continue

                score = best_ab_spread + best_ba_spread
                wh_cnt = (1 if pa in owned_wh else 0) + (1 if pb in owned_wh else 0)
                if wh_cnt == 2:
                    score += OWN_WAREHOUSE_PAIR_BONUS
                elif wh_cnt == 1:
                    score += ONE_WAREHOUSE_PAIR_BONUS
                ca = str(circles.get(pa, ""))
                cb = str(circles.get(pb, ""))
                if ca and cb and ca != cb:
                    score += CROSS_CIRCLE_BONUS
                score -= SAME_ROUTE_CROWDING_PENALTY * int(pair_counts.get(pk, 0))
                if pk in avoid_pairs:
                    score -= AVOID_PAIR_PENALTY
                score -= (leg_ticks * LINER_DISTANCE_PENALTY_PER_DAY) // tpd

                tie_h = _deterministic_str_hash(f"{trader_id}|{doc}|{pa}|{pb}") % HASH_TIE_MOD
                ck = (-score, tie_h, pa, pb)
                if leg_ticks <= max_leg_ticks:
                    if best_pref_key is None or ck < best_pref_key:
                        best_pref_key = ck
                        best_pref_pick = (pa, pb, best_ab_gid, best_ba_gid)
                else:
                    if best_fb_key is None or ck < best_fb_key:
                        best_fb_key = ck
                        best_fb_pick = (pa, pb, best_ab_gid, best_ba_gid)

        best_pick = best_pref_pick if best_pref_pick is not None else best_fb_pick
        if best_pick is None:
            return None
        pa, pb, gid_ab, gid_ba = best_pick
        acts_a: list[AutoRouteAction] = []
        acts_b: list[AutoRouteAction] = []
        if gid_ba:
            acts_a.append(
                AutoRouteAction(
                    action_type=AutoRouteActionType.SELL_TO_MARKET,
                    good_id=gid_ba,
                    mode=ACTION_MODE_AUTO,
                    protect_cost_basis=True,
                )
            )
        if gid_ab:
            acts_a.append(
                AutoRouteAction(
                    action_type=AutoRouteActionType.BUY_FROM_MARKET,
                    good_id=gid_ab,
                    mode=ACTION_MODE_AUTO,
                )
            )
            acts_b.append(
                AutoRouteAction(
                    action_type=AutoRouteActionType.SELL_TO_MARKET,
                    good_id=gid_ab,
                    mode=ACTION_MODE_AUTO,
                    protect_cost_basis=True,
                )
            )
        if gid_ba:
            acts_b.append(
                AutoRouteAction(
                    action_type=AutoRouteActionType.BUY_FROM_MARKET,
                    good_id=gid_ba,
                    mode=ACTION_MODE_AUTO,
                )
            )
        if not acts_a and not acts_b:
            return None
        stops = (
            AutoRouteStop(port_id=pa, actions=tuple(acts_a)),
            AutoRouteStop(port_id=pb, actions=tuple(acts_b)),
        )
        rname = f"{LINER_PREFIX_COM}{pa}_{pb}"
        return PlayerAutoRoute(
            stops=stops,
            sea_chart=world.sea_chart,
            start_stop_index=self._start_stop_index_for_fleet(fl, stops),
            enabled=True,
            crew_refill_mode=CREW_REFILL_MIN,
            auto_pause_on_empty_loops=True,
            empty_loop_pause_threshold=empty_thresh,
            route_name=rname,
        )

    def _review_liners(
        self,
        world: MultiCityWorld,
        trader_id: str,
        known_ports: set[str],
        cash: Fraction,
        day_index: int,
        tick_idx: int,
        force_assign: bool = False,
        live_ports: set[str] | None = None,
        snap_by_port: Mapping[str, Any] | None = None,
        cat: RivalBuildCatalog | None = None,
    ) -> None:
        if live_ports is None or snap_by_port is None:
            kp, lp, sp = self._known_port_context(world, trader_id)
            if not known_ports:
                known_ports = kp
            live_ports = lp if live_ports is None else live_ports
            snap_by_port = sp if snap_by_port is None else snap_by_port

        acct = AccountId(AccountType.TRADER, trader_id)
        ind = self._resolved_profile.industry
        ind_on = bool(ind.industrial_expansion_enabled)
        workshops = self._trader_workshops(world, trader_id) if ind_on else []
        empty_thresh = self._effective_empty_loop_replan_threshold()
        max_tramp = self._effective_max_tramp_fleets()
        max_ind_liners = self._max_liners(cash) if ind_on else 0

        trader_fleets = sorted(
            (
                f
                for f in world.fleet_registry.list_fleets()
                if f.owner_account == acct
                and f.ships
                and f.ships[0].ship_type.is_ai_trade_ship
            ),
            key=lambda f: f.fleet_id,
        )
        active_liners = [f for f in trader_fleets if world._has_active_auto_route(f)]  # noqa: SLF001

        # 1) 斷路器：連空、已暫停、持續虧損（completed_loops >= 2 且 operating_net_profit_raw < 0）或僵死
        skip_replan_fids: set[str] = set()
        avoid_pairs_by_fleet: dict[str, set[str]] = {}
        for fl in list(active_liners):
            route = world.get_player_auto_route(fl.fleet_id)
            should_detach = False
            reason = ""
            if route is None:
                should_detach = True
                reason = "missing_route"
            else:
                b = route.route_pnl_bucket
                net_raw = int(b.get("operating_net_profit_raw", 0))
                loops = int(b.get("completed_loops", 0))
                empty_loops = int(getattr(route, "consecutive_empty_loops", 0))
                paused = bool(getattr(route, "is_paused", False))
                idle_d = int(self._fleet_idle_days.get(fl.fleet_id, 0))
                if paused:
                    should_detach = True
                    reason = "paused"
                elif empty_loops >= empty_thresh:
                    should_detach = True
                    reason = "empty_loops"
                elif idle_d >= self._config.zombie_idle_days_threshold:
                    should_detach = True
                    reason = "zombie_idle"
                elif loops >= SUSTAINED_LOSS_MIN_LOOPS and net_raw < 0:
                    should_detach = True
                    reason = "sustained_loss"
            if should_detach:
                if route is not None:
                    pk = self._route_primary_pair_key(route)
                    if pk:
                        avoid_pairs_by_fleet.setdefault(fl.fleet_id, set()).add(pk)
                world.clear_merchant_auto_route(fl.fleet_id)
                self._liner_assigned_day.pop(fl.fleet_id, None)
                self._liners_detached += 1
                active_liners.remove(fl)
                if (
                    fl.status is FleetStatus.DOCKED
                    and fl.current_port_id
                    and not fl.in_combat
                ):
                    clear_fleet_hold_safely(
                        world, fl, fl.current_port_id, tick_idx=tick_idx, is_liner=False
                    )
                    self._pending_clear_fleets.pop(fl.fleet_id, None)
                else:
                    self._pending_clear_fleets[fl.fleet_id] = True
                if reason == "zombie_idle":
                    skip_replan_fids.add(fl.fleet_id)

        # 2) 硬性 2 支自由散商底線：第 3 支起自由船隊一律優先指派 Template A（工坊鏈）或 Template B（商業對流）
        non_liner_count = len(trader_fleets) - len(active_liners)
        can_convert = non_liner_count - max_tramp
        if can_convert <= 0:
            return

        free_fleets_empty: list[Any] = []
        free_fleets_loaded: list[Any] = []
        for f in trader_fleets:
            if (
                f.status is FleetStatus.DOCKED
                and not f.is_repairing(tick_idx)
                and not f.in_combat
                and f.ships
                and f.fleet_id not in skip_replan_fids
                and f.fleet_id not in self._pending_clear_fleets
                and self._fleet_idle_days.get(f.fleet_id, 0) < self._config.zombie_idle_days_threshold
                and not world._has_active_auto_route(f)  # noqa: SLF001
            ):
                if sum(f.cargo_hold.quantity_of(g).raw for g in f.cargo_hold.list_goods()) == 0:
                    free_fleets_empty.append(f)
                else:
                    free_fleets_loaded.append(f)
        free_fleets = free_fleets_empty + free_fleets_loaded
        if not free_fleets:
            return

        pair_counts: dict[str, int] = {}
        ind_liner_count = 0
        served_ws_keys: set[tuple[str, str]] = set()
        for afl in active_liners:
            ar = world.get_player_auto_route(afl.fleet_id)
            if ar is None:
                continue
            pk_a = self._route_primary_pair_key(ar)
            if pk_a:
                pair_counts[pk_a] = pair_counts.get(pk_a, 0) + 1
            rn_a = str(getattr(ar, "route_name", ""))
            if rn_a.startswith(LINER_PREFIX_IND):
                ind_liner_count += 1
                served_ws_keys.add((rn_a, ""))
            elif rn_a == "":
                ind_liner_count += 1

        eligible_ws = [
            (wp, ws)
            for wp, ws in workshops
            if not ws.is_mothballed and world.get_trader_warehouse(wp, trader_id) is not None
        ]
        eligible_ws.sort(
            key=lambda pair: (
                0 if (pair[1].tier >= 2 or pair[1].output_good_id in PRIORITY_T2_T3_GOODS) else 1,
                -pair[1].tier,
                pair[0],
                pair[1].output_good_id,
            )
        )

        valid_city_ids = set(world.list_city_ids())
        assigned_so_far = 0
        for chosen_fl in free_fleets:
            if assigned_so_far >= can_convert:
                break
            avoid_p = avoid_pairs_by_fleet.get(chosen_fl.fleet_id, set())
            new_route: PlayerAutoRoute | None = None
            is_ind_route = False

            # Template A：尚未配置專線之自家工坊（優先 T2/T3，1~3 種原料多站循環）
            if ind_on and eligible_ws and ind_liner_count < max_ind_liners:
                for ws_port, ws in eligible_ws:
                    r_key = f"{LINER_PREFIX_IND}{ws_port}_{ws.output_good_id}"
                    if (r_key, "") in served_ws_keys:
                        continue
                    other_ports = sorted(
                        p for p in known_ports if p != ws_port and p in valid_city_ids
                    )
                    if not other_ports:
                        continue
                    cand_a = self._build_template_a_route(
                        world=world,
                        trader_id=trader_id,
                        ws_port=ws_port,
                        ws=ws,
                        other_ports=other_ports,
                        live_ports=live_ports,
                        snap_by_port=snap_by_port,
                        avoid_pairs=avoid_p,
                        empty_thresh=empty_thresh,
                        fl=chosen_fl,
                    )
                    if cand_a is not None:
                        new_route = cand_a
                        is_ind_route = True
                        served_ws_keys.add((r_key, ""))
                        break

            # Template B：雙倉／跨圈特產對流專線（永不因無工坊而停擺）
            if new_route is None:
                new_route = self._build_template_b_route(
                    world=world,
                    trader_id=trader_id,
                    cat=cat,
                    known_ports=known_ports,
                    live_ports=live_ports,
                    snap_by_port=snap_by_port,
                    pair_counts=pair_counts,
                    avoid_pairs=avoid_p,
                    empty_thresh=empty_thresh,
                    fl=chosen_fl,
                )

            if new_route is None:
                continue
            if (
                sum(chosen_fl.cargo_hold.quantity_of(g).raw for g in chosen_fl.cargo_hold.list_goods()) > 0
                and chosen_fl.current_port_id is not None
            ):
                clear_fleet_hold_safely(
                    world,
                    chosen_fl,
                    chosen_fl.current_port_id,
                    tick_idx=tick_idx,
                    is_liner=False,
                )
            if chosen_fl.cargo_hold.list_active_goods():
                continue
            world.set_merchant_auto_route(chosen_fl.fleet_id, new_route)
            self._liner_assigned_day[chosen_fl.fleet_id] = day_index
            self._liners_assigned += 1
            assigned_so_far += 1
            if is_ind_route:
                ind_liner_count += 1
            pk_new = self._route_primary_pair_key(new_route)
            if pk_new:
                pair_counts[pk_new] = pair_counts.get(pk_new, 0) + 1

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
            rname = str(getattr(route, "route_name", ""))
            # 僅檢查舊版未命名或 rival_ind_* 工坊專線，絕不誤拆 rival_com_* 商業對流專線
            if rname and not rname.startswith(LINER_PREFIX_IND):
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
                cur_tick_o = int(getattr(world, "current_tick", 0))
                if (
                    fl.status is FleetStatus.DOCKED
                    and fl.current_port_id
                    and not fl.in_combat
                ):
                    clear_fleet_hold_safely(
                        world, fl, fl.current_port_id, tick_idx=cur_tick_o, is_liner=False
                    )
                    self._pending_clear_fleets.pop(fl.fleet_id, None)
                else:
                    self._pending_clear_fleets[fl.fleet_id] = True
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

    def _has_excess_free_fleets(
        self, world: MultiCityWorld, trader_id: str, tick_idx: int
    ) -> bool:
        acct = AccountId(AccountType.TRADER, trader_id)
        max_tramp = self._effective_max_tramp_fleets()
        non_liner = 0
        free_docked = 0
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account != acct:
                continue
            if world._has_active_auto_route(fl):  # noqa: SLF001
                continue
            non_liner += 1
            if (
                fl.status is FleetStatus.DOCKED
                and not fl.is_repairing(tick_idx)
                and not fl.in_combat
                and fl.ships
                and fl.fleet_id not in self._pending_clear_fleets
                and self._fleet_idle_days.get(fl.fleet_id, 0) < self._config.zombie_idle_days_threshold
            ):
                free_docked += 1
        return non_liner > max_tramp and free_docked > 0

    def on_day_end(self, world: MultiCityWorld, day_index: int, tick_idx: int) -> None:
        if not self._config.enabled or not self._config.director_enabled:
            return
        # 關鍵紅線：即使 maritime_only（關閉實業擴張），仍必須每日常駐防僵屍自癒與投資暫停巡檢
        self._update_idle_and_heal_zombies(world, day_index, tick_idx)

        ind = self._resolved_profile.industry
        ind_on = bool(ind.industrial_expansion_enabled)
        cat = self._build_catalog or _default_build_catalog_from_world(world)
        ind_interval = ind.industrial_review_interval_days
        ind_due = (ind_on and ind_interval > 0 and day_index > 0 and day_index % ind_interval == 0)
        liner_interval = self._effective_liner_review_interval()
        prefer_gf = bool(self._config.prefer_greenfield_when_land_available)

        sorted_rivals = self.active_rival_ids
        for slot_idx, tid in enumerate(sorted_rivals):
            slot = slot_idx % liner_interval
            liner_due = (liner_interval > 0 and day_index > 0 and (day_index + slot) % liner_interval == 0)

            # 每日巡檢孤兒工坊專線（絕不誤拆 rival_com_*）；實業開啟時同步執行私倉原料補貨與餘貨變現
            self.detach_orphaned_liners_for_trader(world, tid)
            ws_completed = False
            if ind_on:
                self._procure_private_warehouse_inputs(world, tid, day_index)
                self._clear_private_warehouse_surplus(world, tid, day_index)
                workshops_now = len(self._trader_workshops(world, tid))
                prev_ws = self._last_workshop_count.get(tid, workshops_now)
                ws_completed = workshops_now > prev_ws
                self._last_workshop_count[tid] = workshops_now

            excess_free = self._has_excess_free_fleets(world, tid, tick_idx)
            need_liner_review = liner_due or ws_completed or excess_free
            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
            known_ports: set[str] = set()
            live_ports: set[str] | None = None
            snap_by_port: dict[str, Any] | None = None
            if ind_due or need_liner_review:
                known_ports, live_ports, snap_by_port = self._known_port_context(world, tid)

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
                    # 2b) G38 W1A Module D：滿槽無法新建時克制改建長期閒置或虧損自有工坊（每次審查最多 1 座）
                    if not did_act and wh_ports:
                        did_act = self._try_rebuild_workshop(world, tid, cat, wh_ports, cash, avail, day_index)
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
                    if not did_act and wh_ports:
                        did_act = self._try_rebuild_workshop(world, tid, cat, wh_ports, cash, avail, day_index)
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)

                # 4) G27B 場景 A：滿地塊突圍，改為收購坊廂公產或非商首不良資產
                if not did_act and wh_ports:
                    self._try_acquire_property(
                        world, tid, wh_ports, avail, distressed_only=False, cash=cash
                    )

            if need_liner_review:
                self._review_liners(
                    world,
                    tid,
                    known_ports,
                    cash,
                    day_index,
                    tick_idx,
                    force_assign=(ws_completed or excess_free),
                    live_ports=live_ports,
                    snap_by_port=snap_by_port,
                    cat=cat,
                )
