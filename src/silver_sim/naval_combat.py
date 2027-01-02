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
BPS_SCALE: int = 10000
MILLI_SCALE: int = 1000
PCT_SCALE: int = 100
DISENGAGE_SPEED_BONUS_BPS_MULT: int = 3000
DISENGAGE_CREW_BONUS_BPS_MULT: int = 1500
MOTIVE_RAIDER: str = "raider"
MOTIVE_CONVOY: str = "convoy"
RAIDER_STAGE1_INTERCEPT_DIST: int = 25  # G43-P8 海盜階段一截帆控距門檻（海丈）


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
    DERELICT = "derelict"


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
    boarding_range: int = 15
    open_dist_range_mult_bps: int = 12000
    raider_open_dist_range_mult_bps: int = 8500
    open_dist_unarmed_fallback: int = 40
    retreat_axis_pad: int = 120
    mid_cannon_range: int = 60
    long_cannon_range: int = 85
    heavy_cannon_ship_types: frozenset[str] = field(default_factory=frozenset)
    skirmish_heavy_min_range: int = 65
    skirmish_heavy_max_range: int = 80
    skirmish_light_min_range: int = 35
    skirmish_light_max_range: int = 55
    skirmish_retreat_trigger_heavy: int = 60
    skirmish_retreat_trigger_light: int = 25
    skirmish_fallback_speed_mult: Fraction = Fraction(7, 10)
    skirmish_broadside_damage_mult: Fraction = Fraction(23, 20)
    move_cells_to_axis_scale: Fraction = Fraction(13, 2)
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
    base_hull_damage_per_cannon: Fraction = Fraction(11, 10)
    base_sail_damage_per_cannon: Fraction = Fraction(9, 10)
    base_crew_shrapnel_per_cannon: Fraction = Fraction(1, 4)
    hull_yellow_firepower_mult: Fraction = Fraction(7, 10)
    hull_red_firepower_mult: Fraction = Fraction(2, 5)
    anti_boarding_shrapnel_mult: Fraction = Fraction(1, 2)
    anti_boarding_melee_mult: Fraction = Fraction(3, 20)
    unarmed_boarding_power_mult: Fraction = Fraction(7, 20)
    unarmed_casualty_mult: Fraction = Fraction(3, 2)
    boarding_base_casualty_rate: Fraction = Fraction(2, 25)
    first_round_boarding_defense_mult_bps: int = 7500
    ally_cover_fire_mult_bps: int = 7000
    disengage_base_bps: int = 4500
    disengage_retreat_bonus_bps: int = 1500
    disengage_min_bps: int = 2000
    disengage_max_bps: int = 9000
    disengage_fail_pity_threshold: int = 2
    disengage_fail_pity_bonus_bps: int = 2500
    disengage_reboard_immunity_ticks: int = 1
    disengage_base_chance_pct: int = 45
    disengage_min_chance_pct: int = 20
    disengage_max_chance_pct: int = 90
    armory_cost_per_armed_tick: int = 12
    armory_cost_per_armed_death: int = 50
    surrender_crew_ratio: Fraction = Fraction(1, 4)
    surrender_crew_low_pct: int = 25
    surrender_hull_pct: int = 50
    surrender_melee_disadvantage_bps: int = 5000
    raider_chain_sail_threshold_pct: int = 40
    raider_hold_solid_hull_pct: int = 45
    raider_boarding_power_ratio_bps: int = 10500
    raider_retreat_hull_pct: int = 25
    max_ships_per_fleet: int = 8
    ransom_cargo_share: Fraction = Fraction(2, 5)
    ransom_cash_ratio_of_cargo_value: Fraction = Fraction(1, 4)
    ransom_cash_min_taels: Fraction = Fraction(200, 1)
    ransom_cash_max_taels: Fraction = Fraction(5000, 1)
    post_battle_immunity_ticks: int = 48
    convoy_outgunned_retreat_enabled: bool = True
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
    melee_partner_id: str = ""
    melee_first_round_defender: bool = False
    disengage_fail_streak: int = 0
    reboard_immune_ticks: int = 0
    reboard_immune_enemy_id: str = ""
    crew_skill_disengage_bonus_bps: int = 0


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
    open_dist: int = 76
    axis_limit: int = 100
    attacker_motive: str = MOTIVE_RAIDER
    defender_motive: str = MOTIVE_CONVOY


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
    merchant_ships_rescued: tuple[str, ...] = ()
    merchant_ships_lost_derelict: tuple[str, ...] = ()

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
            "merchant_ships_rescued": list(self.merchant_ships_rescued),
            "merchant_ships_lost_derelict": list(self.merchant_ships_lost_derelict),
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
            merchant_ships_rescued=tuple(str(x) for x in d.get("merchant_ships_rescued", [])),
            merchant_ships_lost_derelict=tuple(str(x) for x in d.get("merchant_ships_lost_derelict", [])),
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

    def _ship_weapon_range_spec(self, spec: ShipTypeSpec) -> int:
        if spec.cannons <= 0:
            return 0
        if self._is_heavy_ship_type(spec):
            return self._config.long_cannon_range
        return self._config.mid_cannon_range

    def _compute_open_dist_and_axis(
        self,
        merchant_ships: list[Ship],
        pirate_ships: list[Ship],
        attacker_motive: str = "",
    ) -> tuple[int, int, int, int]:
        cfg = self._config
        max_range = 0
        for s in merchant_ships:
            r = self._ship_weapon_range_spec(s.ship_type)
            if r > max_range:
                max_range = r
        for s in pirate_ships:
            r = self._ship_weapon_range_spec(s.ship_type)
            if r > max_range:
                max_range = r
        if max_range <= 0:
            open_dist = cfg.open_dist_unarmed_fallback
        else:
            mult_bps = (
                cfg.raider_open_dist_range_mult_bps
                if attacker_motive == MOTIVE_RAIDER
                else cfg.open_dist_range_mult_bps
            )
            open_dist = (max_range * mult_bps + (BPS_SCALE // 2)) // BPS_SCALE
        axis_limit = open_dist // 2 + cfg.retreat_axis_pad
        def_x = -(open_dist // 2)
        atk_x = open_dist - (open_dist // 2)
        return open_dist, axis_limit, def_x, atk_x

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
        attacker_motive: str = MOTIVE_RAIDER,
        defender_motive: str = MOTIVE_CONVOY,
    ) -> BattleState:
        self._battle_seq += 1
        bid = f"battle_{current_tick}_{self._battle_seq:04d}"
        cfg = self._config
        open_dist, axis_limit, def_x, atk_x = self._compute_open_dist_and_axis(
            list(merchant_fleet.ships), pirate_ships, attacker_motive=attacker_motive
        )
        m_states: list[CombatShipState] = []
        for s in merchant_fleet.ships:
            m_states.append(
                CombatShipState(
                    ship_id=s.ship_id,
                    ship_type_id=s.ship_type.ship_type_id,
                    ship_type=s.ship_type,
                    side="player",
                    x=Fraction(def_x, 1),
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
            p_order = CombatOrder.BOARD if s.ship_type.boarding_mult >= Fraction(6, 5) or s.ship_type.cannons < 6 else CombatOrder.SKIRMISH
            p_states.append(
                CombatShipState(
                    ship_id=s.ship_id,
                    ship_type_id=s.ship_type.ship_type_id,
                    ship_type=s.ship_type,
                    side="pirate",
                    x=Fraction(atk_x, 1),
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
            logs=[f"於{location_label}遭遇{pirate_name_zh}（海距 {open_dist} 海丈）"],
            open_dist=open_dist,
            axis_limit=axis_limit,
            attacker_motive=attacker_motive,
            defender_motive=defender_motive,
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

    def _calc_boarding_power(self, ship: CombatShipState, pool_pts: int) -> Fraction:
        c_armed, c_unarmed = self._calc_armed_counts(ship.crew, pool_pts)
        return (
            Fraction(c_armed, 1) + Fraction(c_unarmed, 1) * self._config.unarmed_boarding_power_mult
        ) * ship.ship_type.boarding_mult

    def _calc_side_firepower(
        self, ships: list[CombatShipState], hull_cfg: HullRepairConfig | None
    ) -> Fraction:
        total = Fraction(0, 1)
        for s in ships:
            if s.status is not CombatShipStatus.ACTIVE_COMBAT or s.ship_type.cannons <= 0:
                continue
            hp_mult = self._hull_firepower_mult(s, hull_cfg)
            min_c = max(1, s.ship_type.min_crew)
            crew_op = min(Fraction(1, 1), Fraction(max(0, s.crew), min_c))
            total += Fraction(s.ship_type.cannons, 1) * hp_mult * crew_op
        return total

    def _is_reboard_immune_pair(self, a: CombatShipState, b: CombatShipState) -> bool:
        if a.reboard_immune_ticks > 0 and a.reboard_immune_enemy_id == b.ship_id:
            return True
        if b.reboard_immune_ticks > 0 and b.reboard_immune_enemy_id == a.ship_id:
            return True
        return False

    def _clear_melee_link(self, s: CombatShipState, all_ships_by_id: Mapping[str, CombatShipState]) -> None:
        pid = s.melee_partner_id
        if pid and pid in all_ships_by_id:
            partner = all_ships_by_id[pid]
            if partner.melee_partner_id == s.ship_id:
                partner.melee_partner_id = ""
                partner.melee_first_round_defender = False
                partner.pinned_target_id = None
                partner.pinned_by_ids.discard(s.ship_id)
        s.melee_partner_id = ""
        s.melee_first_round_defender = False
        s.pinned_target_id = None
        s.pinned_by_ids.clear()

    def _pick_unengaged_enemy(
        self, actor: CombatShipState, enemies: list[CombatShipState]
    ) -> CombatShipState | None:
        free = [
            e for e in enemies
            if not e.melee_partner_id and not self._is_reboard_immune_pair(actor, e)
        ]
        if not free:
            return None
        return min(free, key=lambda e: (abs(e.x - actor.x), e.ship_id))

    def _apply_motive_ai_for_ship(
        self,
        actor: CombatShipState,
        motive: str,
        enemies: list[CombatShipState],
        own_firepower: Fraction,
        enemy_firepower: Fraction,
        own_pool_pts: int,
        enemy_pool_pts: int,
        logs: list[str] | None = None,
    ) -> None:
        if not enemies:
            return
        cfg = self._config
        if motive == MOTIVE_CONVOY:
            if actor.ship_type.cannons <= 0:
                actor.order = CombatOrder.RETREAT
                return
            if (
                cfg.convoy_outgunned_retreat_enabled
                and actor.ship_type.ship_role != "warship"
                and own_firepower < enemy_firepower
            ):
                actor.order = CombatOrder.RETREAT
                return
            actor.order = CombatOrder.SKIRMISH
            # 優先對正在白刃纏鬥友軍的敵艦提供 70% 零誤傷掩護砲火
            if not actor.melee_partner_id:
                engaged_enemies = [e for e in enemies if e.melee_partner_id]
                if engaged_enemies:
                    cover_tgt = min(engaged_enemies, key=lambda e: (abs(e.x - actor.x), e.ship_id))
                    actor.manual_target_id = cover_tgt.ship_id
            return

        # 通用劫掠動機（raider：避免誤沉獵物、適時接舷、劣勢殘血逃生）
        if actor.hull_raw * PCT_SCALE < actor.max_hull_raw * cfg.raider_retreat_hull_pct and own_firepower < enemy_firepower:
            actor.order = CombatOrder.RETREAT
            return

        # 若已在 1v1 白刃纏鬥中，專注白刃目標
        if actor.melee_partner_id:
            target = next((e for e in enemies if e.ship_id == actor.melee_partner_id), None)
        else:
            target = self._pick_unengaged_enemy(actor, enemies)
            if target is None:
                # 所有敵艦均已被纏鬥：改以控距砲火掩護友軍（70% 零誤傷）
                target = min(enemies, key=lambda e: (abs(e.x - actor.x), e.ship_id))
                actor.manual_target_id = target.ship_id
                actor.order = CombatOrder.SKIRMISH
            else:
                actor.manual_target_id = target.ship_id
        if target is None:
            return

        prev_order = actor.order
        prev_ammo = actor.ammo
        my_pwr = self._calc_boarding_power(actor, own_pool_pts)
        t_pwr = self._calc_boarding_power(target, enemy_pool_pts)
        can_board_target = (
            not target.melee_partner_id
            and not self._is_reboard_immune_pair(actor, target)
        )
        boarding_adv = (
            t_pwr <= 0
            or (my_pwr * BPS_SCALE >= t_pwr * cfg.raider_boarding_power_ratio_bps)
        )
        target_unarmed = target.ship_type.cannons <= 0
        want_board = (
            target_unarmed
            or target.sail_hp <= 0
            or boarding_adv
        )
        t_sail_high = target.sail_hp * PCT_SCALE > cfg.sail_max_hp * cfg.raider_chain_sail_threshold_pct
        t_hull_low = target.hull_raw * PCT_SCALE <= target.max_hull_raw * cfg.raider_hold_solid_hull_pct
        dist = abs(target.x - actor.x)
        stage1_dist = Fraction(RAIDER_STAGE1_INTERCEPT_DIST, 1)

        if actor.melee_partner_id:
            actor.order = CombatOrder.BOARD if want_board else CombatOrder.SKIRMISH
            if t_hull_low:
                actor.ammo = AmmoType.CHAIN if t_sail_high else AmmoType.GRAPE
            elif t_sail_high:
                actor.ammo = AmmoType.CHAIN
            elif (
                dist <= Fraction(cfg.ammo_specs[AmmoType.GRAPE].max_range, 1)
                and actor.ship_type.boarding_mult > Fraction(1, 1)
                and target.crew > 0
            ):
                actor.ammo = AmmoType.GRAPE
            else:
                actor.ammo = AmmoType.SOLID
        elif (not target.melee_partner_id) and t_sail_high and dist > stage1_dist:
            # 階段一（斷帆攔截／控距消耗）：目標帆高且尚在 25 海丈外，強制鏈彈削帆；遇帶炮強敵改游鬥不盲衝
            if target_unarmed:
                actor.order = CombatOrder.BOARD if can_board_target else CombatOrder.SKIRMISH
            elif not boarding_adv:
                actor.order = CombatOrder.SKIRMISH
            else:
                actor.order = CombatOrder.BOARD if can_board_target else CombatOrder.SKIRMISH
            actor.ammo = AmmoType.CHAIN
        else:
            # 階段二（殘帆合圍接舷）：敵帆 <= 40% 或距離 <= 25 海丈
            if want_board and can_board_target:
                actor.order = CombatOrder.BOARD
            else:
                actor.order = CombatOrder.SKIRMISH
            if (
                (not t_sail_high)
                and dist <= Fraction(cfg.ammo_specs[AmmoType.GRAPE].max_range, 1)
                and target.crew > 0
            ):
                actor.ammo = AmmoType.GRAPE
            elif t_hull_low:
                actor.ammo = AmmoType.CHAIN if t_sail_high else AmmoType.GRAPE
            elif t_sail_high:
                actor.ammo = AmmoType.CHAIN
            else:
                actor.ammo = AmmoType.SOLID

        if logs is not None and not actor.melee_partner_id:
            if t_sail_high and dist > stage1_dist and actor.ammo is AmmoType.CHAIN and prev_ammo is not AmmoType.CHAIN:
                if actor.order is CombatOrder.SKIRMISH:
                    logs.append(f"{actor.ship_id} 控距游鬥，改以鏈彈削帆")
                else:
                    logs.append(f"{actor.ship_id} 改以鏈彈截帆追擊")
            elif actor.order is CombatOrder.BOARD and prev_order is not CombatOrder.BOARD and not t_sail_high:
                logs.append(f"{actor.ship_id} 見敵帆受創，發起接舷衝鋒")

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
        scale_div = max(Fraction(1, 1000), Fraction(cfg.move_cells_to_axis_scale))
        v_eff = self._ship_move_speed(target, hull_cfg) / scale_div
        if target.melee_partner_id or target.pinned_by_ids:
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

    def _compute_disengage_chance_bps(
        self,
        actor: CombatShipState,
        partner: CombatShipState,
        actor_spd: Fraction,
        hull_cfg: HullRepairConfig | None,
    ) -> int:
        cfg = self._config
        t_spd = max(Fraction(1, 10), self._ship_move_speed(partner, hull_cfg))
        spd_bonus = _floor_frac_int((actor_spd / t_spd - Fraction(1, 1)) * DISENGAGE_SPEED_BONUS_BPS_MULT)
        crew_ratio = Fraction(max(1, actor.crew), max(1, partner.crew))
        crew_bonus = _floor_frac_int((crew_ratio - Fraction(1, 1)) * DISENGAGE_CREW_BONUS_BPS_MULT)
        order_bonus = cfg.disengage_retreat_bonus_bps if actor.order is CombatOrder.RETREAT else 0
        pity_bonus = (
            cfg.disengage_fail_pity_bonus_bps
            if actor.disengage_fail_streak >= cfg.disengage_fail_pity_threshold
            else 0
        )
        # 預留未來「水手熟練度與船長技能」bps 掛鉤（預設 0）
        skill_bonus = actor.crew_skill_disengage_bonus_bps
        raw_bps = cfg.disengage_base_bps + order_bonus + spd_bonus + crew_bonus + skill_bonus + pity_bonus
        return max(cfg.disengage_min_bps, min(cfg.disengage_max_bps, raw_bps))

    def step_battle_round(
        self,
        battle_id: str,
        world: Any,
        current_tick: int,
    ) -> BattleReportRecord | None:
        """推進單場海戰 1 Tick（100% 雙邊同步回合、1v1 白刃鎖定、友軍 70% 掩護零誤傷、敵降白旗駐場、我方失控漂流）。"""
        b = self._active_battles.get(battle_id)
        if b is None or b.resolved:
            return None
        cfg = self._config
        hull_cfg: HullRepairConfig | None = world.hull_repair_manager.config if world.hull_repair_manager is not None else None
        fleet: Fleet = world.fleet_registry.get_fleet(b.merchant_fleet_id)

        if b.pending_ransom:
            return self._resolve_ransom(b, world, fleet, current_tick)

        # AI 散商遇襲自動理性處理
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
            is_pinned = any(bool(s.melee_partner_id or s.pinned_by_ids) for s in m_act)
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
                return self._resolve_ransom(b, world, fleet, current_tick)

        b.rounds_elapsed += 1
        m_alive = self._active_list(b.merchant_ships)
        p_alive = self._active_list(b.pirate_ships)
        if not m_alive or not p_alive:
            return self._finalize_battle(b, world, fleet, current_tick)

        all_alive = m_alive + p_alive
        alive_by_id = {s.ship_id: s for s in all_alive}
        alive_ids = set(alive_by_id.keys())
        axis_min_f = Fraction(-b.axis_limit, 1)
        axis_max_f = Fraction(b.axis_limit, 1)

        # 清理失效或單邊不對稱之 1v1 纏鬥參照
        for s in all_alive:
            if s.melee_partner_id:
                partner = alive_by_id.get(s.melee_partner_id)
                if partner is None or partner.melee_partner_id != s.ship_id:
                    self._clear_melee_link(s, alive_by_id)
            s.pinned_by_ids = {pid for pid in s.pinned_by_ids if pid in alive_ids}
            if s.pinned_target_id is not None and s.pinned_target_id not in alive_ids:
                s.pinned_target_id = None

        # ---------------- Phase A0: 動機導向 AI 決策 ----------------
        m_fire = self._calc_side_firepower(m_alive, hull_cfg)
        p_fire = self._calc_side_firepower(p_alive, hull_cfg)
        if b.auto_delegate:
            for ms in m_alive:
                self._apply_motive_ai_for_ship(
                    ms, b.defender_motive, p_alive, m_fire, p_fire, b.merchant_armory_pts, b.pirate_armory_pts, b.logs
                )
        for ps in p_alive:
            self._apply_motive_ai_for_ship(
                ps, b.attacker_motive, m_alive, p_fire, m_fire, b.pirate_armory_pts, b.merchant_armory_pts, b.logs
            )

        # ---------------- Phase A: 同步位移與脫鉤檢定 ----------------
        new_x: dict[str, Fraction] = {}
        escaped_ids: set[str] = set()
        newly_immune_ids: set[str] = set()
        just_disengaged_ids: set[str] = set()

        for actor in all_alive:
            enemies = p_alive if actor.side == "player" else m_alive
            dir_escape = Fraction(-1, 1) if actor.side == "player" else Fraction(1, 1)
            spd = self._ship_move_speed(actor, hull_cfg)

            # 若處於 1v1 白刃纏鬥中：位移鎖死為 0，僅 retreat / skirmish 可嘗試脫鉤
            if actor.melee_partner_id:
                partner = alive_by_id.get(actor.melee_partner_id)
                if partner is not None and actor.order in (CombatOrder.RETREAT, CombatOrder.SKIRMISH):
                    chance_bps = self._compute_disengage_chance_bps(actor, partner, spd, hull_cfg)
                    if self._rng.next_int(BPS_SCALE) < chance_bps:
                        actor.disengage_fail_streak = 0
                        partner_id = partner.ship_id
                        self._clear_melee_link(actor, alive_by_id)
                        actor.reboard_immune_ticks = cfg.disengage_reboard_immunity_ticks
                        actor.reboard_immune_enemy_id = partner_id
                        newly_immune_ids.add(actor.ship_id)
                        just_disengaged_ids.add(actor.ship_id)
                        just_disengaged_ids.add(partner_id)
                        new_x[actor.ship_id] = actor.x + dir_escape * spd
                        b.logs.append(f"第{b.rounds_elapsed}刻：{actor.ship_id}成功脫鉤後撤")
                        self._append_round_event(
                            b,
                            current_tick=current_tick,
                            kind="disengage",
                            actor=actor,
                            target=partner,
                        )
                    else:
                        actor.disengage_fail_streak += 1
                        new_x[actor.ship_id] = actor.x
                else:
                    new_x[actor.ship_id] = actor.x
                continue

            if actor.ship_id in just_disengaged_ids:
                new_x[actor.ship_id] = actor.x
                continue

            target = self._resolve_target(actor, enemies)
            # 防圍毆分流：衝鋒接舷若原目標已被纏鬥或防再接舷免疫，自動轉向未纏鬥敵艦
            if actor.order is CombatOrder.BOARD and target is not None:
                if target.melee_partner_id or self._is_reboard_immune_pair(actor, target):
                    alt = self._pick_unengaged_enemy(actor, enemies)
                    if alt is not None:
                        target = alt
                        actor.manual_target_id = alt.ship_id
            dir_enemy = (
                -dir_escape
                if target is None
                else (Fraction(1, 1) if target.x > actor.x else (Fraction(-1, 1) if target.x < actor.x else -dir_escape))
            )
            dist = abs(target.x - actor.x) if target is not None else Fraction(999, 1)

            if actor.order is CombatOrder.BOARD:
                if target is not None and not target.melee_partner_id and not self._is_reboard_immune_pair(actor, target):
                    if dist <= Fraction(cfg.boarding_range, 1):
                        new_x[actor.ship_id] = actor.x
                    else:
                        nx = actor.x + dir_enemy * spd
                        if dir_enemy > 0 and nx > target.x:
                            nx = target.x
                        elif dir_enemy < 0 and nx < target.x:
                            nx = target.x
                        new_x[actor.ship_id] = nx
                else:
                    # 所有敵艦均已被纏鬥或免疫：保持目前位置以利掩護射擊
                    new_x[actor.ship_id] = actor.x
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

        # 邊界規則：唯有指令為 RETREAT 觸界才會脫戰；SKIRMISH／BOARD 強制鎖在界內
        for actor in all_alive:
            nx = new_x[actor.ship_id]
            if actor.order is CombatOrder.RETREAT and actor.side == "player" and nx <= axis_min_f:
                actor.x = axis_min_f
                escaped_ids.add(actor.ship_id)
            elif actor.order is CombatOrder.RETREAT and actor.side == "pirate" and nx >= axis_max_f:
                actor.x = axis_max_f
                escaped_ids.add(actor.ship_id)
            else:
                actor.x = _clamp_frac(nx, axis_min_f, axis_max_f)

        # ---------------- Phase A2: 嚴格 1v1 接舷鎖定（防圍毆分流） ----------------
        for actor in all_alive:
            if actor.ship_id in escaped_ids or actor.melee_partner_id or actor.ship_id in just_disengaged_ids:
                continue
            if actor.order is not CombatOrder.BOARD:
                continue
            enemies_in = [
                e for e in (p_alive if actor.side == "player" else m_alive)
                if e.ship_id not in escaped_ids
                and not e.melee_partner_id
                and e.ship_id not in just_disengaged_ids
                and not self._is_reboard_immune_pair(actor, e)
                and abs(e.x - actor.x) <= Fraction(cfg.boarding_range, 1)
            ]
            if not enemies_in:
                continue
            target = None
            if actor.manual_target_id:
                target = next((e for e in enemies_in if e.ship_id == actor.manual_target_id), None)
            if target is None:
                target = min(enemies_in, key=lambda e: (abs(e.x - actor.x), e.ship_id))
            # 對稱鎖定 1v1
            actor.melee_partner_id = target.ship_id
            target.melee_partner_id = actor.ship_id
            actor.pinned_target_id = target.ship_id
            target.pinned_target_id = actor.ship_id
            actor.pinned_by_ids = {target.ship_id}
            target.pinned_by_ids = {actor.ship_id}
            actor.melee_first_round_defender = False
            t_pool = b.merchant_armory_pts if target.side == "player" else b.pirate_armory_pts
            t_armed, _ = self._calc_armed_counts(target.crew, t_pool)
            target.melee_first_round_defender = (
                target.order is not CombatOrder.BOARD
                and (target.ship_type.cannons > 0 or t_armed > 0)
            )

        # ---------------- Phase B: 同步火力與 1v1 白刃結算 ----------------
        hull_dmg: dict[str, int] = {s.ship_id: 0 for s in all_alive}
        sail_dmg: dict[str, int] = {s.ship_id: 0 for s in all_alive}
        crew_dmg: dict[str, int] = {s.ship_id: 0 for s in all_alive}
        melee_deaths_m: int = 0
        melee_deaths_p: int = 0
        m_armory_spend: int = 0
        p_armory_spend: int = 0

        cover_mult = Fraction(cfg.ally_cover_fire_mult_bps, BPS_SCALE)
        first_def_mult = Fraction(cfg.first_round_boarding_defense_mult_bps, BPS_SCALE)

        # 1) 火炮齊射（白刃纏鬥中與全速撤退期間禁止開砲）
        for actor in all_alive:
            if actor.ship_id in escaped_ids or actor.melee_partner_id:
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
            # 友軍炮火掩護（對正在白刃纏鬥的敵艦 70% 威力、零友軍誤傷）
            if target.melee_partner_id:
                order_mult *= cover_mult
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

        # 2) 嚴格 1v1 接舷白刃
        for actor in all_alive:
            if actor.ship_id in escaped_ids or not actor.melee_partner_id:
                continue
            target = alive_by_id.get(actor.melee_partner_id)
            if target is None or target.ship_id in escaped_ids or target.melee_partner_id != actor.ship_id:
                continue
            pool_pts = b.merchant_armory_pts if actor.side == "player" else b.pirate_armory_pts
            c_armed, c_unarmed = self._calc_armed_counts(actor.crew, pool_pts)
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
            # 有武裝防守艦首回合被強行接舷：承受白刃傷害減免 25%
            if target.melee_first_round_defender:
                raw_loss *= first_def_mult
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

        # ---------------- Phase C: 統一套用本回合結果 ----------------
        m_armory_spend += melee_deaths_m * cfg.armory_cost_per_armed_death
        p_armory_spend += melee_deaths_p * cfg.armory_cost_per_armed_death
        b.merchant_armory_pts = max(0, b.merchant_armory_pts - m_armory_spend)
        b.pirate_armory_pts = max(0, b.pirate_armory_pts - p_armory_spend)

        for s in all_alive:
            s.melee_first_round_defender = False

        # 先套用傷害與陣亡，再判定敵降／失控漂流（使 1:2 白刃劣勢判斷同步使用最新人數）
        dead_by_id: dict[str, int] = {}
        for s in all_alive:
            if s.ship_id in escaped_ids:
                self._clear_melee_link(s, alive_by_id)
                s.status = CombatShipStatus.ESCAPED_STANDBY
                continue
            s.hull_raw = max(0, s.hull_raw - hull_dmg[s.ship_id])
            s.sail_hp = max(0, s.sail_hp - sail_dmg[s.ship_id])
            dead = min(s.crew, crew_dmg[s.ship_id])
            s.crew -= dead
            dead_by_id[s.ship_id] = dead

        for s in all_alive:
            if s.ship_id in escaped_ids:
                continue
            dead = dead_by_id[s.ship_id]
            if s.hull_raw <= 0:
                self._clear_melee_link(s, alive_by_id)
                s.status = CombatShipStatus.SUNK
                s.crew = 0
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
            elif s.side == "pirate":
                low_crew = s.crew * PCT_SCALE <= s.start_crew * cfg.surrender_crew_low_pct
                low_hull = s.hull_raw * PCT_SCALE <= s.max_hull_raw * cfg.surrender_hull_pct
                melee_outmatched = False
                if s.melee_partner_id and s.melee_partner_id in alive_by_id:
                    partner = alive_by_id[s.melee_partner_id]
                    if partner.status is CombatShipStatus.ACTIVE_COMBAT:
                        my_p = self._calc_boarding_power(s, b.pirate_armory_pts)
                        pt_p = self._calc_boarding_power(partner, b.merchant_armory_pts)
                        if pt_p > 0 and my_p * BPS_SCALE <= pt_p * cfg.surrender_melee_disadvantage_bps:
                            melee_outmatched = True
                if s.crew <= 0 or (low_crew and (low_hull or melee_outmatched)):
                    self._clear_melee_link(s, alive_by_id)
                    s.status = CombatShipStatus.SURRENDERED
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
                # 我方水手歸零但船體尚存：進入失控漂流（derelict），不沉船
                self._clear_melee_link(s, alive_by_id)
                s.status = CombatShipStatus.DERELICT
                s.crew = 0
                b.logs.append(f"第{b.rounds_elapsed}刻：{s.ship_id}全員折損轉入失控漂流")
                self._append_round_event(
                    b,
                    current_tick=current_tick,
                    kind="derelict",
                    actor=s,
                    target=s,
                    hull_d=hull_dmg[s.ship_id],
                    sail_d=sail_dmg[s.ship_id],
                    crew_d=dead,
                )

        # 遞減先前刻賦予之防再接舷免疫
        for s in all_alive:
            if s.ship_id not in newly_immune_ids and s.reboard_immune_ticks > 0:
                s.reboard_immune_ticks -= 1
                if s.reboard_immune_ticks <= 0:
                    s.reboard_immune_ticks = 0
                    s.reboard_immune_enemy_id = ""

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
        m_derelict = [s for s in b.merchant_ships if s.status is CombatShipStatus.DERELICT]
        m_lost = m_sunk + m_derelict
        # 獻出已沉船與失控漂流船艙容 + 仍在場未脫離船隻所分攤之艙容比例 × ransom_cargo_share（0.40）
        total_cap = sum((s.cargo_capacity for s in b.merchant_ships), Fraction(0))
        lost_cap = sum((s.cargo_capacity for s in m_lost), Fraction(0))
        active_cap = sum(
            (s.cargo_capacity for s in b.merchant_ships if s.status is CombatShipStatus.ACTIVE_COMBAT),
            Fraction(0),
        )
        if total_cap > 0:
            cargo_share = min(
                Fraction(1, 1),
                (lost_cap + cfg.ransom_cargo_share * active_cap) / total_cap,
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

        # 同步回寫船體與傷亡（船帆自動重置 100；失控漂流船議和視同遺失）
        m_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.merchant_ships)
        p_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.pirate_ships)
        armory_spent = max(0, fleet.armory_pts - b.merchant_armory_pts)
        fleet.set_armory_pts(b.merchant_armory_pts)
        world.fleet_registry.release_ship_ids(s.ship_id for s in m_lost)
        updated_ships = []
        for s in b.merchant_ships:
            if s.status not in (CombatShipStatus.SUNK, CombatShipStatus.DERELICT):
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
            imm_end = current_tick + cfg.post_battle_immunity_ticks
            fleet.set_pirate_immunity_until_tick(imm_end)
            fleet.set_pirate_intercept_cooldown_until_tick(
                max(fleet.pirate_intercept_cooldown_until_tick, imm_end)
            )
        else:
            if world.maritime_network is not None:
                world.maritime_network.register_fleet_bucket(fleet.fleet_id, 0)
            if world.accounting_engine is not None:
                world.accounting_engine.retire_fleet_bucket(
                    owner_account=fleet.owner_account, fleet_id=fleet.fleet_id
                )
            world.fleet_registry.remove_fleet(fleet.fleet_id)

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
            merchant_ships_rescued=(),
            merchant_ships_lost_derelict=tuple(s.ship_id for s in m_derelict),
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
        m_derelict = [s for s in b.merchant_ships if s.status is CombatShipStatus.DERELICT]
        m_normal_surv = [
            s for s in b.merchant_ships
            if s.status in (CombatShipStatus.ACTIVE_COMBAT, CombatShipStatus.ESCAPED_STANDBY)
        ]
        p_sunk = [s for s in b.pirate_ships if s.status is CombatShipStatus.SUNK]
        p_surr = [s for s in b.pirate_ships if s.status is CombatShipStatus.SURRENDERED]
        p_alive = [s for s in b.pirate_ships if s.status is CombatShipStatus.ACTIVE_COMBAT]
        pirate_defeated = (len(p_alive) == 0)

        m_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.merchant_ships)
        p_crew_lost = sum(max(0, s.start_crew - s.crew) for s in b.pirate_ships)
        armory_spent = max(0, fleet.armory_pts - b.merchant_armory_pts)
        fleet.set_armory_pts(b.merchant_armory_pts)

        # 勝戰且尚有正常存活艦時，失控漂流船全數由艦隊拖帶救回（保留船體與貨物）；敗戰或撤退則失控船視同遺失
        if pirate_defeated and m_normal_surv:
            m_rescued = m_derelict
            m_lost_derelict: list[CombatShipState] = []
            m_surv = m_normal_surv + m_rescued
            m_lost_ships = m_sunk
        else:
            m_rescued = []
            m_lost_derelict = m_derelict
            m_surv = m_normal_surv
            m_lost_ships = m_sunk + m_lost_derelict

        # 按遺失商船（沉沒 + 未救回失控船）佔原全隊艙容比例核銷隨船貨物（全滅時確保 100% 清空殘貨）
        if not m_surv:
            lost_share = Fraction(1, 1)
        else:
            total_cap = sum((s.cargo_capacity for s in b.merchant_ships), Fraction(0))
            lost_cap = sum((s.cargo_capacity for s in m_lost_ships), Fraction(0))
            lost_share = (lost_cap / total_cap) if (total_cap > 0 and lost_cap > 0) else Fraction(0)
        lost_by_good, lost_cost_raw = self._deduct_cargo_share(
            fleet, lost_share, world, b.battle_id, "sunk"
        )

        # 生擒可捕獲海寇船（lancaran / sekibune）且我方存活艦數 < 上限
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
        # 釋放沉船與未救回失控船 ID
        world.fleet_registry.release_ship_ids(s.ship_id for s in m_lost_ships)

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
            if world.maritime_network is not None:
                world.maritime_network.register_fleet_bucket(fleet.fleet_id, 0)
            if world.accounting_engine is not None:
                world.accounting_engine.retire_fleet_bucket(
                    owner_account=fleet.owner_account, fleet_id=fleet.fleet_id
                )
            world.fleet_registry.remove_fleet(fleet.fleet_id)
        else:
            fleet.replace_ships(tuple(new_fleet_ships))
            for cid in captured_ids:
                world.fleet_registry.reserve_ship_id(cid)
            fleet.set_active_battle_id(None)
            imm_end = current_tick + cfg.post_battle_immunity_ticks
            fleet.set_pirate_immunity_until_tick(imm_end)
            fleet.set_pirate_intercept_cooldown_until_tick(
                max(fleet.pirate_intercept_cooldown_until_tick, imm_end)
            )
            if pirate_defeated:
                outcome = "victory"
            elif m_lost_ships:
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
            merchant_ships_rescued=tuple(s.ship_id for s in m_rescued),
            merchant_ships_lost_derelict=tuple(s.ship_id for s in m_lost_derelict),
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
            "melee_partner_id": s.melee_partner_id,
            "melee_first_round_defender": s.melee_first_round_defender,
            "disengage_fail_streak": s.disengage_fail_streak,
            "reboard_immune_ticks": s.reboard_immune_ticks,
            "reboard_immune_enemy_id": s.reboard_immune_enemy_id,
            "crew_skill_disengage_bonus_bps": s.crew_skill_disengage_bonus_bps,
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
            melee_partner_id=str(d.get("melee_partner_id", "")),
            melee_first_round_defender=bool(d.get("melee_first_round_defender", False)),
            disengage_fail_streak=int(d.get("disengage_fail_streak", 0)),
            reboard_immune_ticks=int(d.get("reboard_immune_ticks", 0)),
            reboard_immune_enemy_id=str(d.get("reboard_immune_enemy_id", "")),
            crew_skill_disengage_bonus_bps=int(d.get("crew_skill_disengage_bonus_bps", 0)),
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
                    "open_dist": b.open_dist,
                    "axis_limit": b.axis_limit,
                    "attacker_motive": b.attacker_motive,
                    "defender_motive": b.defender_motive,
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
        legacy_axis_limit = max(abs(self._config.axis_min), abs(self._config.axis_max))
        legacy_open_dist = max(0, self._config.attacker_start_x - self._config.defender_start_x)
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
                open_dist=int(bd.get("open_dist", legacy_open_dist)),
                axis_limit=int(bd.get("axis_limit", legacy_axis_limit)),
                attacker_motive=str(bd.get("attacker_motive", MOTIVE_RAIDER)),
                defender_motive=str(bd.get("defender_motive", MOTIVE_CONVOY)),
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
