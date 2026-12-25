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
from silver_sim.fleet import FleetStatus
from silver_sim.ledger import AccountId, AccountType
from silver_sim.rival_fleet_evolver import (
    RivalTycoonConfig,
    compute_rival_capital_guard,
)
from silver_sim.settlement import ResidentClass
from silver_sim.warehouse import WarehouseOwnerType

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld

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
    ) -> None:
        self._config = config
        self._rival_doctrines: dict[str, str] = dict(rival_doctrines)
        self._rival_home_ports: dict[str, str] = dict(rival_home_ports)
        self._starting_preset_id = rival_starting_preset_id
        self._build_catalog = build_catalog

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

    @property
    def config(self) -> RivalTycoonConfig:
        return self._config

    @property
    def active_rival_ids(self) -> tuple[str, ...]:
        return tuple(sorted(self._rival_doctrines.keys()))

    @property
    def telemetry(self) -> dict[str, Any]:
        return {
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
        }

    def restore_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        if "starting_preset_id" in state:
            self._starting_preset_id = str(state["starting_preset_id"])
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

    def _is_wealthy_tier(self, cash: Fraction) -> bool:
        return (
            self._starting_preset_id == "wealthy"
            or cash >= self._config.wealthy_cash_threshold
        )

    def _max_warehouses(self, cash: Fraction) -> int:
        return (
            self._config.max_warehouses_wealthy
            if self._is_wealthy_tier(cash)
            else self._config.max_warehouses_general
        )

    def _max_liners(self, cash: Fraction) -> int:
        return (
            self._config.max_industrial_liner_fleets_wealthy
            if self._is_wealthy_tier(cash)
            else self._config.max_industrial_liner_fleets_general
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

    def _update_idle_and_heal_zombies(
        self, world: MultiCityWorld, day_index: int, tick_idx: int
    ) -> None:
        threshold = max(1, self._config.zombie_idle_days_threshold)
        all_fleets = list(world.fleet_registry.list_fleets())
        by_trader: dict[str, list[Any]] = {tid: [] for tid in self.active_rival_ids}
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

        for tid in self.active_rival_ids:
            fls = sorted(by_trader[tid], key=lambda f: f.fleet_id)
            _, _, avail = compute_rival_capital_guard(world, tid, self._config)
            has_long_idle = any(self._fleet_idle_days.get(fl.fleet_id, 0) >= threshold for fl in fls)
            self._investment_paused[tid] = (avail <= 0) or has_long_idle

            # 防僵屍自癒：同港有 >= 2 支閒置空艙自由船隊，安全併入較大船隊並移除冗餘空殼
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

            max_ships = self._config.max_ships_per_fleet
            acct = AccountId(AccountType.TRADER, tid)
            for pid in sorted(idle_by_port.keys()):
                group = sorted(idle_by_port[pid], key=lambda f: (-len(f.ships), f.fleet_id))
                if len(group) < 2:
                    continue
                target = group[0]
                for donor in group[1:]:
                    if len(target.ships) + len(donor.ships) > max_ships:
                        continue
                    try:
                        donor_ships = list(donor.ships)
                        if world.accounting_engine is not None:
                            world.accounting_engine.retire_fleets_for_reorg(
                                owner_account=acct, fleet_ids=(donor.fleet_id,)
                            )
                        world.fleet_registry.remove_fleet(donor.fleet_id)
                        for sh in donor_ships:
                            world.fleet_registry.add_ship_to_fleet(target.fleet_id, sh)
                        self._fleet_idle_days.pop(donor.fleet_id, None)
                        self._fleet_last_state.pop(donor.fleet_id, None)
                        self._fleet_idle_days[target.fleet_id] = 0
                        self._fleets_consolidated += 1
                        self._last_consolidate_day[tid] = day_index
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

    def _clear_private_warehouse_surplus(
        self,
        world: MultiCityWorld,
        trader_id: str,
        day_index: int,
    ) -> None:
        """100% 玩家對等：將宿敵私家商棧中超出自用工坊備料與在建建材的剩餘成品售入當地港口市集，避免工坊只出不進導致現金流乾涸。"""
        acct = AccountId(AccountType.TRADER, trader_id)
        qty_scale = world.config.qty_scale
        input_buffer_days = 2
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
        if self._count_active_construction_sites(world, trader_id) >= self._max_concurrent_constructions(cash):
            return False
        acct = AccountId(AccountType.TRADER, trader_id)
        doc = self._rival_doctrines.get(trader_id, "bulk_lifeline")
        aff_goods = DOCTRINE_GOOD_AFFINITY.get(doc, frozenset())
        qty_scale = world.config.qty_scale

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
            if sum(1 for ws in sim.workshops if ws.owner_account == acct) >= 3:
                continue
            mkt = sim.market
            for gid in sorted(cat.recipes_by_output.keys()):
                rec = cat.recipes_by_output[gid]
                if gid not in sim.tracked_goods and gid not in mkt.specialty_goods:
                    continue
                is_t2_t3 = rec.tier >= 2 or gid in PRIORITY_T2_T3_GOODS
                if not is_t2_t3 and gid not in mkt.specialty_goods:
                    continue
                # 檢查可用工人餘裕
                free_w = self._free_workers_for_class(sim, rec.worker_class)
                if free_w < max(1, rec.max_workers // 2):
                    continue
                req_mats = cat.workshop_required_materials_by_tier.get(rec.tier)
                cash_cost = cat.workshop_cash_cost_by_tier.get(rec.tier)
                if req_mats is None or cash_cost is None:
                    continue
                est_mat = _estimate_materials_cost(req_mats, cat.base_prices, qty_scale)
                if avail < cash_cost.to_fraction() + (est_mat * Fraction(3, 2)):
                    continue
                # 計算毛利
                out_px = mkt.current_price(gid)
                rev = Fraction(rec.full_output_qty.raw, qty_scale) * out_px
                inp_cost = Fraction(0, 1)
                for ig, iq in rec.full_input_demands:
                    inp_cost += Fraction(iq.raw, qty_scale) * mkt.current_price(ig)
                margin = rev - inp_cost
                if margin <= 0:
                    continue
                score = margin
                if is_t2_t3:
                    score += Fraction(500, 1)
                if gid == "cloth":
                    score += Fraction(400, 1)
                if gid in aff_goods:
                    score += Fraction(250, 1)
                if gid in SCARCE_T1_GOODS:
                    d_cons = mkt.daily_consumption.consumption_of(gid)
                    stk = Fraction(mkt.max_buyable_quantity(gid).raw, qty_scale)
                    if d_cons > 0 and stk < d_cons * Fraction(10, 1):
                        score += Fraction(300, 1)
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
        if not force_assign:
            for fl in list(active_liners):
                assigned_d = self._liner_assigned_day.get(fl.fleet_id, day_index)
                if not workshops:
                    world.clear_merchant_auto_route(fl.fleet_id)
                    self._liner_assigned_day.pop(fl.fleet_id, None)
                    self._liners_detached += 1
                    active_liners.remove(fl)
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

        # 2) 指派空閒船隊掛載 MerchantAutoRoute 服務自家工坊鏈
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
    ) -> bool:
        from silver_sim.property_acquisition import VALUATION_BASIS_NAV_FLOOR

        if not wh_ports or avail <= 0:
            return False
        acct = AccountId(AccountType.TRADER, trader_id)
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
                        if ws.output_good_id not in aff_goods and ws.output_good_id not in PRIORITY_T2_T3_GOODS:
                            continue
                    else:
                        if not (is_public or is_distressed):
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
        self._update_idle_and_heal_zombies(world, day_index, tick_idx)

        cat = self._build_catalog or _default_build_catalog_from_world(world)
        ind_due = (day_index > 0 and day_index % self._config.industrial_review_interval_days == 0)
        liner_due = (day_index > 0 and day_index % self._config.liner_review_interval_days == 0)
        prefer_gf = bool(self._config.prefer_greenfield_when_land_available)

        for tid in self.active_rival_ids:
            # 每日巡檢孤兒專線並將私家商棧中超出工坊備料與在建建材之剩餘產出售入當地市集
            self.detach_orphaned_liners_for_trader(world, tid)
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
                            world, tid, wh_ports, avail, distressed_only=True
                        )
                        if did_act:
                            cash, _, avail = compute_rival_capital_guard(world, tid, self._config)
                else:
                    # 舊順序：先不良抄底再新建
                    if not did_act and wh_ports:
                        did_act = self._try_acquire_property(
                            world, tid, wh_ports, avail, distressed_only=True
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
                        world, tid, wh_ports, avail, distressed_only=False
                    )

            if liner_due or ws_completed:
                self._review_liners(
                    world, tid, known_ports, cash, day_index, tick_idx, force_assign=ws_completed
                )
