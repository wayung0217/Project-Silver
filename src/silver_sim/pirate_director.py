"""海寇生態調度器（Stage 2 / G9B — 掛載於 MaritimeNetwork 空間桶槽之定量海寇）。

設計重點：
- 控制全圖同時活躍海寇股數於 `target_active_bands`（4~6 股），剿滅後依 `respawn_cooldown_ticks` 重生。
- 僅在海上要衝與其相鄰內部針路點（絕不在港口端點）巡邏與攔截。
- 威懾退避：當商船隊總 `deterrence_rating >= pirate_deterrence * deterrence_avoid_multiplier` 時自動放行避戰。
- 所有狀態（含 `"enabled"`、冷卻與確定性索引）完整納入 `export_save_state()` / `restore_save_state()`。
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import Any

from silver_sim.fleet import Fleet, FleetStatus, Ship, ShipTypeSpec
from silver_sim.ledger import AccountType


@dataclass(frozen=True, slots=True)
class PirateBandTemplate:
    band_id: str
    name_zh_tw: str
    circle_gov_id: str
    chokepoint_id: str
    ship_types: tuple[str, ...]
    armory_ratio: Fraction = Fraction(1, 2)


@dataclass(frozen=True, slots=True)
class PirateDirectorConfig:
    enabled: bool = True
    target_active_bands: int = 5
    max_active_bands: int = 6
    respawn_cooldown_ticks: int = 480
    post_engagement_cooldown_ticks: int = 336
    fleet_intercept_cooldown_ticks: int = 48
    deterrence_avoid_multiplier: Fraction = Fraction(27, 20)
    patrol_speed_cells_per_tick: Fraction = Fraction(6, 5)
    ai_merchant_auto_ransom_enabled: bool = True
    band_templates: tuple[PirateBandTemplate, ...] = ()


@dataclass(slots=True)
class PirateBand:
    band_id: str
    name_zh_tw: str
    circle_gov_id: str
    chokepoint_id: str
    ship_type_ids: tuple[str, ...]
    ships: list[Ship]
    armory_pts: int
    active: bool = True
    in_combat: bool = False
    cooldown_until_tick: int = 0
    respawn_at_tick: int = 0
    current_bucket_id: int = 0
    patrol_cursor: int = 0
    patrol_buckets: tuple[int, ...] = field(default_factory=tuple)

    @property
    def total_deterrence_rating(self) -> Fraction:
        return sum((s.ship_type.deterrence_rating for s in self.ships), Fraction(0))


class PirateDirector:
    """管理全圖定量海寇、巡邏桶槽與遭遇攔截。"""

    def __init__(
        self,
        *,
        config: PirateDirectorConfig,
        ship_types: Mapping[str, ShipTypeSpec],
        hull_scale: int = 100,
    ) -> None:
        self._config = config
        self._ship_types = dict(ship_types)
        self._hull_scale = hull_scale
        self._bands: dict[str, PirateBand] = {}
        self._spawn_seq: int = 0
        self._deterred_count: int = 0
        self._encounters_triggered: int = 0
        self._initialized: bool = False

    @property
    def config(self) -> PirateDirectorConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    def _build_ships_for_template(self, tpl: PirateBandTemplate) -> tuple[list[Ship], int]:
        ships: list[Ship] = []
        max_crew_sum = 0
        for idx, tid in enumerate(tpl.ship_types):
            spec = self._ship_types.get(tid)
            if spec is None:
                continue
            self._spawn_seq += 1
            sid = f"{tpl.band_id}_s{idx + 1}_{self._spawn_seq}"
            ships.append(
                Ship(
                    ship_id=sid,
                    ship_type=spec,
                    crew_count=spec.standard_crew,
                    hull_scale=self._hull_scale,
                )
            )
            max_crew_sum += spec.max_crew if spec.max_crew > 0 else spec.standard_crew
        arm_num = max_crew_sum * 100 * tpl.armory_ratio
        arm_pts = arm_num.numerator // arm_num.denominator if arm_num > 0 else 0
        return ships, arm_pts

    def _compute_patrol_buckets(self, world: Any, chokepoint_id: str) -> tuple[int, ...]:
        mn = world.maritime_network
        if mn is None:
            return ()
        buckets: list[int] = []
        cp_b = mn.chokepoint_bucket_id(chokepoint_id)
        if cp_b > 0:
            buckets.append(cp_b)
        for lane in world.sea_chart.neighbors(chokepoint_id):
            pts = lane.track_points
            n_dots = len(pts)
            if n_dots >= 3:
                # 僅巡邏靠近要衝之內部針路點（避開港口端點 dot 0 與 n-1）
                for d_idx in (1, 2):
                    if 0 < d_idx < n_dots - 1:
                        b_id = mn.bucket_id_for_lane_dot(lane, d_idx)
                        if b_id > 0 and b_id not in buckets:
                            buckets.append(b_id)
        return tuple(buckets)

    def ensure_initialized(self, world: Any) -> None:
        if self._initialized or not self._config.enabled:
            return
        self._initialized = True
        for i, tpl in enumerate(self._config.band_templates):
            ships, arm_pts = self._build_ships_for_template(tpl)
            if not ships:
                continue
            pbuckets = self._compute_patrol_buckets(world, tpl.chokepoint_id)
            active = i < self._config.target_active_bands
            band = PirateBand(
                band_id=tpl.band_id,
                name_zh_tw=tpl.name_zh_tw,
                circle_gov_id=tpl.circle_gov_id,
                chokepoint_id=tpl.chokepoint_id,
                ship_type_ids=tpl.ship_types,
                ships=ships,
                armory_pts=arm_pts,
                active=active,
                current_bucket_id=pbuckets[0] if (active and pbuckets) else 0,
                patrol_cursor=0,
                patrol_buckets=pbuckets,
            )
            self._bands[tpl.band_id] = band

    def list_active_bands(self) -> tuple[PirateBand, ...]:
        return tuple(
            self._bands[k] for k in sorted(self._bands.keys()) if self._bands[k].active
        )

    def list_all_bands(self) -> tuple[PirateBand, ...]:
        return tuple(self._bands[k] for k in sorted(self._bands.keys()))

    def on_battle_finished(self, band_id: str, *, defeated: bool, current_tick: int) -> None:
        band = self._bands.get(band_id)
        if band is None:
            return
        band.in_combat = False
        if defeated:
            band.active = False
            band.current_bucket_id = 0
            band.respawn_at_tick = current_tick + self._config.respawn_cooldown_ticks
        else:
            band.cooldown_until_tick = current_tick + self._config.post_engagement_cooldown_ticks

    def advance_and_intercept(self, world: Any, current_tick: int) -> list[str]:
        """推進海寇重生、空間桶槽巡邏，並對同桶槽商船隊檢查威懾與觸發海戰。"""
        if not self._config.enabled:
            return []
        self.ensure_initialized(world)
        nc = getattr(world, "naval_combat", None)
        mn = world.maritime_network
        if nc is None or not nc.enabled or mn is None:
            return []

        active_cnt = sum(1 for b in self._bands.values() if b.active)
        tpl_by_id = {t.band_id: t for t in self._config.band_templates}

        # 1. 重生到期海寇（保持 <= target_active_bands）
        for bid in sorted(self._bands.keys()):
            if active_cnt >= self._config.target_active_bands:
                break
            band = self._bands[bid]
            if not band.active and current_tick >= band.respawn_at_tick:
                tpl = tpl_by_id.get(bid)
                if tpl is None:
                    continue
                ships, arm_pts = self._build_ships_for_template(tpl)
                if ships:
                    band.ships = ships
                    band.armory_pts = arm_pts
                    band.active = True
                    band.in_combat = False
                    band.patrol_cursor = 0
                    band.patrol_buckets = self._compute_patrol_buckets(world, tpl.chokepoint_id)
                    band.current_bucket_id = band.patrol_buckets[0] if band.patrol_buckets else 0
                    active_cnt += 1

        started_battle_ids: list[str] = []
        # 2. 空間桶槽巡邏與遭遇檢查
        for bid in sorted(self._bands.keys()):
            band = self._bands[bid]
            if not band.active or band.in_combat:
                continue
            if band.patrol_buckets:
                # 偶數刻停駐於要衝或微步移動，穩定維持要衝威脅
                if current_tick % 2 == 0:
                    band.patrol_cursor = (band.patrol_cursor + 1) % len(band.patrol_buckets)
                band.current_bucket_id = band.patrol_buckets[band.patrol_cursor]
            if current_tick < band.cooldown_until_tick or band.current_bucket_id <= 0:
                continue
            fids = mn.fleets_in_bucket(band.current_bucket_id)
            if not fids:
                continue
            for fid in fids:
                fl: Fleet = world.fleet_registry.get_fleet(fid)
                if fl.in_combat:
                    continue
                is_docked_chokepoint = (
                    fl.status is FleetStatus.DOCKED
                    and fl.current_port_id is not None
                    and not world.sea_chart.is_port(fl.current_port_id)
                )
                if fl.status is not FleetStatus.SAILING and not is_docked_chokepoint:
                    continue
                if current_tick < fl.pirate_immunity_until_tick or current_tick < fl.pirate_intercept_cooldown_until_tick:
                    continue
                # 威懾退避判定
                p_det = band.total_deterrence_rating
                m_det = fl.total_deterrence_rating
                if p_det > 0 and m_det >= p_det * self._config.deterrence_avoid_multiplier:
                    self._deterred_count += 1
                    fl.set_pirate_intercept_cooldown_until_tick(
                        max(fl.pirate_intercept_cooldown_until_tick, current_tick + self._config.fleet_intercept_cooldown_ticks)
                    )
                    continue
                # 遭遇即刻上鎖防同小時連環攔截冷卻
                fl.set_pirate_intercept_cooldown_until_tick(
                    max(fl.pirate_intercept_cooldown_until_tick, current_tick + self._config.fleet_intercept_cooldown_ticks)
                )
                # 觸發海戰（AI 商隊或執行自動航線之玩家船隊啟用 auto_delegate）
                auto_route = world.get_player_auto_route(fl.fleet_id) if fl.owner_account.account_type is AccountType.PLAYER else None
                has_active_route = auto_route is not None and bool(getattr(auto_route, "enabled", False))
                auto_del = (fl.owner_account.account_type is AccountType.TRADER) or has_active_route
                node_obj = world.sea_chart.get_node(band.chokepoint_id)
                loc_lbl = (
                    f"{node_obj.name_zh_tw}海域"
                    if (node_obj is not None and node_obj.name_zh_tw)
                    else band.chokepoint_id
                )
                battle = nc.start_battle(
                    merchant_fleet=fl,
                    pirate_band_id=band.band_id,
                    pirate_name_zh=band.name_zh_tw,
                    pirate_ships=list(band.ships),
                    pirate_armory_pts=band.armory_pts,
                    circle_gov_id=band.circle_gov_id,
                    location_label=loc_lbl,
                    bucket_id=band.current_bucket_id,
                    current_tick=current_tick,
                    auto_delegate=auto_del,
                    attacker_motive="raider",
                    defender_motive="convoy",
                )
                if has_active_route:
                    from silver_sim.auto_route import (
                        COMBAT_DOCTRINE_ARMED_ENGAGE,
                        COMBAT_DOCTRINE_ESCORT_RETREAT,
                        COMBAT_DOCTRINE_RANSOM_PARLEY,
                    )
                    from silver_sim.naval_combat import CombatOrder
                    doctrine = str(getattr(auto_route, "combat_doctrine", COMBAT_DOCTRINE_ESCORT_RETREAT))
                    if doctrine == COMBAT_DOCTRINE_RANSOM_PARLEY:
                        nc.request_ransom(battle.battle_id)
                    else:
                        m_cannons = sum(int(ms0.ship_type.cannons) for ms0 in battle.merchant_ships)
                        p_cannons = sum(int(ps0.ship_type.cannons) for ps0 in battle.pirate_ships)
                        outgunned = m_cannons < p_cannons
                        for ms in battle.merchant_ships:
                            cannons_n = int(ms.ship_type.cannons)
                            if cannons_n <= 0:
                                nc.set_ship_order(battle.battle_id, ms.ship_id, CombatOrder.RETREAT)
                            elif doctrine == COMBAT_DOCTRINE_ARMED_ENGAGE:
                                nc.set_ship_order(
                                    battle.battle_id,
                                    ms.ship_id,
                                    CombatOrder.BOARD if ms.ship_type.boarding_mult >= Fraction(6, 5) else CombatOrder.SKIRMISH,
                                )
                            elif outgunned and ms.ship_type.ship_role != "warship":
                                nc.set_ship_order(battle.battle_id, ms.ship_id, CombatOrder.RETREAT)
                            else:
                                # escort_screen_retreat：火力足夠或主力戰艦斷後掩護無炮商船撤離
                                nc.set_ship_order(
                                    battle.battle_id,
                                    ms.ship_id,
                                    CombatOrder.BOARD if ms.ship_type.boarding_mult >= Fraction(6, 5) else CombatOrder.SKIRMISH,
                                )
                band.in_combat = True
                self._encounters_triggered += 1
                started_battle_ids.append(battle.battle_id)
                break
        return started_battle_ids

    def telemetry(self) -> dict[str, Any]:
        return {
            "active_bands": sum(1 for b in self._bands.values() if b.active),
            "in_combat_bands": sum(1 for b in self._bands.values() if b.active and b.in_combat),
            "total_bands": len(self._bands),
            "deterred_count": self._deterred_count,
            "encounters_triggered": self._encounters_triggered,
        }

    def export_save_state(self) -> dict[str, Any]:
        return {
            "enabled": self._config.enabled,
            "initialized": self._initialized,
            "spawn_seq": self._spawn_seq,
            "deterred_count": self._deterred_count,
            "encounters_triggered": self._encounters_triggered,
            "bands": {
                bid: {
                    "band_id": b.band_id,
                    "name_zh_tw": b.name_zh_tw,
                    "circle_gov_id": b.circle_gov_id,
                    "chokepoint_id": b.chokepoint_id,
                    "ship_type_ids": list(b.ship_type_ids),
                    "ships": [
                        {
                            "ship_id": s.ship_id,
                            "ship_type_id": s.ship_type.ship_type_id,
                            "crew_count": s.effective_crew_count,
                            "hull_raw": s.effective_hull_raw,
                            "hull_scale": s.hull_scale,
                        }
                        for s in b.ships
                    ],
                    "armory_pts": b.armory_pts,
                    "active": b.active,
                    "in_combat": b.in_combat,
                    "cooldown_until_tick": b.cooldown_until_tick,
                    "respawn_at_tick": b.respawn_at_tick,
                    "current_bucket_id": b.current_bucket_id,
                    "patrol_cursor": b.patrol_cursor,
                    "patrol_buckets": list(b.patrol_buckets),
                }
                for bid, b in sorted(self._bands.items())
            },
        }

    def restore_save_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        if "enabled" in state:
            object.__setattr__(self._config, "enabled", bool(state["enabled"]))
        self._initialized = bool(state.get("initialized", False))
        self._spawn_seq = int(state.get("spawn_seq", 0))
        self._deterred_count = int(state.get("deterred_count", 0))
        self._encounters_triggered = int(state.get("encounters_triggered", 0))
        self._bands.clear()
        for bid, bd in (state.get("bands") or {}).items():
            ships: list[Ship] = []
            for sd in bd.get("ships", []):
                spec = self._ship_types.get(str(sd["ship_type_id"]))
                if spec is None:
                    continue
                ships.append(
                    Ship(
                        ship_id=str(sd["ship_id"]),
                        ship_type=spec,
                        crew_count=int(sd["crew_count"]),
                        hull_scale=int(sd["hull_scale"]),
                        current_hull_raw=int(sd["hull_raw"]),
                    )
                )
            self._bands[str(bid)] = PirateBand(
                band_id=str(bd["band_id"]),
                name_zh_tw=str(bd["name_zh_tw"]),
                circle_gov_id=str(bd["circle_gov_id"]),
                chokepoint_id=str(bd["chokepoint_id"]),
                ship_type_ids=tuple(str(x) for x in bd.get("ship_type_ids", [])),
                ships=ships,
                armory_pts=int(bd.get("armory_pts", 0)),
                active=bool(bd.get("active", True)),
                in_combat=bool(bd.get("in_combat", False)),
                cooldown_until_tick=int(bd.get("cooldown_until_tick", 0)),
                respawn_at_tick=int(bd.get("respawn_at_tick", 0)),
                current_bucket_id=int(bd.get("current_bucket_id", 0)),
                patrol_cursor=int(bd.get("patrol_cursor", 0)),
                patrol_buckets=tuple(int(x) for x in bd.get("patrol_buckets", [])),
            )
