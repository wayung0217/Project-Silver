"""並行海戰戰術子系統（Stage 2 / G9B — 1D 對壘座標軸、每 Tick 雙邊同步回合、零拆隊待命）。

核心規格：
- 1D 海距座標軸 `x ∈ [-100, +100]`，我方左翼初始 `x = -38`、敵方右翼初始 `x = +38`（海距 `76` 海丈）。
- 四段距離帶：`D <= 20` 接舷、`20 < D <= 60` 中近齊射／霰彈、`60 < D <= 85` 重炮壓制（蓋倫/龜甲/廣船/福船）、`|x| >= 100` 脫離。
- 每 1 Tick 內所有仍在場 `ACTIVE_COMBAT` 存活船隻同步計算位移與火力，於該 Tick 結尾統一套用損血／損帆／傷亡／軍械消耗（零先手偏袒）。
- 單船越過 `x <= -100` 標記為 `ESCAPED_STANDBY`（絕不拆隊）；護航艦全沉而場外有待命商船則僅除名沉艦並按艙容佔比核銷隨船貨物，原船隊突圍續航。
- 戰術船帆 `sail_hp ∈ [0, 100]` 戰後自動重置 `100`；不做單門炸炮補貨；生擒限 `lancaran`/`sekibune` 且我方 `< 8` 艘。
- 剿匪賞銀一律自所屬通商圈 `AccountType.GOV` 依可用餘額實支（零印鈔），並獎勵通商聲望。
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction
import math
from typing import Any

from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import Fleet, Ship, ShipTypeSpec
from silver_sim.hull_repair import HullRepairConfig, compute_hull_speed_multiplier
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)


MAX_ROUND_EVENTS_KEPT: int = 40
SKIRMISH_BAND_PAD_BOARD_MAX: int = 5
SKIRMISH_BAND_PAD_BOARD_MIN: int = 1
SKIRMISH_BAND_PAD_RANGE: int = 5
SKIRMISH_BAND_WIDTH: int = 10
SKIRMISH_BAND_TRIG_PAD: int = 5


class CombatOrder(str, Enum):
    BOARD = "board"
    SKIRMISH = "skirmish"
    RETREAT = "retreat"


class AmmoType(str, Enum):
    SOLID = "solid"
    CHAIN = "chain"
    GRAPE = "grape"


class CombatShipStatus(str, Enum):
    ACTIVE_COMBAT = "active_combat"
    ESCAPED_STANDBY = "escaped_standby"
    SUNK = "sunk"
    SURRENDERED = "surrendered"


@dataclass(frozen=True, slots=True)
class AmmoSpec:
    hull_mult: Fraction
    sail_mult: Fraction
    crew_mult: Fraction
    max_range: int


@dataclass(frozen=True, slots=True)
class NavalCombatConfig:
    enabled: bool = True
    axis_min: int = -100
    axis_max: int = 100
    defender_start_x: int = -38
    attacker_start_x: int = 38
    boarding_range: int = 20
    mid_cannon_range: int = 60
    long_cannon_range: int = 85
    heavy_cannon_ship_types: frozenset[str] = field(default_factory=frozenset)
    skirmish_heavy_min_range: int = 65
    skirmish_heavy_max_range: int = 80
    skirmish_light_min_range: int = 35
    skirmish_light_max_range: int = 55
    skirmish_retreat_trigger_heavy: int = 60
    skirmish_retreat_trigger_light: int = 25
    skirmish_fallback_speed_mult: Fraction = Fraction(1, 2)
    skirmish_broadside_damage_mult: Fraction = Fraction(23, 20)
    move_cells_to_axis_scale: int = 12
    sail_max_hp: int = 100
    sail_speed_base_ratio: Fraction = Fraction(1, 4)
    sail_speed_variable_ratio: Fraction = Fraction(3, 4)
    ammo_specs: Mapping[AmmoType, AmmoSpec] = field(
        default_factory=lambda: {
            AmmoType.SOLID: AmmoSpec(Fraction(1, 1), Fraction(3, 20), Fraction(3, 10), 85),
            AmmoType.CHAIN: AmmoSpec(Fraction(1, 5), Fraction(13, 10), Fraction(1, 10), 85),
            AmmoType.GRAPE: AmmoSpec(Fraction(1, 4), Fraction(1, 5), Fraction(9, 5), 60),
        }
    )
    base_hull_damage_per_cannon: Fraction = Fraction(2, 1)
    base_sail_damage_per_cannon: Fraction = Fraction(1, 1)
    base_crew_shrapnel_per_cannon: Fraction = Fraction(3, 10)
    hull_yellow_firepower_mult: Fraction = Fraction(7, 10)
    hull_red_firepower_mult: Fraction = Fraction(2, 5)
    anti_boarding_shrapnel_mult: Fraction = Fraction(1, 2)
    anti_boarding_melee_mult: Fraction = Fraction(3, 20)
    unarmed_boarding_power_mult: Fraction = Fraction(7, 20)
    unarmed_casualty_mult: Fraction = Fraction(3, 2)
    boarding_base_casualty_rate: Fraction = Fraction(9, 50)
    disengage_base_chance_pct: int = 55
    disengage_min_chance_pct: int = 20
    disengage_max_chance_pct: int = 90
    armory_cost_per_armed_tick: int = 12
    armory_cost_per_armed_death: int = 50
    surrender_crew_ratio: Fraction = Fraction(1, 5)
    max_ships_per_fleet: int = 8
    ransom_cargo_share: Fraction = Fraction(2, 5)
    ransom_cash_ratio_of_cargo_value: Fraction = Fraction(1, 4)
    ransom_cash_min_taels: Fraction = Fraction(200, 1)
    ransom_cash_max_taels: Fraction = Fraction(5000, 1)
    post_battle_immunity_ticks: int = 24
    bounty_per_pirate_ship_taels: Fraction = Fraction(1200, 1)
    scuttle_prize_per_ship_taels: Fraction = Fraction(600, 1)
    bounty_standing_points_per_ship: int = 35
    max_battle_ticks: int = 96
    max_battle_reports_kept: int = 120
    ai_ransom_hull_ratio: Fraction = Fraction(2, 5)
    ai_ransom_crew_ratio: Fraction = Fraction(11, 20)
    ai_ransom_unarmed_boarding_margin: int = 20
    pirate_chain_shot_target_sail_threshold: int = 45
    pirate_grape_shot_crew_ratio: Fraction = Fraction(2, 5)
    hit_base_pct: int = 85
    hit_min_pct: int = 35
    hit_max_pct: int = 95
    hit_ref_range: int = 50
    hit_range_slope: Fraction = Fraction(1, 2)
    evade_speed_mult: int = 18
    evade_boarding_stance_mult: Fraction = Fraction(1, 2)
    grape_hit_bonus_pct: int = 10
    captain_hit_stat_slope: Fraction = Fraction(1, 4)


@dataclass(slots=True)
class CombatShipState:
    ship_id: str
    ship_type_id: str
    ship_type: ShipTypeSpec
    side: str  # "player" or "pirate"
    x: Fraction
    hull_raw: int
    max_hull_raw: int
    hull_scale: int
    sail_hp: int
    crew: int
    start_crew: int
    status: CombatShipStatus
    order: CombatOrder
    ammo: AmmoType
    pinned_target_id: str | None = None
    pinned_by_ids: set[str] = field(default_factory=set)
    cargo_capacity: Fraction = Fraction(1, 1)
    is_heavy_cannon: bool = False
    manual_target_id: str = ""
    targetable: bool = True
    captain_combat_stat: int = 0


@dataclass(slots=True)
class BattleState:
    battle_id: str
    started_tick: int
    location_label: str
    bucket_id: int
    circle_gov_id: str
    merchant_fleet_id: str
    pirate_band_id: str
    pirate_name_zh: str
    merchant_owner_type: str
    merchant_owner_id: str
    merchant_armory_pts: int
    pirate_armory_pts: int
    merchant_ships: list[CombatShipState]
    pirate_ships: list[CombatShipState]
    rounds_elapsed: int = 0
    auto_delegate: bool = False
    pending_ransom: bool = False
    resolved: bool = False
    outcome: str = ""
    logs: list[str] = field(default_factory=list)
    round_events: list[dict[str, Any]] = field(default_factory=list)


@dataclass(frozen=True, slots=True)
class BattleReportRecord:
    """結構化海戰戰報（供商號消息欄與戰報詳單顯示，支援存讀檔）。"""

    battle_id: str
    started_tick: int
    ended_tick: int
    rounds_elapsed: int
    location_label: str
    merchant_fleet_id: str
    merchant_owner_type: str
    merchant_owner_id: str
    pirate_band_id: str
    pirate_name_zh: str
    circle_gov_id: str
    outcome: str  # "victory" | "breakout" | "ransomed" | "defeat" | "disengaged"
    merchant_ships_sunk: tuple[str, ...]
    pirate_ships_sunk: tuple[str, ...]
    pirate_ships_captured: tuple[str, ...]
    pirate_ships_scuttled: tuple[str, ...]
    merchant_crew_lost: int
    pirate_crew_lost: int
    captured_crew_joined: int
    bounty_paid_raw: int
    ransom_cash_raw: int
    cargo_lost_raw_by_good: dict[str, int]
    cargo_lost_cost_raw: int
    armory_spent_pts: int
    standing_points_awarded: int
    summary_lines: tuple[str, ...]

    def to_dict(self) -> dict[str, Any]:
        return {
            "battle_id": self.battle_id,
            "started_tick": self.started_tick,
            "ended_tick": self.ended_tick,
            "rounds_elapsed": self.rounds_elapsed,
            "location_label": self.location_label,
            "merchant_fleet_id": self.merchant_fleet_id,
            "merchant_owner_type": self.merchant_owner_type,
            "merchant_owner_id": self.merchant_owner_id,
            "pirate_band_id": self.pirate_band_id,
            "pirate_name_zh": self.pirate_name_zh,
            "circle_gov_id": self.circle_gov_id,
            "outcome": self.outcome,
            "merchant_ships_sunk": list(self.merchant_ships_sunk),
            "pirate_ships_sunk": list(self.pirate_ships_sunk),
            "pirate_ships_captured": list(self.pirate_ships_captured),
            "pirate_ships_scuttled": list(self.pirate_ships_scuttled),
            "merchant_crew_lost": self.merchant_crew_lost,
            "pirate_crew_lost": self.pirate_crew_lost,
            "captured_crew_joined": self.captured_crew_joined,
            "bounty_paid_raw": self.bounty_paid_raw,
            "ransom_cash_raw": self.ransom_cash_raw,
            "cargo_lost_raw_by_good": dict(self.cargo_lost_raw_by_good),
            "cargo_lost_cost_raw": self.cargo_lost_cost_raw,
            "armory_spent_pts": self.armory_spent_pts,
            "standing_points_awarded": self.standing_points_awarded,
            "summary_lines": list(self.summary_lines),
        }

    @classmethod
    def from_dict(cls, d: Mapping[str, Any]) -> BattleReportRecord:
        return cls(
            battle_id=str(d["battle_id"]),
            started_tick=int(d["started_tick"]),
            ended_tick=int(d["ended_tick"]),
            rounds_elapsed=int(d["rounds_elapsed"]),
            location_label=str(d["location_label"]),
            merchant_fleet_id=str(d["merchant_fleet_id"]),
            merchant_owner_type=str(d["merchant_owner_type"]),
            merchant_owner_id=str(d["merchant_owner_id"]),
            pirate_band_id=str(d["pirate_band_id"]),
            pirate_name_zh=str(d["pirate_name_zh"]),
            circle_gov_id=str(d["circle_gov_id"]),
            outcome=str(d["outcome"]),
            merchant_ships_sunk=tuple(str(x) for x in d.get("merchant_ships_sunk", [])),
            pirate_ships_sunk=tuple(str(x) for x in d.get("pirate_ships_sunk", [])),
            pirate_ships_captured=tuple(str(x) for x in d.get("pirate_ships_captured", [])),
            pirate_ships_scuttled=tuple(str(x) for x in d.get("pirate_ships_scuttled", [])),
            merchant_crew_lost=int(d.get("merchant_crew_lost", 0)),
            pirate_crew_lost=int(d.get("pirate_crew_lost", 0)),
            captured_crew_joined=int(d.get("captured_crew_joined", 0)),
            bounty_paid_raw=int(d.get("bounty_paid_raw", 0)),
            ransom_cash_raw=int(d.get("ransom_cash_raw", 0)),
            cargo_lost_raw_by_good={
                str(k): int(v) for k, v in (d.get("cargo_lost_raw_by_good") or {}).items()
            },
            cargo_lost_cost_raw=int(d.get("cargo_lost_cost_raw", 0)),
            armory_spent_pts=int(d.get("armory_spent_pts", 0)),
            standing_points_awarded=int(d.get("standing_points_awarded", 0)),
            summary_lines=tuple(str(x) for x in d.get("summary_lines", [])),
        )


def _floor_frac_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return val.numerator // val.denominator


def _ceil_frac_int(val: Fraction) -> int:
    if val <= 0:
        return 0
    return (val.numerator + val.denominator - 1) // val.denominator


def _money_raw_floor(val: Fraction, money_scale: int) -> int:
    return _floor_frac_int(val * money_scale)


def _clamp_frac(val: Fraction, lo: Fraction, hi: Fraction) -> Fraction:
    if val < lo:
        return lo
    if val > hi:
        return hi
    return val


class _DetRng:
    """純整數確定性 LCG（與世界主 RNG 完全隔離，確保戰術隨機可 1:1 跨語言重現與存讀檔）。"""

    def __init__(self, seed: int = 1234567) -> None:
        self.state: int = seed & 0xFFFFFFFF

    def next_int(self, mod: int) -> int:
        if mod <= 1:
            return 0
        self.state = (self.state * 1664525 + 1013904223) & 0xFFFFFFFF
        return self.state % mod

    def next_pct(self) -> int:
        return self.next_int(100)


class NavalCombatSystem:
    """管理所有進行中海戰、每 Tick 雙邊同步結算、戰後財貨／船員／賞銀與戰報歷史。"""

    def __init__(
        self,
        *,
        config: NavalCombatConfig,
        money_scale: int,
        qty_scale: int,
        ship_types: Mapping[str, ShipTypeSpec],
        rng_seed: int = 9876543,
    ) -> None:
        self._config = config
        self._money_scale = money_scale
        self._qty_scale = qty_scale
        self._ship_types = dict(ship_types)
        self._rng = _DetRng(rng_seed)
        self._battle_seq: int = 0
        self._capture_seq: int = 0
        self._active_battles: dict[str, BattleState] = {}
        self._battle_reports: list[BattleReportRecord] = []
        self._pending_combat_lost_goods_raw: dict[str, int] = {}

        # 累計統計（供 Scorecard 與守恆檢驗）
        self._total_battles_started: int = 0
        self._total_battles_resolved: int = 0
        self._total_crew_combat_lost: int = 0
        self._total_crew_captured_joined: int = 0
        self._total_merchant_ships_sunk: int = 0
        self._total_pirate_ships_defeated: int = 0
        self._total_pirate_ships_captured: int = 0
        self._total_bounty_paid_raw: int = 0
        self._total_ransom_cash_raw: int = 0
        self._total_cargo_lost_raw_by_good: dict[str, int] = {}
        self._total_battles_by_outcome: dict[str, int] = {}

    @property
    def config(self) -> NavalCombatConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    @property
    def total_crew_combat_lost(self) -> int:
        return self._total_crew_combat_lost

    @property
    def total_crew_captured_joined(self) -> int:
        return self._total_crew_captured_joined

    def active_battles(self) -> tuple[BattleState, ...]:
        return tuple(self._active_battles[k] for k in sorted(self._active_battles.keys()))

    def get_battle(self, battle_id: str) -> BattleState | None:
        return self._active_battles.get(battle_id)

    def get_battle_for_fleet(self, fleet_id: str) -> BattleState | None:
        for b in self._active_battles.values():
            if b.merchant_fleet_id == fleet_id:
                return b
        return None

    def battle_reports(self) -> tuple[BattleReportRecord, ...]:
        return tuple(self._battle_reports)

    def consume_pending_combat_lost_goods(self) -> dict[str, int]:
        snap = dict(self._pending_combat_lost_goods_raw)
        self._pending_combat_lost_goods_raw.clear()
        return snap

    def _default_order_for_ship(self, spec: ShipTypeSpec) -> CombatOrder:
        # 規格：無炮純商船鳥船／沙船預設【全速撤退】，帶炮船預設【控距炮戰】
        if spec.cannons <= 0:
            return CombatOrder.RETREAT
        return CombatOrder.SKIRMISH

    def _ship_weapon_range(self, st: CombatShipState) -> int:
        if st.ship_type.cannons <= 0:
            return 0
        if st.is_heavy_cannon:
            return self._config.long_cannon_range
        return self._config.mid_cannon_range

    def _hull_firepower_mult(self, st: CombatShipState, hull_cfg: HullRepairConfig | None) -> Fraction:
        ratio = Fraction(max(0, st.hull_raw), max(1, st.max_hull_raw))
        red_thr = hull_cfg.red_zone_mandatory_ratio if hull_cfg is not None else Fraction(1, 5)
        yel_thr = hull_cfg.yellow_zone_upper_ratio if hull_cfg is not None else Fraction(3, 5)
        if ratio <= red_thr:
            return self._config.hull_red_firepower_mult
        if ratio <= yel_thr:
            return self._config.hull_yellow_firepower_mult
        return Fraction(1, 1)

    def _sail_speed_mult(self, sail_hp: int) -> Fraction:
        clamped = max(0, min(self._config.sail_max_hp, sail_hp))
        return self._config.sail_speed_base_ratio + (
            self._config.sail_speed_variable_ratio
            * Fraction(clamped, self._config.sail_max_hp)
        )

    def _ship_move_speed(
        self, st: CombatShipState, hull_cfg: HullRepairConfig | None
    ) -> Fraction:
        hull_ratio = Fraction(max(0, st.hull_raw), max(1, st.max_hull_raw))
        hull_mult = (
            compute_hull_speed_multiplier(hull_ratio, hull_cfg)
            if (hull_cfg is not None and hull_cfg.enabled)
            else Fraction(1, 1)
        )
        min_c = max(1, st.ship_type.min_crew)
        crew_mult = (
            Fraction(1, 1)
            if st.crew >= min_c
            else max(Fraction(1, 2), Fraction(max(0, st.crew), min_c))
        )
        sail_mult = self._sail_speed_mult(st.sail_hp)
        return (
            st.ship_type.speed_cells_per_tick
            * self._config.move_cells_to_axis_scale
            * hull_mult
            * crew_mult
            * sail_mult
        )

    def _is_heavy_ship_type(self, spec: ShipTypeSpec) -> bool:
        if self._config.heavy_cannon_ship_types:
            return spec.ship_type_id in self._config.heavy_cannon_ship_types
        return spec.cannons >= 6

    def start_battle(
        self,
        *,
        merchant_fleet: Fleet,
        pirate_band_id: str,
        pirate_name_zh: str,
        pirate_ships: list[Ship],
        pirate_armory_pts: int,
        circle_gov_id: str,
        location_label: str,
        bucket_id: int,
        current_tick: int,
        auto_delegate: bool = False,
    ) -> BattleState:
        self._battle_seq += 1
        bid = f"battle_{current_tick}_{self._battle_seq:04d}"
        cfg = self._config
        m_states: list[CombatShipState] = []
        for s in merchant_fleet.ships:
            m_states.append(
                CombatShipState(
                    ship_id=s.ship_id,
                    ship_type_id=s.ship_type.ship_type_id,
                    ship_type=s.ship_type,
                    side="player",
                    x=Fraction(cfg.defender_start_x, 1),
                    hull_raw=s.effective_hull_raw,
                    max_hull_raw=s.max_hull_raw,
                    hull_scale=s.hull_scale,
                    sail_hp=cfg.sail_max_hp,
                    crew=s.effective_crew_count,
                    start_crew=s.effective_crew_count,
                    status=CombatShipStatus.ACTIVE_COMBAT,
                    order=self._default_order_for_ship(s.ship_type),
                    ammo=AmmoType.SOLID,
                    cargo_capacity=s.ship_type.cargo_capacity,
                    is_heavy_cannon=self._is_heavy_ship_type(s.ship_type),
                )
            )
        p_states: list[CombatShipState] = []
        for s in pirate_ships:
            # 海寇傾向突進接舷以奪貨
            p_order = CombatOrder.BOARD if s.ship_type.boarding_mult >= Fraction(6, 5) or s.ship_type.cannons < 6 else CombatOrder.SKIRMISH
            p_states.append(
                CombatShipState(
                    ship_id=s.ship_id,
                    ship_type_id=s.ship_type.ship_type_id,
                    ship_type=s.ship_type,
                    side="pirate",
                    x=Fraction(cfg.attacker_start_x, 1),
                    hull_raw=s.effective_hull_raw,
                    max_hull_raw=s.max_hull_raw,
                    hull_scale=s.hull_scale,
                    sail_hp=cfg.sail_max_hp,
                    crew=s.effective_crew_count,
                    start_crew=s.effective_crew_count,
                    status=CombatShipStatus.ACTIVE_COMBAT,
                    order=p_order,
                    ammo=AmmoType.SOLID,
                    cargo_capacity=s.ship_type.cargo_capacity,
                    is_heavy_cannon=self._is_heavy_ship_type(s.ship_type),
                )
            )
        battle = BattleState(
            battle_id=bid,
            started_tick=current_tick,
            location_label=location_label,
            bucket_id=bucket_id,
            circle_gov_id=circle_gov_id,
            merchant_fleet_id=merchant_fleet.fleet_id,
            pirate_band_id=pirate_band_id,
            pirate_name_zh=pirate_name_zh,
            merchant_owner_type=merchant_fleet.owner_account.account_type.value,
            merchant_owner_id=merchant_fleet.owner_account.entity_id,
            merchant_armory_pts=merchant_fleet.armory_pts,
            pirate_armory_pts=max(0, int(pirate_armory_pts)),
            merchant_ships=m_states,
            pirate_ships=p_states,
            auto_delegate=auto_delegate,
            logs=[f"於{location_label}遭遇{pirate_name_zh}（海距 {cfg.attacker_start_x - cfg.defender_start_x} 海丈）"],
        )
        self._active_battles[bid] = battle
        merchant_fleet.set_active_battle_id(bid)
        self._total_battles_started += 1
        return battle

    def set_ship_order(self, battle_id: str, ship_id: str, order: CombatOrder) -> bool:
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return False
        for s in b.merchant_ships:
            if s.ship_id == ship_id and s.status is CombatShipStatus.ACTIVE_COMBAT:
                s.order = order
                return True
        return False

    def set_ship_ammo(self, battle_id: str, ship_id: str, ammo: AmmoType) -> bool:
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return False
        for s in b.merchant_ships:
            if s.ship_id == ship_id and s.status is CombatShipStatus.ACTIVE_COMBAT:
                s.ammo = ammo
                return True
        return False

    def set_ship_target(self, battle_id: str, ship_id: str, target_ship_id: str) -> bool:
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return False
        actor: CombatShipState | None = None
        for s in b.merchant_ships:
            if s.ship_id == ship_id and s.status is CombatShipStatus.ACTIVE_COMBAT:
                actor = s
                break
        if actor is None:
            return False
        if not target_ship_id:
            actor.manual_target_id = ""
            return True
        for e in b.pirate_ships:
            if (
                e.ship_id == target_ship_id
                and e.status is CombatShipStatus.ACTIVE_COMBAT
                and e.targetable
            ):
                actor.manual_target_id = target_ship_id
                return True
        return False

    def set_fleet_order(self, battle_id: str, order: CombatOrder) -> int:
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return 0
        cnt = 0
        for s in b.merchant_ships:
            if s.status is CombatShipStatus.ACTIVE_COMBAT:
                s.order = order
                cnt += 1
        return cnt

    def set_fleet_ammo(self, battle_id: str, ammo: AmmoType) -> int:
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return 0
        cnt = 0
        for s in b.merchant_ships:
            if s.status is CombatShipStatus.ACTIVE_COMBAT:
                s.ammo = ammo
                cnt += 1
        return cnt

    def set_auto_delegate(self, battle_id: str, enabled: bool) -> bool:
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return False
        b.auto_delegate = bool(enabled)
        return True

    def request_ransom(self, battle_id: str) -> bool:
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return False
        b.pending_ransom = True
        return True

    def _active_list(self, ships: list[CombatShipState]) -> list[CombatShipState]:
        return [s for s in ships if s.status is CombatShipStatus.ACTIVE_COMBAT]

    def _append_round_event(
        self,
        b: BattleState,
        *,
        current_tick: int,
        kind: str,
        actor: CombatShipState,
        target: CombatShipState | None,
        ammo: str = "",
        hull_d: int = 0,
        sail_d: int = 0,
        crew_d: int = 0,
    ) -> None:
        ev = {
            "tick": current_tick,
            "round": b.rounds_elapsed,
            "kind": kind,
            "actor_id": actor.ship_id,
            "actor_name_zh": actor.ship_id,
            "actor_side": actor.side,
            "target_id": target.ship_id if target is not None else "",
            "target_name_zh": target.ship_id if target is not None else "",
            "target_side": target.side if target is not None else "",
            "ammo": ammo,
            "hull_dmg": hull_d,
            "sail_dmg": sail_d,
            "crew_dmg": crew_d,
        }
        b.round_events.append(ev)
        while len(b.round_events) > MAX_ROUND_EVENTS_KEPT:
            b.round_events.pop(0)

    def _pick_nearest(
        self, actor: CombatShipState, enemies: list[CombatShipState]
    ) -> CombatShipState | None:
        if not enemies:
            return None
        # 若被護航艦纏住，優先鎖定纏鬥目標
        if actor.pinned_by_ids:
            pinned_alive = [e for e in enemies if e.ship_id in actor.pinned_by_ids]
            if pinned_alive:
                pinned_alive.sort(key=lambda e: (abs(e.x - actor.x), e.ship_id))
                return pinned_alive[0]
        return min(enemies, key=lambda e: (abs(e.x - actor.x), e.ship_id))

    def _resolve_target(
        self, actor: CombatShipState, enemies: list[CombatShipState]
    ) -> CombatShipState | None:
        if not enemies:
            return None
        if actor.pinned_by_ids:
            pinned_alive = [e for e in enemies if e.ship_id in actor.pinned_by_ids]
            if pinned_alive:
                pinned_alive.sort(key=lambda e: (abs(e.x - actor.x), e.ship_id))
                return pinned_alive[0]
        if actor.manual_target_id:
            for e in enemies:
                if e.ship_id == actor.manual_target_id and e.targetable:
                    return e
            actor.manual_target_id = ""
        return self._pick_nearest(actor, enemies)

    def _calc_armed_counts(self, crew: int, armory_pts: int) -> tuple[int, int]:
        if crew <= 0:
            return 0, 0
        armed = min(crew, max(0, armory_pts) // 100)
        return armed, crew - armed

    def _compute_hit_chance_pct(
        self,
        actor: CombatShipState,
        target: CombatShipState,
        dist: Fraction,
        ammo: AmmoType,
        hull_cfg: HullRepairConfig | None,
    ) -> int:
        cfg = self._config
        dist_mod = math.floor((Fraction(cfg.hit_ref_range, 1) - dist) * cfg.hit_range_slope)
        v_eff = self._ship_move_speed(target, hull_cfg) / Fraction(max(1, cfg.move_cells_to_axis_scale), 1)
        if target.pinned_by_ids:
            stance_mult = Fraction(0, 1)
        elif target.order is CombatOrder.BOARD:
            stance_mult = cfg.evade_boarding_stance_mult
        else:
            stance_mult = Fraction(1, 1)
        evade_mod = math.floor(v_eff * Fraction(cfg.evade_speed_mult, 1) * stance_mult)
        ammo_mod = cfg.grape_hit_bonus_pct if ammo is AmmoType.GRAPE else 0
        captain_mod = math.floor(
            Fraction(actor.captain_combat_stat - target.captain_combat_stat, 1)
            * cfg.captain_hit_stat_slope
        )
        return max(
            cfg.hit_min_pct,
            min(cfg.hit_max_pct, cfg.hit_base_pct + dist_mod - evade_mod + ammo_mod + captain_mod),
        )

    def step_battle_round(
        self,
        battle_id: str,
        world: Any,
        current_tick: int,
    ) -> BattleReportRecord | None:
        """推進單場海戰 1 Tick（100% 雙邊同步回合：當回合被擊沉之船隻仍完成本回合開火與白刃）。"""
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return None
        cfg = self._config
        hull_cfg: HullRepairConfig | None = world.hull_repair_manager.config if world.hull_repair_manager is not None else None
        fleet: Fleet = world.fleet_registry.get_fleet(b.merchant_fleet_id)

        # 若玩家／AI 請求破財議和，立即結算
        if b.pending_ransom:
            return self._resolve_ransom(b, world, fleet, current_tick)

        # AI 散商遇襲自動理性處理（若無重炮護航，且面對接舷或受損風險則選擇破財止損）
        pd = getattr(world, "pirate_director", None)
        if (
            b.auto_delegate
            and b.merchant_owner_type == AccountType.TRADER.value
            and pd is not None
            and pd.config.ai_merchant_auto_ransom_enabled
        ):
            m_act = self._active_list(b.merchant_ships)
            p_act = self._active_list(b.pirate_ships)
            m_cannons = sum(s.ship_type.cannons for s in m_act)
            p_cannons = sum(s.ship_type.cannons for s in p_act)
            m_det = sum(s.ship_type.deterrence_rating for s in m_act)
            p_det = sum(s.ship_type.deterrence_rating for s in p_act)
            low_hull = any(
                Fraction(s.hull_raw, max(1, s.max_hull_raw)) <= cfg.ai_ransom_hull_ratio
                for s in m_act
            )
            low_crew = any(
                Fraction(s.crew, max(1, s.start_crew)) <= cfg.ai_ransom_crew_ratio
                for s in m_act
            )
            min_dist = min(
                (abs(m.x - p.x) for m in m_act for p in p_act),
                default=Fraction(999, 1),
            )
            p_hull_now = sum(max(0, s.hull_raw) for s in p_act)
            p_hull_max = sum(max(1, s.max_hull_raw) for s in p_act)
            pirate_still_healthy = Fraction(p_hull_now, max(1, p_hull_max)) > cfg.ai_ransom_hull_ratio
            is_pinned = any(bool(s.pinned_by_ids) for s in m_act)
            close_threat = (
                min_dist <= Fraction(cfg.boarding_range + cfg.ai_ransom_unarmed_boarding_margin, 1)
                and (
                    m_cannons == 0
                    or (
                        b.merchant_armory_pts == 0
                        and b.pirate_armory_pts > 0
                        and pirate_still_healthy
                    )
                )
            )
            if (
                low_hull
                or low_crew
                or is_pinned
                or close_threat
                or (
                    p_det > m_det
                    and p_cannons > m_cannons
                    and b.rounds_elapsed >= 3
                    and min_dist <= Fraction(cfg.mid_cannon_range, 1)
                )
            ):
                # 讓海商嘗試撤退或直接破財止損避免長年運輸崩潰
                return self._resolve_ransom(b, world, fleet, current_tick)

        b.rounds_elapsed += 1
        m_alive = self._active_list(b.merchant_ships)
        p_alive = self._active_list(b.pirate_ships)
        if not m_alive or not p_alive:
            return self._finalize_battle(b, world, fleet, current_tick)

        # 清理已離場船隻的纏鬥參照
        alive_ids = {s.ship_id for s in m_alive} | {s.ship_id for s in p_alive}
        for s in m_alive + p_alive:
            s.pinned_by_ids = {pid for pid in s.pinned_by_ids if pid in alive_ids}
            if s.pinned_target_id is not None and s.pinned_target_id not in alive_ids:
                s.pinned_target_id = None

        # ---------------- Phase A: 同步位移計算（方向：我方脫離 -100，敵方脫離 +100） ----------------
        new_x: dict[str, Fraction] = {}
        escaped_ids: set[str] = set()
        for actor in m_alive + p_alive:
            enemies = p_alive if actor.side == "player" else m_alive
            target = self._resolve_target(actor, enemies)
            dir_escape = Fraction(-1, 1) if actor.side == "player" else Fraction(1, 1)
            dir_enemy = -dir_escape if target is None else (Fraction(1, 1) if target.x > actor.x else (Fraction(-1, 1) if target.x < actor.x else -dir_escape))
            spd = self._ship_move_speed(actor, hull_cfg)
            dist = abs(target.x - actor.x) if target is not None else Fraction(999, 1)

            # 若已被敵方纏鬥（D <= boarding_range）
            if actor.pinned_by_ids:
                if actor.order is CombatOrder.RETREAT and target is not None:
                    # 脫鉤檢定（依航速與水手比決定）
                    t_spd = max(Fraction(1, 10), self._ship_move_speed(target, hull_cfg))
                    spd_bonus = _floor_frac_int((spd / t_spd - Fraction(1, 1)) * 30)
                    crew_ratio = Fraction(max(1, actor.crew), max(1, target.crew))
                    crew_bonus = _floor_frac_int((crew_ratio - Fraction(1, 1)) * 15)
                    chance = max(
                        cfg.disengage_min_chance_pct,
                        min(cfg.disengage_max_chance_pct, cfg.disengage_base_chance_pct + spd_bonus + crew_bonus),
                    )
                    if self._rng.next_pct() < chance:
                        for pid in list(actor.pinned_by_ids):
                            for e in enemies:
                                if e.ship_id == pid and e.pinned_target_id == actor.ship_id:
                                    e.pinned_target_id = None
                        actor.pinned_by_ids.clear()
                        nx = actor.x + dir_escape * spd
                        new_x[actor.ship_id] = nx
                        b.logs.append(f"第{b.rounds_elapsed}刻：{actor.ship_id}成功脫鉤後撤")
                        self._append_round_event(
                            b,
                            current_tick=current_tick,
                            kind="disengage",
                            actor=actor,
                            target=target,
                        )
                    else:
                        new_x[actor.ship_id] = actor.x
                else:
                    new_x[actor.ship_id] = actor.x
                continue

            if actor.order is CombatOrder.BOARD:
                if target is not None and dist <= Fraction(cfg.boarding_range, 1):
                    new_x[actor.ship_id] = actor.x
                else:
                    nx = actor.x + dir_enemy * spd
                    # 不越過目標以免反向閃過
                    if target is not None:
                        if dir_enemy > 0 and nx > target.x:
                            nx = target.x
                        elif dir_enemy < 0 and nx < target.x:
                            nx = target.x
                    new_x[actor.ship_id] = nx
            elif actor.order is CombatOrder.SKIRMISH:
                if actor.is_heavy_cannon:
                    r_min, r_max, trig = cfg.skirmish_heavy_min_range, cfg.skirmish_heavy_max_range, cfg.skirmish_retreat_trigger_heavy
                else:
                    r_min, r_max, trig = cfg.skirmish_light_min_range, cfg.skirmish_light_max_range, cfg.skirmish_retreat_trigger_light
                if actor.ship_type.cannons > 0:
                    ammo_spec_mv = cfg.ammo_specs[actor.ammo]
                    eff_range_mv = min(self._ship_weapon_range(actor), ammo_spec_mv.max_range)
                    r_max = min(r_max, max(cfg.boarding_range + SKIRMISH_BAND_PAD_BOARD_MAX, eff_range_mv - SKIRMISH_BAND_PAD_RANGE))
                    r_min = min(r_min, max(cfg.boarding_range + SKIRMISH_BAND_PAD_BOARD_MIN, r_max - SKIRMISH_BAND_WIDTH))
                    trig = min(trig, max(cfg.boarding_range, r_min - SKIRMISH_BAND_TRIG_PAD))
                if dist < Fraction(trig, 1):
                    new_x[actor.ship_id] = actor.x + dir_escape * (spd * cfg.skirmish_fallback_speed_mult)
                elif dist > Fraction(r_max, 1):
                    new_x[actor.ship_id] = actor.x + dir_enemy * spd
                elif dist < Fraction(r_min, 1):
                    new_x[actor.ship_id] = actor.x + dir_escape * (spd * cfg.skirmish_fallback_speed_mult)
                else:
                    new_x[actor.ship_id] = actor.x
            else:  # RETREAT
                new_x[actor.ship_id] = actor.x + dir_escape * spd

        for actor in m_alive + p_alive:
            nx = new_x[actor.ship_id]
            if actor.side == "player" and nx <= Fraction(cfg.axis_min, 1):
                actor.x = Fraction(cfg.axis_min, 1)
                escaped_ids.add(actor.ship_id)
            elif actor.side == "pirate" and nx >= Fraction(cfg.axis_max, 1):
                actor.x = Fraction(cfg.axis_max, 1)
                escaped_ids.add(actor.ship_id)
            else:
                actor.x = _clamp_frac(nx, Fraction(cfg.axis_min, 1), Fraction(cfg.axis_max, 1))

        # 護航攔截牽制更新（D <= boarding_range 的突進船纏住鎖定目標）
        for actor in m_alive + p_alive:
            if actor.ship_id in escaped_ids:
                continue
            enemies = [e for e in (p_alive if actor.side == "player" else m_alive) if e.ship_id not in escaped_ids]
            if actor.order is CombatOrder.BOARD and enemies:
                t = self._resolve_target(actor, enemies)
                if t is not None and abs(t.x - actor.x) <= Fraction(cfg.boarding_range, 1):
                    actor.pinned_target_id = t.ship_id
                    t.pinned_by_ids.add(actor.ship_id)

        # ---------------- Phase B: 同步火力與接舷結算（本回合離場前之所有存活船同時結算） ----------------
        hull_dmg: dict[str, int] = {s.ship_id: 0 for s in m_alive + p_alive}
        sail_dmg: dict[str, int] = {s.ship_id: 0 for s in m_alive + p_alive}
        crew_dmg: dict[str, int] = {s.ship_id: 0 for s in m_alive + p_alive}
        melee_deaths_m: int = 0
        melee_deaths_p: int = 0
        m_armory_spend: int = 0
        p_armory_spend: int = 0

        # 1) 火炮齊射（全速撤退期間不橫身開火）
        for actor in m_alive + p_alive:
            if actor.ship_id in escaped_ids:
                continue
            if actor.ship_type.cannons <= 0 or actor.order is CombatOrder.RETREAT:
                continue
            enemies = [e for e in (p_alive if actor.side == "player" else m_alive) if e.ship_id not in escaped_ids]
            if not enemies:
                continue
            target = self._resolve_target(actor, enemies)
            if target is None:
                continue
            dist = abs(target.x - actor.x)
            if actor.side == "pirate":
                if (
                    target.order is CombatOrder.RETREAT
                    and target.sail_hp > cfg.pirate_chain_shot_target_sail_threshold
                ):
                    actor.ammo = AmmoType.CHAIN
                elif (
                    dist <= Fraction(cfg.mid_cannon_range, 1)
                    and actor.ship_type.boarding_mult > Fraction(1, 1)
                    and Fraction(target.crew, max(1, target.start_crew)) > cfg.pirate_grape_shot_crew_ratio
                    and target.hull_raw > (target.max_hull_raw // 2)
                ):
                    actor.ammo = AmmoType.GRAPE
                else:
                    actor.ammo = AmmoType.SOLID
            ammo = actor.ammo
            ammo_spec = cfg.ammo_specs[ammo]
            eff_range = min(self._ship_weapon_range(actor), ammo_spec.max_range)
            if dist > Fraction(eff_range, 1):
                continue

            hit_pct = self._compute_hit_chance_pct(actor, target, dist, ammo, hull_cfg)
            if self._rng.next_pct() >= hit_pct:
                self._append_round_event(
                    b,
                    current_tick=current_tick,
                    kind="shot_miss",
                    actor=actor,
                    target=target,
                    ammo=ammo.value,
                )
                continue

            hp_mult = self._hull_firepower_mult(actor, hull_cfg)
            min_c = max(1, actor.ship_type.min_crew)
            crew_op_mult = min(Fraction(1, 1), Fraction(max(0, actor.crew), min_c))
            order_mult = cfg.skirmish_broadside_damage_mult if actor.order is CombatOrder.SKIRMISH else Fraction(1, 1)
            scale_mult = hp_mult * crew_op_mult * order_mult
            cannons_f = Fraction(actor.ship_type.cannons, 1)

            h_d = _ceil_frac_int(cannons_f * cfg.base_hull_damage_per_cannon * ammo_spec.hull_mult * scale_mult * target.hull_scale)
            s_d = _ceil_frac_int(cannons_f * cfg.base_sail_damage_per_cannon * ammo_spec.sail_mult * scale_mult)
            c_raw = cannons_f * cfg.base_crew_shrapnel_per_cannon * ammo_spec.crew_mult * scale_mult
            if target.ship_type.anti_boarding:
                c_raw *= cfg.anti_boarding_shrapnel_mult
            c_d = _floor_frac_int(c_raw)
            if c_raw > 0 and c_d == 0 and ammo is AmmoType.GRAPE:
                c_d = 1

            hull_dmg[target.ship_id] += h_d
            sail_dmg[target.ship_id] += s_d
            crew_dmg[target.ship_id] += c_d
            self._append_round_event(
                b,
                current_tick=current_tick,
                kind="shot_hit",
                actor=actor,
                target=target,
                ammo=ammo.value,
                hull_d=h_d,
                sail_d=s_d,
                crew_d=c_d,
            )

        # 2) 接舷白刃（D <= boarding_range，依軍械點計算持械/無械與軍械消耗）
        for actor in m_alive + p_alive:
            if actor.ship_id in escaped_ids:
                continue
            enemies = [e for e in (p_alive if actor.side == "player" else m_alive) if e.ship_id not in escaped_ids]
            close_enemies = [e for e in enemies if abs(e.x - actor.x) <= Fraction(cfg.boarding_range, 1)]
            if not close_enemies:
                continue
            target = min(close_enemies, key=lambda e: (abs(e.x - actor.x), e.ship_id))
            pool_pts = b.merchant_armory_pts if actor.side == "player" else b.pirate_armory_pts
            c_armed, c_unarmed = self._calc_armed_counts(actor.crew, pool_pts)
            # 本 tick 接舷耗械（12 * C_armed）
            tick_arm_cost = c_armed * cfg.armory_cost_per_armed_tick
            if actor.side == "player":
                m_armory_spend += tick_arm_cost
            else:
                p_armory_spend += tick_arm_cost

            power = (
                Fraction(c_armed, 1) + Fraction(c_unarmed, 1) * cfg.unarmed_boarding_power_mult
            ) * actor.ship_type.boarding_mult
            raw_loss = power * cfg.boarding_base_casualty_rate
            if target.ship_type.anti_boarding:
                raw_loss *= cfg.anti_boarding_melee_mult
            # 無械承受傷亡放大 1.50
            t_pool = b.merchant_armory_pts if target.side == "player" else b.pirate_armory_pts
            t_armed, t_unarmed = self._calc_armed_counts(target.crew, t_pool)
            if t_armed == 0 and t_unarmed > 0:
                raw_loss *= cfg.unarmed_casualty_mult
            m_loss = _ceil_frac_int(raw_loss) if raw_loss > 0 else 0
            crew_dmg[target.ship_id] += m_loss
            if target.side == "player":
                melee_deaths_m += min(m_loss, t_armed)
            else:
                melee_deaths_p += min(m_loss, t_armed)
            if m_loss > 0:
                self._append_round_event(
                    b,
                    current_tick=current_tick,
                    kind="melee",
                    actor=actor,
                    target=target,
                    crew_d=m_loss,
                )

        # ---------------- Phase C: 統一套用本回合結果（零先手偏袒） ----------------
        m_armory_spend += melee_deaths_m * cfg.armory_cost_per_armed_death
        p_armory_spend += melee_deaths_p * cfg.armory_cost_per_armed_death
        b.merchant_armory_pts = max(0, b.merchant_armory_pts - m_armory_spend)
        b.pirate_armory_pts = max(0, b.pirate_armory_pts - p_armory_spend)

        for s in m_alive + p_alive:
            if s.ship_id in escaped_ids:
                s.status = CombatShipStatus.ESCAPED_STANDBY
                s.pinned_by_ids.clear()
                s.pinned_target_id = None
                continue
            s.hull_raw = max(0, s.hull_raw - hull_dmg[s.ship_id])
            s.sail_hp = max(0, s.sail_hp - sail_dmg[s.ship_id])
            dead = min(s.crew, crew_dmg[s.ship_id])
            s.crew -= dead
            if s.hull_raw <= 0:
                s.status = CombatShipStatus.SUNK
                s.crew = 0
                s.pinned_by_ids.clear()
                s.pinned_target_id = None
                b.logs.append(f"第{b.rounds_elapsed}刻：{s.ship_id}船體毀損沉沒")
                self._append_round_event(
                    b,
                    current_tick=current_tick,
                    kind="sunk",
                    actor=s,
                    target=s,
                    hull_d=hull_dmg[s.ship_id],
                    sail_d=sail_dmg[s.ship_id],
                    crew_d=dead,
                )
            elif s.side == "pirate" and s.crew <= max(0, _floor_frac_int(Fraction(s.start_crew, 1) * cfg.surrender_crew_ratio)):
                # 投降潰散（僅海寇船觸發投降，若為船體 > 0 之可生擒海寇艦）
                s.status = CombatShipStatus.SURRENDERED
                s.pinned_by_ids.clear()
                s.pinned_target_id = None
                b.logs.append(f"第{b.rounds_elapsed}刻：{s.ship_id}水手潰散掛旗投降")
                self._append_round_event(
                    b,
                    current_tick=current_tick,
                    kind="surrender",
                    actor=s,
                    target=s,
                    crew_d=dead,
                )
            elif s.side == "player" and s.crew <= 0:
                s.status = CombatShipStatus.SUNK
                s.crew = 0
                s.pinned_by_ids.clear()
                s.pinned_target_id = None
                b.logs.append(f"第{b.rounds_elapsed}刻：{s.ship_id}全員陣亡失控沉沒")
                self._append_round_event(
                    b,
                    current_tick=current_tick,
                    kind="sunk",
                    actor=s,
                    target=s,
                    hull_d=hull_dmg[s.ship_id],
                    sail_d=sail_dmg[s.ship_id],
                    crew_d=dead,
                )

        # 檢查戰鬥是否結束或超時安全脫離
        m_now = self._active_list(b.merchant_ships)
        p_now = self._active_list(b.pirate_ships)
        if not m_now or not p_now or b.rounds_elapsed >= cfg.max_battle_ticks:
            return self._finalize_battle(b, world, fleet, current_tick)
        return None

    def _deduct_cargo_share(
        self,
        fleet: Fleet,
        share: Fraction,
        world: Any,
        battle_id: str,
        reason: str,
    ) -> tuple[dict[str, int], int]:
        lost_by_good: dict[str, int] = {}
        lost_ex_tax_cost_raw = 0
        if share <= 0:
            return lost_by_good, 0
        for gid in list(fleet.cargo_hold.list_active_goods()):
            cur_raw = fleet.cargo_hold.quantity_of(gid).raw
            if cur_raw <= 0:
                continue
            take_raw = min(cur_raw, _floor_frac_int(Fraction(cur_raw, 1) * share))
            if take_raw <= 0:
                continue
            q_take = Quantity(raw=take_raw, scale=self._qty_scale)
            _, ex_cost_raw = fleet.cargo_hold.withdraw_with_ex_tax(gid, q_take)
            lost_by_good[gid] = lost_by_good.get(gid, 0) + take_raw
            lost_ex_tax_cost_raw += ex_cost_raw
            self._pending_combat_lost_goods_raw[gid] = (
                self._pending_combat_lost_goods_raw.get(gid, 0) + take_raw
            )
            self._total_cargo_lost_raw_by_good[gid] = (
                self._total_cargo_lost_raw_by_good.get(gid, 0) + take_raw
            )
        if lost_ex_tax_cost_raw > 0 and world.accounting_engine is not None:
            world.accounting_engine.record_combat_cargo_loss(
                owner_account=fleet.owner_account,
                fleet_id=fleet.fleet_id,
                lost_ex_tax_cost_raw=lost_ex_tax_cost_raw,
            )
        return lost_by_good, lost_ex_tax_cost_raw

    def _resolve_ransom(
        self, b: BattleState, world: Any, fleet: Fleet, current_tick: int
    ) -> BattleReportRecord:
        cfg = self._config
        m_sunk = [s for s in b.merchant_ships if s.status is CombatShipStatus.SUNK]
        # 獻出先前已沉船艙容 + 仍在場未脫離船隻所分攤之艙容比例 × ransom_cargo_share（0.40）
        total_cap = sum((s.cargo_capacity for s in b.merchant_ships), Fraction(0))
        sunk_cap = sum((s.cargo_capacity for s in m_sunk), Fraction(0))
        active_cap = sum(
            (s.cargo_capacity for s in b.merchant_ships if s.status is CombatShipStatus.ACTIVE_COMBAT),
            Fraction(0),
        )
        if total_cap > 0:
            cargo_share = min(
                Fraction(1, 1),
                (sunk_cap + cfg.ransom_cargo_share * active_cap) / total_cap,
            )
        else:
            cargo_share = cfg.ransom_cargo_share
        lost_by_good, lost_cost_raw = self._deduct_cargo_share(
            fleet, cargo_share, world, b.battle_id, "ransom"
        )
        # 買路銀（絕不扣成負現金）
        raw_est = _floor_frac_int(Fraction(lost_cost_raw, 1) * cfg.ransom_cash_ratio_of_cargo_value)
        min_r = _money_raw_floor(cfg.ransom_cash_min_taels, self._money_scale)
        max_r = _money_raw_floor(cfg.ransom_cash_max_taels, self._money_scale)
        want_cash = max(min_r, min(max_r, raw_est))
        avail_cash = max(0, world.ledger.balance_of(fleet.owner_account).raw)
        paid_cash = min(avail_cash, want_cash)
        if paid_cash > 0:
            day_index = world.current_day + 1
            world.ledger.transfer(
                round_index=day_index,
                spec=TransferSpec(
                    category=MoneyFlowCategory.PIRATE_RANSOM,
                    from_account=fleet.owner_account,
                    to_account=MARS_POOL_ACCOUNT,
                    amount=Money(raw=paid_cash, scale=self._money_scale),
                    nature=ExpenseNature.ACTIVE,
                    memo=f"pirate_ransom:{b.battle_id}",
                ),
            )
            if world.accounting_engine is not None:
                world.accounting_engine.record_pirate_ransom(
                    owner_account=fleet.owner_account,
                    fleet_id=fleet.fleet_id,
                    ransom_cash_raw=paid_cash,
                )

        # 同步回寫船體與傷亡（船帆自動重置 100）
        m_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.merchant_ships)
        p_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.pirate_ships)
        armory_spent = max(0, fleet.armory_pts - b.merchant_armory_pts)
        fleet.set_armory_pts(b.merchant_armory_pts)
        world.fleet_registry.release_ship_ids(s.ship_id for s in m_sunk)
        updated_ships = []
        for s in b.merchant_ships:
            if s.status is not CombatShipStatus.SUNK:
                updated_ships.append(
                    Ship(
                        ship_id=s.ship_id,
                        ship_type=s.ship_type,
                        crew_count=max(0, s.crew),
                        hull_scale=s.hull_scale,
                        current_hull_raw=max(1, s.hull_raw),
                    )
                )
        if updated_ships:
            fleet.replace_ships(tuple(updated_ships))
        fleet.set_active_battle_id(None)
        fleet.set_pirate_immunity_until_tick(current_tick + cfg.post_battle_immunity_ticks)

        # 通知海寇冷卻（但不銷毀海寇）
        pd = getattr(world, "pirate_director", None)
        if pd is not None:
            pd.on_battle_finished(b.pirate_band_id, defeated=False, current_tick=current_tick)

        b.resolved = True
        b.outcome = "ransomed"
        self._active_battles.pop(b.battle_id, None)
        self._total_battles_resolved += 1
        self._total_crew_combat_lost += m_crew_lost
        self._total_merchant_ships_sunk += len(m_sunk)
        self._total_ransom_cash_raw += paid_cash
        self._total_battles_by_outcome["ransomed"] = self._total_battles_by_outcome.get("ransomed", 0) + 1
        rep = BattleReportRecord(
            battle_id=b.battle_id,
            started_tick=b.started_tick,
            ended_tick=current_tick,
            rounds_elapsed=b.rounds_elapsed,
            location_label=b.location_label,
            merchant_fleet_id=b.merchant_fleet_id,
            merchant_owner_type=b.merchant_owner_type,
            merchant_owner_id=b.merchant_owner_id,
            pirate_band_id=b.pirate_band_id,
            pirate_name_zh=b.pirate_name_zh,
            circle_gov_id=b.circle_gov_id,
            outcome="ransomed",
            merchant_ships_sunk=tuple(s.ship_id for s in m_sunk),
            pirate_ships_sunk=(),
            pirate_ships_captured=(),
            pirate_ships_scuttled=(),
            merchant_crew_lost=m_crew_lost,
            pirate_crew_lost=p_crew_lost,
            captured_crew_joined=0,
            bounty_paid_raw=0,
            ransom_cash_raw=paid_cash,
            cargo_lost_raw_by_good=lost_by_good,
            cargo_lost_cost_raw=lost_cost_raw,
            armory_spent_pts=armory_spent,
            standing_points_awarded=0,
            summary_lines=(
                f"於{b.location_label}向{b.pirate_name_zh}破財議和，獲 {cfg.post_battle_immunity_ticks} 時免再劫護航。",
                *tuple(b.logs[-4:]),
            ),
        )
        self._append_report(rep)
        return rep

    def _pay_gov_bounty(
        self,
        world: Any,
        fleet: Fleet,
        circle_gov_id: str,
        want_raw: int,
        battle_id: str,
    ) -> int:
        if want_raw <= 0:
            return 0
        gov_acct = AccountId(AccountType.GOV, circle_gov_id)
        try:
            avail_raw = world.ledger.balance_of(gov_acct).raw
        except Exception:
            return 0
        pay_raw = min(max(0, avail_raw), want_raw)
        if pay_raw <= 0:
            return 0
        day_index = world.current_day + 1
        world.ledger.transfer(
            round_index=day_index,
            spec=TransferSpec(
                category=MoneyFlowCategory.NAVAL_BOUNTY,
                from_account=gov_acct,
                to_account=fleet.owner_account,
                amount=Money(raw=pay_raw, scale=self._money_scale),
                nature=ExpenseNature.ACTIVE,
                memo=f"naval_bounty:{battle_id}",
            ),
        )
        if world.accounting_engine is not None:
            world.accounting_engine.record_naval_bounty(
                gov_account=gov_acct,
                recipient_account=fleet.owner_account,
                fleet_id=fleet.fleet_id,
                amount_raw=pay_raw,
            )
        return pay_raw

    def _finalize_battle(
        self, b: BattleState, world: Any, fleet: Fleet, current_tick: int
    ) -> BattleReportRecord:
        cfg = self._config
        m_sunk = [s for s in b.merchant_ships if s.status is CombatShipStatus.SUNK]
        m_surv = [s for s in b.merchant_ships if s.status is not CombatShipStatus.SUNK]
        p_sunk = [s for s in b.pirate_ships if s.status is CombatShipStatus.SUNK]
        p_surr = [s for s in b.pirate_ships if s.status is CombatShipStatus.SURRENDERED]
        p_alive = [s for s in b.pirate_ships if s.status is CombatShipStatus.ACTIVE_COMBAT]
        pirate_defeated = (len(p_alive) == 0)

        m_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.merchant_ships)
        p_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.pirate_ships)
        armory_spent = max(0, fleet.armory_pts - b.merchant_armory_pts)
        fleet.set_armory_pts(b.merchant_armory_pts)

        # 按沉沒商船佔原全隊艙容比例核銷隨船貨物（全滅時確保 100% 清空殘貨）
        if not m_surv:
            sunk_share = Fraction(1, 1)
        else:
            total_cap = sum((s.cargo_capacity for s in b.merchant_ships), Fraction(0))
            sunk_cap = sum((s.cargo_capacity for s in m_sunk), Fraction(0))
            sunk_share = (sunk_cap / total_cap) if (total_cap > 0 and sunk_cap > 0) else Fraction(0)
        lost_by_good, lost_cost_raw = self._deduct_cargo_share(
            fleet, sunk_share, world, b.battle_id, "sunk"
        )

        # 生擒可捕獲海寇船（lancaran / sekibune）且我方存活艦數 < 8 上限
        captured_ids: list[str] = []
        scuttled_ids: list[str] = []
        captured_crew_joined = 0
        new_fleet_ships: list[Ship] = [
            Ship(
                ship_id=s.ship_id,
                ship_type=s.ship_type,
                crew_count=max(0, s.crew),
                hull_scale=s.hull_scale,
                current_hull_raw=max(1, s.hull_raw),
            )
            for s in m_surv
        ]
        # 釋放沉船 ID
        world.fleet_registry.release_ship_ids(s.ship_id for s in m_sunk)

        scuttle_count = 0
        if pirate_defeated and new_fleet_ships:
            for ps in p_surr:
                if ps.ship_type.capturable and len(new_fleet_ships) < cfg.max_ships_per_fleet:
                    self._capture_seq += 1
                    cap_sid = f"cap_{ps.ship_type_id}_{self._capture_seq:04d}"
                    join_crew = max(0, ps.crew)
                    cap_ship = Ship(
                        ship_id=cap_sid,
                        ship_type=ps.ship_type,
                        crew_count=join_crew,
                        hull_scale=ps.hull_scale,
                        current_hull_raw=max(1, ps.hull_raw),
                    )
                    new_fleet_ships.append(cap_ship)
                    captured_ids.append(cap_sid)
                    captured_crew_joined += join_crew
                else:
                    scuttled_ids.append(ps.ship_id)
                    scuttle_count += 1
        elif pirate_defeated:
            scuttled_ids.extend(ps.ship_id for ps in p_surr)
            scuttle_count = len(p_surr)

        # 決定勝負結果
        if not new_fleet_ships:
            outcome = "defeat"
            # 若全滅則移除船隊並結清會計桶
            if world.maritime_network is not None:
                world.maritime_network.register_fleet_bucket(fleet.fleet_id, 0)
            if world.accounting_engine is not None:
                world.accounting_engine.retire_fleet_bucket(
                    owner_account=fleet.owner_account, fleet_id=fleet.fleet_id
                )
            world.fleet_registry.remove_fleet(fleet.fleet_id)
        else:
            # 更新船隊存活與生擒艦隻（保留原船隊不拆隊，戰術 sail_hp 自動重置 100）
            fleet.replace_ships(tuple(new_fleet_ships))
            for cid in captured_ids:
                world.fleet_registry.reserve_ship_id(cid)
            fleet.set_active_battle_id(None)
            fleet.set_pirate_immunity_until_tick(current_tick + cfg.post_battle_immunity_ticks)
            if pirate_defeated:
                outcome = "victory"
            elif m_sunk:
                outcome = "breakout"
            else:
                outcome = "disengaged"

        # 剿匪賞銀（所屬通商圈 GOV 零印鈔實支）＋ 通商聲望
        bounty_paid_raw = 0
        standing_pts = 0
        if pirate_defeated and new_fleet_ships:
            defeated_cnt = len(p_sunk) + len(p_surr)
            want_bounty = _money_raw_floor(
                cfg.bounty_per_pirate_ship_taels * defeated_cnt
                + cfg.scuttle_prize_per_ship_taels * scuttle_count,
                self._money_scale,
            )
            bounty_paid_raw = self._pay_gov_bounty(
                world, fleet, b.circle_gov_id, want_bounty, b.battle_id
            )
            standing_pts = cfg.bounty_standing_points_per_ship * defeated_cnt
            pg = getattr(world, "polity_governance", None)
            if pg is not None and pg.enabled and standing_pts > 0:
                # 挑選同商圈任一港口登記聲望貢獻
                for cid_c in sorted(world.list_city_ids()):
                    if pg.circle_of_city(cid_c) == b.circle_gov_id:
                        raw_contrib = standing_pts * pg.divisor_raw
                        pg.record_contribution(
                            cid_c,
                            fleet.owner_account,
                            raw_contrib,
                            "buy_order_official_emergency",
                        )
                        break

        pd = getattr(world, "pirate_director", None)
        if pd is not None:
            pd.on_battle_finished(
                b.pirate_band_id, defeated=pirate_defeated, current_tick=current_tick
            )

        b.resolved = True
        b.outcome = outcome
        self._active_battles.pop(b.battle_id, None)
        self._total_battles_resolved += 1
        self._total_crew_combat_lost += m_crew_lost
        self._total_crew_captured_joined += captured_crew_joined
        self._total_merchant_ships_sunk += len(m_sunk)
        if pirate_defeated:
            self._total_pirate_ships_defeated += len(p_sunk) + len(p_surr)
        self._total_pirate_ships_captured += len(captured_ids)
        self._total_bounty_paid_raw += bounty_paid_raw
        self._total_battles_by_outcome[outcome] = self._total_battles_by_outcome.get(outcome, 0) + 1

        outcome_zh = {
            "victory": "大捷擊潰海寇",
            "breakout": "斷後突圍逃離",
            "defeat": "全隊覆沒",
            "disengaged": "脫離戰場",
        }.get(outcome, outcome)
        rep = BattleReportRecord(
            battle_id=b.battle_id,
            started_tick=b.started_tick,
            ended_tick=current_tick,
            rounds_elapsed=b.rounds_elapsed,
            location_label=b.location_label,
            merchant_fleet_id=b.merchant_fleet_id,
            merchant_owner_type=b.merchant_owner_type,
            merchant_owner_id=b.merchant_owner_id,
            pirate_band_id=b.pirate_band_id,
            pirate_name_zh=b.pirate_name_zh,
            circle_gov_id=b.circle_gov_id,
            outcome=outcome,
            merchant_ships_sunk=tuple(s.ship_id for s in m_sunk),
            pirate_ships_sunk=tuple(s.ship_id for s in p_sunk),
            pirate_ships_captured=tuple(captured_ids),
            pirate_ships_scuttled=tuple(scuttled_ids),
            merchant_crew_lost=m_crew_lost,
            pirate_crew_lost=p_crew_lost,
            captured_crew_joined=captured_crew_joined,
            bounty_paid_raw=bounty_paid_raw,
            ransom_cash_raw=0,
            cargo_lost_raw_by_good=lost_by_good,
            cargo_lost_cost_raw=lost_cost_raw,
            armory_spent_pts=armory_spent,
            standing_points_awarded=standing_pts,
            summary_lines=(
                f"於{b.location_label}與{b.pirate_name_zh}交戰 {b.rounds_elapsed} 刻，結果：{outcome_zh}。",
                *tuple(b.logs[-5:]),
            ),
        )
        self._append_report(rep)
        return rep

    def _append_report(self, rep: BattleReportRecord) -> None:
        self._battle_reports.append(rep)
        while len(self._battle_reports) > self._config.max_battle_reports_kept:
            self._battle_reports.pop(0)

    def telemetry(self) -> dict[str, Any]:
        return {
            "active_battles_count": len(self._active_battles),
            "total_battles_started": self._total_battles_started,
            "total_battles_resolved": self._total_battles_resolved,
            "total_battles_by_outcome": dict(self._total_battles_by_outcome),
            "total_crew_combat_lost": self._total_crew_combat_lost,
            "total_crew_captured_joined": self._total_crew_captured_joined,
            "total_merchant_ships_sunk": self._total_merchant_ships_sunk,
            "total_pirate_ships_defeated": self._total_pirate_ships_defeated,
            "total_pirate_ships_captured": self._total_pirate_ships_captured,
            "total_bounty_paid_raw": self._total_bounty_paid_raw,
            "total_ransom_cash_raw": self._total_ransom_cash_raw,
            "total_cargo_lost_raw_by_good": dict(self._total_cargo_lost_raw_by_good),
            "reports_stored": len(self._battle_reports),
        }

    def _ser_ship_state(self, s: CombatShipState) -> dict[str, Any]:
        return {
            "ship_id": s.ship_id,
            "ship_type_id": s.ship_type_id,
            "side": s.side,
            "x_num": s.x.numerator,
            "x_den": s.x.denominator,
            "hull_raw": s.hull_raw,
            "max_hull_raw": s.max_hull_raw,
            "hull_scale": s.hull_scale,
            "sail_hp": s.sail_hp,
            "crew": s.crew,
            "start_crew": s.start_crew,
            "status": s.status.value,
            "order": s.order.value,
            "ammo": s.ammo.value,
            "pinned_target_id": s.pinned_target_id,
            "pinned_by_ids": sorted(s.pinned_by_ids),
            "cap_num": s.cargo_capacity.numerator,
            "cap_den": s.cargo_capacity.denominator,
            "is_heavy_cannon": s.is_heavy_cannon,
            "manual_target_id": s.manual_target_id,
            "targetable": s.targetable,
            "captain_combat_stat": s.captain_combat_stat,
        }

    def _deser_ship_state(self, d: Mapping[str, Any]) -> CombatShipState:
        tid = str(d["ship_type_id"])
        spec = self._ship_types[tid]
        return CombatShipState(
            ship_id=str(d["ship_id"]),
            ship_type_id=tid,
            ship_type=spec,
            side=str(d["side"]),
            x=Fraction(int(d["x_num"]), int(d["x_den"])),
            hull_raw=int(d["hull_raw"]),
            max_hull_raw=int(d["max_hull_raw"]),
            hull_scale=int(d["hull_scale"]),
            sail_hp=int(d["sail_hp"]),
            crew=int(d["crew"]),
            start_crew=int(d["start_crew"]),
            status=CombatShipStatus(str(d["status"])),
            order=CombatOrder(str(d["order"])),
            ammo=AmmoType(str(d["ammo"])),
            pinned_target_id=d.get("pinned_target_id"),
            pinned_by_ids=set(str(x) for x in d.get("pinned_by_ids", [])),
            cargo_capacity=Fraction(int(d["cap_num"]), int(d["cap_den"])),
            is_heavy_cannon=bool(d.get("is_heavy_cannon", self._is_heavy_ship_type(spec))),
            manual_target_id=str(d.get("manual_target_id", "")),
            targetable=bool(d.get("targetable", True)),
            captain_combat_stat=int(d.get("captain_combat_stat", 0)),
        )

    def export_save_state(self) -> dict[str, Any]:
        return {
            "enabled": self._config.enabled,
            "rng_state": self._rng.state,
            "battle_seq": self._battle_seq,
            "capture_seq": self._capture_seq,
            "active_battles": {
                bid: {
                    "battle_id": b.battle_id,
                    "started_tick": b.started_tick,
                    "location_label": b.location_label,
                    "bucket_id": b.bucket_id,
                    "circle_gov_id": b.circle_gov_id,
                    "merchant_fleet_id": b.merchant_fleet_id,
                    "pirate_band_id": b.pirate_band_id,
                    "pirate_name_zh": b.pirate_name_zh,
                    "merchant_owner_type": b.merchant_owner_type,
                    "merchant_owner_id": b.merchant_owner_id,
                    "merchant_armory_pts": b.merchant_armory_pts,
                    "pirate_armory_pts": b.pirate_armory_pts,
                    "merchant_ships": [self._ser_ship_state(s) for s in b.merchant_ships],
                    "pirate_ships": [self._ser_ship_state(s) for s in b.pirate_ships],
                    "rounds_elapsed": b.rounds_elapsed,
                    "auto_delegate": b.auto_delegate,
                    "pending_ransom": b.pending_ransom,
                    "resolved": b.resolved,
                    "outcome": b.outcome,
                    "logs": list(b.logs),
                    "round_events": [dict(ev) for ev in b.round_events],
                }
                for bid, b in sorted(self._active_battles.items())
            },
            "battle_reports": [r.to_dict() for r in self._battle_reports],
            "pending_combat_lost_goods_raw": dict(self._pending_combat_lost_goods_raw),
            "total_battles_started": self._total_battles_started,
            "total_battles_resolved": self._total_battles_resolved,
            "total_crew_combat_lost": self._total_crew_combat_lost,
            "total_crew_captured_joined": self._total_crew_captured_joined,
            "total_merchant_ships_sunk": self._total_merchant_ships_sunk,
            "total_pirate_ships_defeated": self._total_pirate_ships_defeated,
            "total_pirate_ships_captured": self._total_pirate_ships_captured,
            "total_bounty_paid_raw": self._total_bounty_paid_raw,
            "total_ransom_cash_raw": self._total_ransom_cash_raw,
            "total_cargo_lost_raw_by_good": dict(self._total_cargo_lost_raw_by_good),
            "total_battles_by_outcome": dict(self._total_battles_by_outcome),
        }

    def restore_save_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        if "enabled" in state:
            object.__setattr__(self._config, "enabled", bool(state["enabled"]))
        self._rng.state = int(state.get("rng_state", self._rng.state)) & 0xFFFFFFFF
        self._battle_seq = int(state.get("battle_seq", 0))
        self._capture_seq = int(state.get("capture_seq", 0))
        self._active_battles.clear()
        for bid, bd in (state.get("active_battles") or {}).items():
            self._active_battles[str(bid)] = BattleState(
                battle_id=str(bd["battle_id"]),
                started_tick=int(bd["started_tick"]),
                location_label=str(bd["location_label"]),
                bucket_id=int(bd["bucket_id"]),
                circle_gov_id=str(bd["circle_gov_id"]),
                merchant_fleet_id=str(bd["merchant_fleet_id"]),
                pirate_band_id=str(bd["pirate_band_id"]),
                pirate_name_zh=str(bd["pirate_name_zh"]),
                merchant_owner_type=str(bd["merchant_owner_type"]),
                merchant_owner_id=str(bd["merchant_owner_id"]),
                merchant_armory_pts=int(bd["merchant_armory_pts"]),
                pirate_armory_pts=int(bd["pirate_armory_pts"]),
                merchant_ships=[self._deser_ship_state(x) for x in bd.get("merchant_ships", [])],
                pirate_ships=[self._deser_ship_state(x) for x in bd.get("pirate_ships", [])],
                rounds_elapsed=int(bd.get("rounds_elapsed", 0)),
                auto_delegate=bool(bd.get("auto_delegate", False)),
                pending_ransom=bool(bd.get("pending_ransom", False)),
                resolved=bool(bd.get("resolved", False)),
                outcome=str(bd.get("outcome", "")),
                logs=[str(x) for x in bd.get("logs", [])],
                round_events=[dict(ev) for ev in bd.get("round_events", [])],
            )
        self._battle_reports = [
            BattleReportRecord.from_dict(r) for r in (state.get("battle_reports") or [])
        ]
        self._pending_combat_lost_goods_raw = {
            str(k): int(v) for k, v in (state.get("pending_combat_lost_goods_raw") or {}).items()
        }
        self._total_battles_started = int(state.get("total_battles_started", 0))
        self._total_battles_resolved = int(state.get("total_battles_resolved", 0))
        self._total_crew_combat_lost = int(state.get("total_crew_combat_lost", 0))
        self._total_crew_captured_joined = int(state.get("total_crew_captured_joined", 0))
        self._total_merchant_ships_sunk = int(state.get("total_merchant_ships_sunk", 0))
        self._total_pirate_ships_defeated = int(state.get("total_pirate_ships_defeated", 0))
        self._total_pirate_ships_captured = int(state.get("total_pirate_ships_captured", 0))
        self._total_bounty_paid_raw = int(state.get("total_bounty_paid_raw", 0))
        self._total_ransom_cash_raw = int(state.get("total_ransom_cash_raw", 0))
        self._total_cargo_lost_raw_by_good = {
            str(k): int(v) for k, v in (state.get("total_cargo_lost_raw_by_good") or {}).items()
        }
        self._total_battles_by_outcome = {
            str(k): int(v) for k, v in (state.get("total_battles_by_outcome") or {}).items()
        }
