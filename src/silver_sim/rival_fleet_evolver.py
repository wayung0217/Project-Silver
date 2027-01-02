"""《白銀世紀》G26 宿敵開局編制與雙軌多樣化船隊演化器（RivalFleetEvolver）。

職責範圍：
1. 確定性均衡抽選 `4 / 6 / 8 / 12` 家傳奇宿敵商號（覆蓋四大流派與五大商圈，優先避開玩家母港）。
2. 套用三檔起跑家底（humble / steady / wealthy）與三檔商戰風氣（gentle / standard / cutthroat）。
3. 每 `30` 天低頻雙軌造船演化：
   - 軌道 A（既有船隊滿載擴容）：平均滿載率 >= 0.82（隨侵略性微調）且船數 < 5。
   - 軌道 B（保留盈餘另開新隊）：不受舊隊滿載率限制！扣除周轉準備金後盈餘達標且總隊數 < 上限（5 / 巨富 6）。
4. 五商船多樣化評分（niaochuan / shachuan / fuchuan / guangchuan / galleon）：
   綜合水深、四大流派偏好、未持有船型多樣性加分、現金規模與合規產地。
5. 「不拖速 ＋ 貨值風險成本」彈性武裝護航：僅允許 escort_speed >= main_cargo_speed 且達商引二階者掛護航艦。
6. 嚴禁越界至 G27（不跨城開商棧、不建工坊、不掛載自動航線）。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING, Any, Mapping, Sequence

from silver_sim.ledger import AccountId, AccountType
from silver_sim.fleet import FleetStatus, ShipRole

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld

BPS_DENOM = 10000
PERCENT_SCALE = 100
HEAVY_SHIP_SCARCE_MATERIAL_PENALTY = 80
TRACK_A_DRAFT_MISMATCH_PENALTY = 120
CANNONS_GOOD_ID = "cannons"
DRAFT_SHALLOW = "shallow"
DRAFT_DEEP = "deep"
DOCTRINE_ORDER: tuple[str, ...] = (
    "industrial_monopolist",
    "ocean_galleon",
    "speculative_clipper",
    "bulk_lifeline",
)


FNV_OFFSET_64: int = 0xCBF29CE484222325  # FNV-1a 64-bit offset basis（與 rival_tycoon_director / GDScript 1:1）
FNV_PRIME_64: int = 0x100000001B3  # FNV-1a 64-bit prime
MASK_64: int = 0xFFFFFFFFFFFFFFFF  # 64-bit unsigned wrap mask
MASK_63: int = 0x7FFFFFFFFFFFFFFF  # 63-bit positive modulo mask


def _deterministic_str_hash(s: str) -> int:
    """跨進程、跨語言完全確定性之純整數字串雜湊（與 GDScript 1:1 同式）。"""
    return sum((i + 1) * ord(ch) for i, ch in enumerate(s))


def compute_deterministic_initial_review_day(
    world_seed: int,
    account_id: str,
    min_day: int,
    max_day: int,
) -> int:
    """跨語言（Python / GDScript）逐位元一致之 FNV-1a 64-bit 首輪造船審查緩衝天數計算。"""
    if max_day <= 0:
        return 0
    lo = min(min_day, max_day)
    if lo < 0:
        lo = 0
    hi = max_day
    span = hi - lo + 1
    if span <= 1:
        return lo
    payload = f"{world_seed}:init_review:{account_id}".encode("utf-8")
    h = FNV_OFFSET_64
    for b in payload:
        h = ((h ^ b) * FNV_PRIME_64) & MASK_64
    return lo + ((h & MASK_63) % span)


@dataclass(frozen=True)
class AggressionProfile:
    surplus_req_bps: int = 10000
    load_ratio_delta_bps: int = 0
    new_fleet_cooldown_days: int = 30


@dataclass(frozen=True)
class DifficultyPreset:
    trade_fleet: str = "standard"
    industry: str = "steady"
    politics: str = "pragmatic"


@dataclass(frozen=True)
class TradeFleetProfile:
    port_dwell_min_ticks: int = 0
    port_dwell_max_ticks: int = 0
    max_goods_per_dispatch: int = 0
    initial_fleet_review_min_day_min: int = 0
    initial_fleet_review_min_day_max: int = 0
    fleet_review_interval_days: int = 45
    max_orders_per_review: int = 1
    max_fleets_general: int = 20
    max_fleets_wealthy: int = 20
    max_ships_per_fleet: int = 4
    surplus_req_bps: int = 10000
    load_ratio_delta_bps: int = 0
    new_fleet_cooldown_days: int = 45
    max_tramp_fleets: int = 2
    liner_review_interval_days: int = 15
    liner_empty_loop_replan_threshold: int = 2


@dataclass(frozen=True)
class IndustryProfile:
    industrial_expansion_enabled: bool = True
    industrial_review_interval_days: int = 30
    max_warehouses_general: int = 4
    max_warehouses_wealthy: int = 7
    greenfield_max_workshops_per_city: int = 4
    max_industrial_liner_fleets_general: int = 5
    max_industrial_liner_fleets_wealthy: int = 9
    liner_review_interval_days: int = 15


@dataclass(frozen=True)
class PoliticsProfile:
    ai_governor_allow_tariff_hike: bool = True
    ai_governor_max_workshop_land_rent_mult: Fraction | None = None
    ai_governor_anti_rival_defense_enabled: bool = True


@dataclass(frozen=True)
class ResolvedRivalProfile:
    difficulty_preset: str
    trade_fleet_id: str
    industry_id: str
    politics_id: str
    trade_fleet: TradeFleetProfile
    industry: IndustryProfile
    politics: PoliticsProfile


@dataclass(frozen=True)
class StartingPreset:
    starting_silver: Fraction = Fraction(20000, 1)
    ship_type_id: str = ""


@dataclass(frozen=True)
class RivalTycoonConfig:
    enabled: bool = True
    director_enabled: bool = True
    fleet_review_interval_days: int = 30
    industrial_review_interval_days: int = 15
    liner_review_interval_days: int = 15
    add_ship_min_load_ratio: Fraction = Fraction(68, 100)
    priority_expand_fleet_max_ships: int = 4
    max_orders_per_review: int = 2
    max_ships_per_fleet: int = 4
    max_fleets_general: int = 20
    max_fleets_wealthy: int = 20
    max_goods_per_dispatch: int = 0
    initial_fleet_review_min_day_min: int = 0
    initial_fleet_review_min_day_max: int = 0
    max_warehouses_general: int = 4
    max_warehouses_wealthy: int = 7
    max_industrial_liner_fleets_general: int = 5
    max_industrial_liner_fleets_wealthy: int = 9
    max_concurrent_shipbuilding_orders_per_rival: int = 1
    shipyard_queue_penalty_per_order: int = 40
    shipyard_material_full_bonus: int = 60
    shipyard_light_fallback_material_threshold_pct: int = 50
    max_tramp_fleets: int = 2
    liner_empty_loop_replan_threshold: int = 2
    wealthy_cash_threshold: Fraction = Fraction(120000, 1)
    new_fleet_min_retained_surplus: Fraction = Fraction(18000, 1)
    working_capital_reserve: Fraction = Fraction(15000, 1)
    working_capital_per_ship: Fraction = Fraction(2500, 1)
    warehouse_establish_fee: Fraction = Fraction(5000, 1)
    branch_wh_score_home: int = 1500
    branch_wh_score_hop1: int = 220
    branch_wh_score_hop2: int = 110
    branch_wh_score_uncovered_specialty: int = 55
    branch_wh_penalty_other_ai: int = 150
    housing_trigger_occupancy_ratio: Fraction = Fraction(85, 100)
    zombie_idle_days_threshold: int = 30
    prefer_greenfield_when_land_available: bool = True
    opportunistic_mna_min_tier_when_land_available: int = 2
    use_active_workers_for_greenfield_check: bool = True
    workshop_input_buffer_days: int = 2
    greenfield_max_workshops_per_city: int = 4
    greenfield_materials_buffer_multiplier: Fraction = Fraction(3, 2)
    greenfield_max_price_band: int = 2
    greenfield_shortage_band_threshold: int = 1
    greenfield_require_shortage_or_high_price: bool = False
    greenfield_t2_t3_score_bonus: Fraction = Fraction(500, 1)
    greenfield_doctrine_affinity_bonus: Fraction = Fraction(250, 1)
    greenfield_shortage_score_bonus: Fraction = Fraction(300, 1)
    diversity_unowned_bonus_bps: int = 2500
    default_rival_count: int = 12
    default_rival_starting_preset_id: str = "humble"
    default_rival_aggression: str = "standard"
    escort_min_polity_tier: int = 2
    escort_high_value_cash_threshold: Fraction = Fraction(45000, 1)
    merchant_ship_types: tuple[str, ...] = ()
    wealthy_preferred_min_cargo_capacity: Fraction = Fraction(300, 1)
    doctrine_ship_affinity: Mapping[str, Mapping[str, int]] = field(default_factory=dict)
    starting_presets: Mapping[str, StartingPreset] = field(default_factory=dict)
    aggression_multipliers: Mapping[str, AggressionProfile] = field(default_factory=dict)
    property_acquisition_enabled: bool = False
    forbid_acquiring_player_properties: bool = True
    default_difficulty_preset: str = "standard"
    difficulty_presets: Mapping[str, DifficultyPreset] = field(default_factory=dict)
    trade_fleet_profiles: Mapping[str, TradeFleetProfile] = field(default_factory=dict)
    industry_profiles: Mapping[str, IndustryProfile] = field(default_factory=dict)
    politics_profiles: Mapping[str, PoliticsProfile] = field(default_factory=dict)


def _parse_optional_fraction(val: Any) -> Fraction | None:
    if val is None:
        return None
    if isinstance(val, Fraction):
        return val
    s = str(val).strip()
    if not s:
        return None
    return Fraction(s)


def _fallback_trade_fleet_profile(config: RivalTycoonConfig) -> TradeFleetProfile:
    agg = config.aggression_multipliers.get(config.default_rival_aggression, AggressionProfile())
    return TradeFleetProfile(
        port_dwell_min_ticks=0,
        port_dwell_max_ticks=0,
        max_goods_per_dispatch=max(0, config.max_goods_per_dispatch),
        initial_fleet_review_min_day_min=max(0, config.initial_fleet_review_min_day_min),
        initial_fleet_review_min_day_max=max(0, config.initial_fleet_review_min_day_max),
        fleet_review_interval_days=max(1, config.fleet_review_interval_days),
        max_orders_per_review=max(1, config.max_orders_per_review),
        max_fleets_general=max(1, config.max_fleets_general),
        max_fleets_wealthy=max(1, config.max_fleets_wealthy),
        max_ships_per_fleet=max(1, config.max_ships_per_fleet),
        surplus_req_bps=agg.surplus_req_bps,
        load_ratio_delta_bps=agg.load_ratio_delta_bps,
        new_fleet_cooldown_days=agg.new_fleet_cooldown_days,
        max_tramp_fleets=max(0, config.max_tramp_fleets),
        liner_review_interval_days=max(1, config.liner_review_interval_days),
        liner_empty_loop_replan_threshold=max(1, config.liner_empty_loop_replan_threshold),
    )


def _fallback_industry_profile(config: RivalTycoonConfig) -> IndustryProfile:
    return IndustryProfile(
        industrial_expansion_enabled=True,
        industrial_review_interval_days=max(1, config.industrial_review_interval_days),
        max_warehouses_general=max(0, config.max_warehouses_general),
        max_warehouses_wealthy=max(0, config.max_warehouses_wealthy),
        greenfield_max_workshops_per_city=max(0, config.greenfield_max_workshops_per_city),
        max_industrial_liner_fleets_general=max(0, config.max_industrial_liner_fleets_general),
        max_industrial_liner_fleets_wealthy=max(0, config.max_industrial_liner_fleets_wealthy),
        liner_review_interval_days=max(1, config.liner_review_interval_days),
    )


def resolve_rival_profile(
    config: RivalTycoonConfig,
    difficulty_preset: str = "",
    trade_fleet: str = "",
    industry: str = "",
    politics: str = "",
) -> ResolvedRivalProfile:
    """解析三維宿敵難度設定（trade_fleet / industry / politics），零浮點且向後相容舊測試。"""
    if difficulty_preset and difficulty_preset in config.difficulty_presets:
        preset_id = difficulty_preset
    elif config.default_difficulty_preset in config.difficulty_presets:
        preset_id = config.default_difficulty_preset
    elif "standard" in config.difficulty_presets:
        preset_id = "standard"
    elif config.difficulty_presets:
        preset_id = next(iter(sorted(config.difficulty_presets.keys())))
    else:
        preset_id = difficulty_preset or config.default_difficulty_preset or "standard"

    preset = config.difficulty_presets.get(preset_id, DifficultyPreset())

    if trade_fleet and trade_fleet in config.trade_fleet_profiles:
        tf_id = trade_fleet
    elif preset.trade_fleet in config.trade_fleet_profiles:
        tf_id = preset.trade_fleet
    elif "standard" in config.trade_fleet_profiles:
        tf_id = "standard"
    elif config.trade_fleet_profiles:
        tf_id = next(iter(sorted(config.trade_fleet_profiles.keys())))
    else:
        tf_id = trade_fleet or preset.trade_fleet or "standard"

    if industry and industry in config.industry_profiles:
        ind_id = industry
    elif preset.industry in config.industry_profiles:
        ind_id = preset.industry
    elif "steady" in config.industry_profiles:
        ind_id = "steady"
    elif config.industry_profiles:
        ind_id = next(iter(sorted(config.industry_profiles.keys())))
    else:
        ind_id = industry or preset.industry or "steady"

    if politics and politics in config.politics_profiles:
        pol_id = politics
    elif preset.politics in config.politics_profiles:
        pol_id = preset.politics
    elif "pragmatic" in config.politics_profiles:
        pol_id = "pragmatic"
    elif config.politics_profiles:
        pol_id = next(iter(sorted(config.politics_profiles.keys())))
    else:
        pol_id = politics or preset.politics or "pragmatic"

    tf_prof = config.trade_fleet_profiles.get(tf_id) or _fallback_trade_fleet_profile(config)
    ind_prof = config.industry_profiles.get(ind_id) or _fallback_industry_profile(config)
    pol_prof = config.politics_profiles.get(pol_id) or PoliticsProfile(
        ai_governor_allow_tariff_hike=True,
        ai_governor_max_workshop_land_rent_mult=None,
        ai_governor_anti_rival_defense_enabled=True,
    )

    return ResolvedRivalProfile(
        difficulty_preset=preset_id,
        trade_fleet_id=tf_id,
        industry_id=ind_id,
        politics_id=pol_id,
        trade_fleet=tf_prof,
        industry=ind_prof,
        politics=pol_prof,
    )


def parse_rival_tycoon_config(raw: Mapping[str, Any] | None) -> RivalTycoonConfig:
    if not raw:
        return RivalTycoonConfig(
            aggression_multipliers={
                "gentle": AggressionProfile(12500, 500, 60),
                "standard": AggressionProfile(10000, 0, 30),
                "cutthroat": AggressionProfile(8000, -500, 20),
            },
        )
    presets: dict[str, StartingPreset] = {}
    raw_presets = raw.get("starting_presets", {})
    if isinstance(raw_presets, Mapping):
        for pid, pval in raw_presets.items():
            if isinstance(pval, Mapping):
                presets[str(pid)] = StartingPreset(
                    starting_silver=Fraction(str(pval.get("starting_silver", "20000"))),
                    ship_type_id=str(pval.get("ship_type_id", "")),
                )

    aggs: dict[str, AggressionProfile] = {}
    raw_aggs = raw.get("aggression_multipliers", {})
    if isinstance(raw_aggs, Mapping):
        for aid, aval in raw_aggs.items():
            if isinstance(aval, Mapping):
                aggs[str(aid)] = AggressionProfile(
                    surplus_req_bps=int(aval.get("surplus_req_bps", 10000)),
                    load_ratio_delta_bps=int(aval.get("load_ratio_delta_bps", 0)),
                    new_fleet_cooldown_days=int(aval.get("new_fleet_cooldown_days", 30)),
                )
    if not aggs:
        aggs["standard"] = AggressionProfile()

    m_types: tuple[str, ...] = ()
    raw_m_types = raw.get("merchant_ship_types", ())
    if isinstance(raw_m_types, (list, tuple)):
        m_types = tuple(str(x) for x in raw_m_types if str(x))

    doc_aff: dict[str, dict[str, int]] = {}
    raw_aff = raw.get("doctrine_ship_affinity", {})
    if isinstance(raw_aff, Mapping):
        for dk, dv in raw_aff.items():
            if isinstance(dv, Mapping):
                doc_aff[str(dk)] = {str(sk): int(sv) for sk, sv in dv.items()}

    diff_presets: dict[str, DifficultyPreset] = {}
    raw_dp = raw.get("difficulty_presets", {})
    if isinstance(raw_dp, Mapping):
        for dk, dv in raw_dp.items():
            if isinstance(dv, Mapping):
                diff_presets[str(dk)] = DifficultyPreset(
                    trade_fleet=str(dv.get("trade_fleet", "standard")),
                    industry=str(dv.get("industry", "steady")),
                    politics=str(dv.get("politics", "pragmatic")),
                )

    tf_profiles: dict[str, TradeFleetProfile] = {}
    raw_tf = raw.get("trade_fleet_profiles", {})
    default_liner_interval = max(1, int(raw.get("liner_review_interval_days", 15)))
    default_max_tramp = max(0, int(raw.get("max_tramp_fleets", 2)))
    default_empty_replan = max(1, int(raw.get("liner_empty_loop_replan_threshold", 2)))
    default_max_fleets_gen = max(1, int(raw.get("max_fleets_general", 20)))
    default_max_fleets_w = max(1, int(raw.get("max_fleets_wealthy", 20)))
    default_max_goods = max(0, int(raw.get("max_goods_per_dispatch", 0)))
    default_init_min = max(0, int(raw.get("initial_fleet_review_min_day_min", 0)))
    default_init_max = max(0, int(raw.get("initial_fleet_review_min_day_max", 0)))
    default_max_ships = max(1, int(raw.get("max_ships_per_fleet", 4)))
    default_max_wh_gen = max(0, int(raw.get("max_warehouses_general", 4)))
    default_max_wh_w = max(0, int(raw.get("max_warehouses_wealthy", 7)))
    default_max_gf_ws = max(0, int(raw.get("greenfield_max_workshops_per_city", 4)))
    default_max_liner_gen = max(0, int(raw.get("max_industrial_liner_fleets_general", 5)))
    default_max_liner_w = max(0, int(raw.get("max_industrial_liner_fleets_wealthy", 9)))
    if isinstance(raw_tf, Mapping):
        for tk, tv in raw_tf.items():
            if isinstance(tv, Mapping):
                tf_profiles[str(tk)] = TradeFleetProfile(
                    port_dwell_min_ticks=max(0, int(tv.get("port_dwell_min_ticks", 0))),
                    port_dwell_max_ticks=max(0, int(tv.get("port_dwell_max_ticks", 0))),
                    max_goods_per_dispatch=max(
                        0, int(tv.get("max_goods_per_dispatch", default_max_goods))
                    ),
                    initial_fleet_review_min_day_min=max(
                        0, int(tv.get("initial_fleet_review_min_day_min", default_init_min))
                    ),
                    initial_fleet_review_min_day_max=max(
                        0, int(tv.get("initial_fleet_review_min_day_max", default_init_max))
                    ),
                    fleet_review_interval_days=max(
                        1, int(tv.get("fleet_review_interval_days", raw.get("fleet_review_interval_days", 30)))
                    ),
                    max_orders_per_review=max(
                        1, int(tv.get("max_orders_per_review", raw.get("max_orders_per_review", 1)))
                    ),
                    max_fleets_general=max(
                        1, int(tv.get("max_fleets_general", default_max_fleets_gen))
                    ),
                    max_fleets_wealthy=max(
                        1, int(tv.get("max_fleets_wealthy", default_max_fleets_w))
                    ),
                    max_ships_per_fleet=max(
                        1, int(tv.get("max_ships_per_fleet", default_max_ships))
                    ),
                    surplus_req_bps=int(tv.get("surplus_req_bps", 10000)),
                    load_ratio_delta_bps=int(tv.get("load_ratio_delta_bps", 0)),
                    new_fleet_cooldown_days=max(0, int(tv.get("new_fleet_cooldown_days", 45))),
                    max_tramp_fleets=max(0, int(tv.get("max_tramp_fleets", default_max_tramp))),
                    liner_review_interval_days=max(
                        1, int(tv.get("liner_review_interval_days", default_liner_interval))
                    ),
                    liner_empty_loop_replan_threshold=max(
                        1, int(tv.get("liner_empty_loop_replan_threshold", default_empty_replan))
                    ),
                )

    ind_profiles: dict[str, IndustryProfile] = {}
    raw_ind = raw.get("industry_profiles", {})
    if isinstance(raw_ind, Mapping):
        for ik, iv in raw_ind.items():
            if isinstance(iv, Mapping):
                ind_profiles[str(ik)] = IndustryProfile(
                    industrial_expansion_enabled=bool(iv.get("industrial_expansion_enabled", True)),
                    industrial_review_interval_days=max(
                        0, int(iv.get("industrial_review_interval_days", raw.get("industrial_review_interval_days", 15)))
                    ),
                    max_warehouses_general=max(
                        0, int(iv.get("max_warehouses_general", default_max_wh_gen))
                    ),
                    max_warehouses_wealthy=max(
                        0, int(iv.get("max_warehouses_wealthy", default_max_wh_w))
                    ),
                    greenfield_max_workshops_per_city=max(
                        0, int(iv.get("greenfield_max_workshops_per_city", default_max_gf_ws))
                    ),
                    max_industrial_liner_fleets_general=max(
                        0, int(iv.get("max_industrial_liner_fleets_general", default_max_liner_gen))
                    ),
                    max_industrial_liner_fleets_wealthy=max(
                        0, int(iv.get("max_industrial_liner_fleets_wealthy", default_max_liner_w))
                    ),
                    liner_review_interval_days=max(
                        1, int(iv.get("liner_review_interval_days", default_liner_interval))
                    ),
                )

    pol_profiles: dict[str, PoliticsProfile] = {}
    raw_pol = raw.get("politics_profiles", {})
    if isinstance(raw_pol, Mapping):
        for pk, pv in raw_pol.items():
            if isinstance(pv, Mapping):
                pol_profiles[str(pk)] = PoliticsProfile(
                    ai_governor_allow_tariff_hike=bool(pv.get("ai_governor_allow_tariff_hike", True)),
                    ai_governor_max_workshop_land_rent_mult=_parse_optional_fraction(
                        pv.get("ai_governor_max_workshop_land_rent_mult")
                    ),
                    ai_governor_anti_rival_defense_enabled=bool(
                        pv.get("ai_governor_anti_rival_defense_enabled", True)
                    ),
                )

    return RivalTycoonConfig(
        enabled=bool(raw.get("enabled", True)),
        director_enabled=bool(raw.get("director_enabled", True)),
        fleet_review_interval_days=max(1, int(raw.get("fleet_review_interval_days", 30))),
        industrial_review_interval_days=max(
            1, int(raw.get("industrial_review_interval_days", 15))
        ),
        liner_review_interval_days=default_liner_interval,
        add_ship_min_load_ratio=Fraction(str(raw.get("add_ship_min_load_ratio", "0.68"))),
        priority_expand_fleet_max_ships=max(
            1, int(raw.get("priority_expand_fleet_max_ships", 4))
        ),
        max_orders_per_review=max(1, int(raw.get("max_orders_per_review", 2))),
        max_ships_per_fleet=default_max_ships,
        max_fleets_general=default_max_fleets_gen,
        max_fleets_wealthy=default_max_fleets_w,
        max_goods_per_dispatch=default_max_goods,
        initial_fleet_review_min_day_min=default_init_min,
        initial_fleet_review_min_day_max=default_init_max,
        max_warehouses_general=max(1, default_max_wh_gen),
        max_warehouses_wealthy=max(1, default_max_wh_w),
        max_industrial_liner_fleets_general=default_max_liner_gen,
        max_industrial_liner_fleets_wealthy=default_max_liner_w,
        max_concurrent_shipbuilding_orders_per_rival=max(
            1, int(raw.get("max_concurrent_shipbuilding_orders_per_rival", 1))
        ),
        shipyard_queue_penalty_per_order=max(
            0, int(raw.get("shipyard_queue_penalty_per_order", 40))
        ),
        shipyard_material_full_bonus=max(
            0, int(raw.get("shipyard_material_full_bonus", 60))
        ),
        shipyard_light_fallback_material_threshold_pct=max(
            0, min(PERCENT_SCALE, int(raw.get("shipyard_light_fallback_material_threshold_pct", 50)))
        ),
        max_tramp_fleets=default_max_tramp,
        liner_empty_loop_replan_threshold=default_empty_replan,
        wealthy_cash_threshold=Fraction(str(raw.get("wealthy_cash_threshold", "120000"))),
        new_fleet_min_retained_surplus=Fraction(
            str(raw.get("new_fleet_min_retained_surplus", "18000"))
        ),
        working_capital_reserve=Fraction(str(raw.get("working_capital_reserve", "15000"))),
        working_capital_per_ship=Fraction(
            str(raw.get("working_capital_per_ship", "2500"))
        ),
        warehouse_establish_fee=Fraction(
            str(raw.get("warehouse_establish_fee", "5000"))
        ),
        branch_wh_score_home=int(raw.get("branch_wh_score_home", 1500)),
        branch_wh_score_hop1=int(raw.get("branch_wh_score_hop1", 220)),
        branch_wh_score_hop2=int(raw.get("branch_wh_score_hop2", 110)),
        branch_wh_score_uncovered_specialty=int(
            raw.get("branch_wh_score_uncovered_specialty", 55)
        ),
        branch_wh_penalty_other_ai=int(raw.get("branch_wh_penalty_other_ai", 150)),
        housing_trigger_occupancy_ratio=Fraction(
            str(raw.get("housing_trigger_occupancy_ratio", "0.85"))
        ),
        zombie_idle_days_threshold=max(1, int(raw.get("zombie_idle_days_threshold", 30))),
        prefer_greenfield_when_land_available=bool(
            raw.get("prefer_greenfield_when_land_available", True)
        ),
        opportunistic_mna_min_tier_when_land_available=max(
            1, int(raw.get("opportunistic_mna_min_tier_when_land_available", 2))
        ),
        use_active_workers_for_greenfield_check=bool(
            raw.get("use_active_workers_for_greenfield_check", True)
        ),
        workshop_input_buffer_days=max(
            1, int(raw.get("workshop_input_buffer_days", 2))
        ),
        greenfield_max_workshops_per_city=max(1, default_max_gf_ws),
        greenfield_materials_buffer_multiplier=Fraction(
            str(raw.get("greenfield_materials_buffer_multiplier", "1.5"))
        ),
        greenfield_max_price_band=int(raw.get("greenfield_max_price_band", 2)),
        greenfield_shortage_band_threshold=int(
            raw.get("greenfield_shortage_band_threshold", 1)
        ),
        greenfield_require_shortage_or_high_price=bool(
            raw.get("greenfield_require_shortage_or_high_price", False)
        ),
        greenfield_t2_t3_score_bonus=Fraction(
            str(raw.get("greenfield_t2_t3_score_bonus", "500"))
        ),
        greenfield_doctrine_affinity_bonus=Fraction(
            str(raw.get("greenfield_doctrine_affinity_bonus", "250"))
        ),
        greenfield_shortage_score_bonus=Fraction(
            str(raw.get("greenfield_shortage_score_bonus", "300"))
        ),
        diversity_unowned_bonus_bps=int(raw.get("diversity_unowned_bonus_bps", 2500)),
        default_rival_count=int(raw.get("default_rival_count", 12)),
        default_rival_starting_preset_id=str(
            raw.get("default_rival_starting_preset_id", "humble")
        ),
        default_rival_aggression=str(raw.get("default_rival_aggression", "standard")),
        escort_min_polity_tier=int(raw.get("escort_min_polity_tier", 2)),
        escort_high_value_cash_threshold=Fraction(
            str(raw.get("escort_high_value_cash_threshold", "45000"))
        ),
        merchant_ship_types=m_types,
        wealthy_preferred_min_cargo_capacity=Fraction(
            str(raw.get("wealthy_preferred_min_cargo_capacity", "300"))
        ),
        doctrine_ship_affinity=doc_aff,
        starting_presets=presets,
        aggression_multipliers=aggs,
        property_acquisition_enabled=bool(raw.get("property_acquisition_enabled", False)),
        forbid_acquiring_player_properties=bool(
            raw.get("forbid_acquiring_player_properties", True)
        ),
        default_difficulty_preset=str(raw.get("default_difficulty_preset", "standard")),
        difficulty_presets=diff_presets,
        trade_fleet_profiles=tf_profiles,
        industry_profiles=ind_profiles,
        politics_profiles=pol_profiles,
    )


def compute_pending_construction_reserve(
    world: MultiCityWorld, trader_id: str
) -> Fraction:
    """估算宿敵在全圖各港尚處於籌料階段之在建工地未付建材備用金（純精確 Fraction）。"""
    from silver_sim.construction import ConstructionStatus

    acct = AccountId(AccountType.TRADER, trader_id)
    total = Fraction(0, 1)
    qty_scale = world.config.qty_scale
    cat = getattr(world, "rival_build_catalog", None)
    base_prices = cat.base_prices if cat is not None else {}
    for cid in world.list_city_ids():
        sim = world.get_city(cid)
        cm = sim.construction_manager
        if cm is None:
            continue
        for proj in cm.list_projects():
            if proj.status is not ConstructionStatus.GATHERING_MATERIALS:
                continue
            if proj.owner_account != acct:
                continue
            for gid, req_q in proj.required_materials:
                del_raw = proj.delivered_of(gid, qty_scale).raw
                rem_raw = max(0, req_q.raw - del_raw)
                if rem_raw <= 0:
                    continue
                unit_px = base_prices.get(gid)
                if unit_px is None:
                    unit_px = sim.market.current_price(gid)
                total += Fraction(rem_raw, qty_scale) * unit_px
    # 預留 1.5x 動態跟價緩衝，防止木磚急單追價擊穿周轉金底線
    return total * Fraction(3, 2)


def compute_rival_capital_guard(
    world: MultiCityWorld,
    trader_id: str,
    config: RivalTycoonConfig,
) -> tuple[Fraction, Fraction, Fraction]:
    """三方周轉金硬護欄共用預算判定：回傳 `(cash, required_floor, available_budget)`。"""
    acct = AccountId(AccountType.TRADER, trader_id)
    cash = world.ledger.balance_of(acct).to_fraction()
    active_ships = 0
    for fl in world.fleet_registry.list_fleets():
        if fl.owner_account == acct:
            active_ships += len(fl.ships)
    sb = world.shipbuilding_manager
    pending_ships = sb.open_orders_for_owner_count(acct) if (sb is not None and sb.enabled) else 0
    con_reserve = compute_pending_construction_reserve(world, trader_id)
    per_ship = config.working_capital_per_ship
    if per_ship > 0:
        ship_floor = per_ship * Fraction(active_ships + pending_ships, 1)
    else:
        ship_floor = config.working_capital_reserve
    required_floor = ship_floor + con_reserve
    available = max(Fraction(0, 1), cash - required_floor)
    return cash, required_floor, available


def select_rivals_balanced(
    rival_pool: Sequence[Any],
    *,
    rival_count: int,
    player_home_port_id: str | None = None,
    city_circles: Mapping[str, str] | None = None,
) -> list[Any]:
    """確定性均衡抽選 `rival_count` 家宿敵（四流派輪轉、五大商圈覆蓋、優先避開玩家母港）。"""
    pool = list(rival_pool)
    if rival_count >= len(pool):
        return pool
    if rival_count <= 0:
        return []

    circles = city_circles or {}
    by_doc: dict[str, list[Any]] = {d: [] for d in DOCTRINE_ORDER}
    other: list[Any] = []
    for tr in pool:
        doc = str(getattr(tr, "doctrine", "") or "")
        if doc in by_doc:
            by_doc[doc].append(tr)
        else:
            other.append(tr)

    def _home_port(tr: Any) -> str:
        fls = getattr(tr, "fleets", ())
        return str(fls[0].home_port_id) if fls else ""

    for d in DOCTRINE_ORDER:
        by_doc[d].sort(
            key=lambda tr: (
                1 if (player_home_port_id and _home_port(tr) == player_home_port_id) else 0,
                str(getattr(tr, "trader_id", "")),
            )
        )

    picked: list[Any] = []
    seen_circles: set[str] = set()
    used_ids: set[str] = set()
    while len(picked) < rival_count:
        progressed = False
        for d in DOCTRINE_ORDER:
            if len(picked) >= rival_count:
                break
            cands = [t for t in by_doc[d] if str(t.trader_id) not in used_ids]
            if not cands:
                continue
            # 優先挑選尚未覆蓋之商圈且不與玩家同母港者
            cands.sort(
                key=lambda tr: (
                    1 if (player_home_port_id and _home_port(tr) == player_home_port_id) else 0,
                    1 if circles.get(_home_port(tr), "") in seen_circles else 0,
                    str(tr.trader_id),
                )
            )
            chosen = cands[0]
            picked.append(chosen)
            used_ids.add(str(chosen.trader_id))
            c_id = circles.get(_home_port(chosen), "")
            if c_id:
                seen_circles.add(c_id)
            progressed = True
        if not progressed:
            break

    if len(picked) < rival_count:
        for tr in other:
            if len(picked) >= rival_count:
                break
            if str(tr.trader_id) not in used_ids:
                picked.append(tr)
                used_ids.add(str(tr.trader_id))
    return picked


def score_escort_candidate(
    *,
    main_cargo_speed: Fraction,
    escort_speed: Fraction,
    escort_deterrence: Fraction,
    escort_role: ShipRole,
    polity_tier: int,
    min_polity_tier: int,
    is_high_value_route: bool,
) -> bool:
    """判定護航艦是否符合「不拖速 ＋ 貨值風險成本」規則。"""
    if escort_speed < main_cargo_speed:
        return False
    if escort_deterrence <= 0:
        return False
    if escort_role is ShipRole.WARSHIP:
        if polity_tier < min_polity_tier:
            return False
        if not is_high_value_route:
            return False
    return True


class RivalFleetEvolver:
    """宿敵雙軌五船型造船與新隊自動成軍演化器（Python 參考實作）。"""

    def __init__(
        self,
        config: RivalTycoonConfig,
        *,
        rival_doctrines: Mapping[str, str],
        rival_home_ports: Mapping[str, str],
        rival_display_names: Mapping[str, str] | None = None,
        rival_starting_preset_id: str = "humble",
        rival_aggression: str = "standard",
        initial_fleet_created_ticks: Mapping[str, int] | None = None,
        difficulty_preset: str = "",
        trade_fleet_profile: str = "",
        industry_profile: str = "",
        politics_profile: str = "",
    ) -> None:
        self._config = config
        self._rival_doctrines: dict[str, str] = dict(rival_doctrines)
        self._rival_home_ports: dict[str, str] = dict(rival_home_ports)
        self._rival_display_names: dict[str, str] = dict(rival_display_names or {})
        self._starting_preset_id = rival_starting_preset_id
        self._aggression_id = (
            rival_aggression
            if rival_aggression in config.aggression_multipliers
            else config.default_rival_aggression
        )
        eff_tf = trade_fleet_profile
        if not eff_tf and not difficulty_preset and rival_aggression in ("gentle", "relaxed"):
            eff_tf = "relaxed"
        elif not eff_tf and not difficulty_preset and rival_aggression in config.trade_fleet_profiles:
            eff_tf = rival_aggression
        self._resolved_profile = resolve_rival_profile(
            config,
            difficulty_preset=difficulty_preset,
            trade_fleet=eff_tf,
            industry=industry_profile,
            politics=politics_profile,
        )
        self._difficulty_preset = self._resolved_profile.difficulty_preset
        self._trade_fleet_profile_id = self._resolved_profile.trade_fleet_id
        self._industry_profile_id = self._resolved_profile.industry_id
        self._politics_profile_id = self._resolved_profile.politics_id

        self._fleet_created_ticks: dict[str, int] = dict(initial_fleet_created_ticks or {})
        self._next_fleet_seq: dict[str, int] = {}
        self._last_new_fleet_day: dict[str, int] = {}
        self._initial_review_day_by_rival: dict[str, int] = {}
        self._rivals_with_ship_order: set[str] = set()
        self._load_samples: dict[str, list[int]] = {}  # fleet_id -> load_ratio_bps
        self._orders_placed_by_type: dict[str, int] = {}
        self._new_fleets_formed: int = 0
        self._track_a_orders: int = 0
        self._track_b_orders: int = 0

    @staticmethod
    def compute_deterministic_initial_review_day(
        world_seed: int,
        account_id: str,
        min_day: int,
        max_day: int,
    ) -> int:
        return compute_deterministic_initial_review_day(
            world_seed, account_id, min_day, max_day
        )

    @property
    def config(self) -> RivalTycoonConfig:
        return self._config

    @property
    def active_rival_ids(self) -> tuple[str, ...]:
        return tuple(sorted(self._rival_doctrines.keys()))

    @property
    def aggression_id(self) -> str:
        return self._aggression_id

    @property
    def starting_preset_id(self) -> str:
        return self._starting_preset_id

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
    def fleet_created_ticks(self) -> Mapping[str, int]:
        return self._fleet_created_ticks

    @property
    def telemetry(self) -> dict[str, Any]:
        return {
            "active_rivals": len(self._rival_doctrines),
            "starting_preset_id": self._starting_preset_id,
            "aggression_id": self._aggression_id,
            "difficulty_preset": self._difficulty_preset,
            "trade_fleet_profile": self._trade_fleet_profile_id,
            "industry_profile": self._industry_profile_id,
            "politics_profile": self._politics_profile_id,
            "orders_placed_by_type": dict(self._orders_placed_by_type),
            "new_fleets_formed": self._new_fleets_formed,
            "track_a_orders": self._track_a_orders,
            "track_b_orders": self._track_b_orders,
        }

    def display_name_of(self, trader_id: str) -> str:
        return self._rival_display_names.get(trader_id, trader_id)

    def doctrine_of(self, trader_id: str) -> str:
        return self._rival_doctrines.get(trader_id, "")

    def home_port_of(self, trader_id: str) -> str:
        return self._rival_home_ports.get(trader_id, "")

    def created_tick_of_fleet(self, fleet_id: str) -> int:
        return self._fleet_created_ticks.get(fleet_id, 0)

    def snapshot_state(self) -> dict[str, Any]:
        return {
            "rival_doctrines": dict(self._rival_doctrines),
            "rival_home_ports": dict(self._rival_home_ports),
            "rival_display_names": dict(self._rival_display_names),
            "starting_preset_id": self._starting_preset_id,
            "aggression_id": self._aggression_id,
            "difficulty_preset": self._difficulty_preset,
            "trade_fleet_profile": self._trade_fleet_profile_id,
            "industry_profile": self._industry_profile_id,
            "politics_profile": self._politics_profile_id,
            "fleet_created_ticks": dict(self._fleet_created_ticks),
            "next_fleet_seq": dict(self._next_fleet_seq),
            "last_new_fleet_day": dict(self._last_new_fleet_day),
            "initial_review_day_by_rival": dict(self._initial_review_day_by_rival),
            "rivals_with_ship_order": sorted(self._rivals_with_ship_order),
            "load_samples": {k: list(v) for k, v in self._load_samples.items()},
            "orders_placed_by_type": dict(self._orders_placed_by_type),
            "new_fleets_formed": self._new_fleets_formed,
            "track_a_orders": self._track_a_orders,
            "track_b_orders": self._track_b_orders,
        }

    def to_save_dict(self) -> dict[str, Any]:
        return self.snapshot_state()

    def restore_state(self, state: Mapping[str, Any] | None) -> None:
        if not state:
            return
        if "starting_preset_id" in state:
            self._starting_preset_id = str(state["starting_preset_id"])
        if "aggression_id" in state:
            self._aggression_id = str(state["aggression_id"])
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
        if isinstance(state.get("fleet_created_ticks"), Mapping):
            self._fleet_created_ticks = {
                str(k): int(v) for k, v in state["fleet_created_ticks"].items()
            }
        if isinstance(state.get("next_fleet_seq"), Mapping):
            self._next_fleet_seq = {
                str(k): int(v) for k, v in state["next_fleet_seq"].items()
            }
        if isinstance(state.get("last_new_fleet_day"), Mapping):
            self._last_new_fleet_day = {
                str(k): int(v) for k, v in state["last_new_fleet_day"].items()
            }
        if isinstance(state.get("initial_review_day_by_rival"), Mapping):
            self._initial_review_day_by_rival = {
                str(k): int(v) for k, v in state["initial_review_day_by_rival"].items()
            }
        else:
            self._initial_review_day_by_rival = {}
        raw_with_ord = state.get("rivals_with_ship_order")
        if isinstance(raw_with_ord, list):
            self._rivals_with_ship_order = {str(x) for x in raw_with_ord}
        else:
            # 向後相容舊存檔：若已建過新隊，視為已下過造船單
            self._rivals_with_ship_order = set(self._last_new_fleet_day.keys())
        if isinstance(state.get("load_samples"), Mapping):
            self._load_samples = {
                str(k): [int(x) for x in v]
                for k, v in state["load_samples"].items()
                if isinstance(v, list)
            }
        if isinstance(state.get("orders_placed_by_type"), Mapping):
            self._orders_placed_by_type = {
                str(k): int(v) for k, v in state["orders_placed_by_type"].items()
            }
        self._new_fleets_formed = int(state.get("new_fleets_formed", 0))
        self._track_a_orders = int(state.get("track_a_orders", 0))
        self._track_b_orders = int(state.get("track_b_orders", 0))

    def restore_save_dict(self, state: Mapping[str, Any] | None) -> None:
        self.restore_state(state)

    def _agg_profile(self) -> AggressionProfile:
        tf = self._resolved_profile.trade_fleet
        return AggressionProfile(
            surplus_req_bps=tf.surplus_req_bps,
            load_ratio_delta_bps=tf.load_ratio_delta_bps,
            new_fleet_cooldown_days=tf.new_fleet_cooldown_days,
        )

    def _record_daily_loads(self, world: MultiCityWorld) -> None:
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account.account_type is not AccountType.TRADER:
                continue
            tid = fl.owner_account.entity_id
            if tid not in self._rival_doctrines:
                continue
            cap = fl.total_cargo_capacity
            if cap <= 0:
                continue
            rem = fl.remaining_cargo_space(
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_space=world.config.default_good_cargo_space,
            )
            used = max(Fraction(0, 1), cap - rem)
            bps = int((used * Fraction(BPS_DENOM, 1)) // cap)
            arr = self._load_samples.setdefault(fl.fleet_id, [])
            arr.append(min(BPS_DENOM, max(0, bps)))
            if len(arr) > 30:
                del arr[:-30]

    def _claim_ready_orders(
        self, world: MultiCityWorld, day_index: int, tick_idx: int
    ) -> None:
        sb = world.shipbuilding_manager
        if sb is None or not sb.enabled:
            return
        from silver_sim.shipbuilding import ShipbuildingStatus

        for order in list(sb.list_orders(status=ShipbuildingStatus.READY_FOR_PICKUP)):
            if order.buyer_account.account_type is not AccountType.TRADER:
                continue
            tid = order.buyer_account.entity_id
            if tid not in self._rival_doctrines:
                continue
            target_fid = order.target_fleet_id
            if target_fid is not None:
                try:
                    fl = world.fleet_registry.get_fleet(target_fid)
                    if (
                        fl.status is FleetStatus.DOCKED
                        and fl.current_port_id == order.port_id
                        and not fl.is_repairing(tick_idx)
                        and len(fl.ships) < self._resolved_profile.trade_fleet.max_ships_per_fleet
                    ):
                        claim_res_a = sb.claim_order(
                            world=world,
                            order_id=order.order_id,
                            claimant_account=order.buyer_account,
                            target_fleet_id=target_fid,
                            current_day=day_index,
                            current_tick=tick_idx,
                        )
                        tai_a = getattr(world, "trader_ai_handler", None)
                        rec_fn_a = getattr(tai_a, "record_external_ship_claim", None) if tai_a is not None else None
                        if callable(rec_fn_a):
                            rec_fn_a(fl, str(claim_res_a.ship_id), int(claim_res_a.crew_assigned))
                        continue
                except Exception:
                    pass
                # 目標隊伍尚未返港且自完工（ready_day）起等超過 30 天時，先嘗試交給同港有空位之自有船隊；
                # 若仍無空隊且已達 max_fleets 總上限（含商業＋工業專線隊），絕不另組新隊突破上限。
                wait_base_day = order.ready_day if order.ready_day is not None else day_index
                if day_index - wait_base_day < 30:
                    continue
                claim_max_ships = max(1, int(self._resolved_profile.trade_fleet.max_ships_per_fleet))
                fallback_fl = None
                for cand_fl in sorted(world.fleet_registry.list_fleets(), key=lambda f: f.fleet_id):
                    if (
                        cand_fl.owner_account == order.buyer_account
                        and cand_fl.status is FleetStatus.DOCKED
                        and cand_fl.current_port_id == order.port_id
                        and not cand_fl.is_repairing(tick_idx)
                        and len(cand_fl.ships) < claim_max_ships
                    ):
                        fallback_fl = cand_fl
                        break
                if fallback_fl is not None:
                    try:
                        claim_res_fb = sb.claim_order(
                            world=world,
                            order_id=order.order_id,
                            claimant_account=order.buyer_account,
                            target_fleet_id=fallback_fl.fleet_id,
                            current_day=day_index,
                            current_tick=tick_idx,
                        )
                        tai_fb = getattr(world, "trader_ai_handler", None)
                        rec_fn_fb = getattr(tai_fb, "record_external_ship_claim", None) if tai_fb is not None else None
                        if callable(rec_fn_fb):
                            rec_fn_fb(fallback_fl, str(claim_res_fb.ship_id), int(claim_res_fb.crew_assigned))
                        continue
                    except Exception:
                        pass
                cur_fleet_count = sum(
                    1
                    for f_cnt in world.fleet_registry.list_fleets()
                    if f_cnt.owner_account == order.buyer_account
                )
                cash_now, _, _ = compute_rival_capital_guard(world, tid, self._config)
                tf_cap = self._resolved_profile.trade_fleet
                eff_max_fleets = (
                    tf_cap.max_fleets_wealthy
                    if cash_now >= self._config.wealthy_cash_threshold
                    else tf_cap.max_fleets_general
                )
                if cur_fleet_count >= eff_max_fleets:
                    continue

            seq = self._next_fleet_seq.get(tid, 2)
            new_fid = f"{tid}_fleet_{seq}"
            while new_fid in {f.fleet_id for f in world.fleet_registry.list_fleets()}:
                seq += 1
                new_fid = f"{tid}_fleet_{seq}"
            self._next_fleet_seq[tid] = seq + 1
            try:
                claim_res_b = sb.claim_order(
                    world=world,
                    order_id=order.order_id,
                    claimant_account=order.buyer_account,
                    target_fleet_id=None,
                    new_fleet_id=new_fid,
                    current_day=day_index,
                    current_tick=tick_idx,
                    home_port_id=order.port_id,
                )
                self._fleet_created_ticks[new_fid] = tick_idx
                self._last_new_fleet_day[tid] = day_index
                self._new_fleets_formed += 1
                if world.accounting_engine is not None:
                    world.accounting_engine.register_fleet_owner(
                        new_fid, order.buyer_account
                    )
                tai_b = getattr(world, "trader_ai_handler", None)
                rec_fn_b = getattr(tai_b, "record_external_ship_claim", None) if tai_b is not None else None
                if callable(rec_fn_b):
                    new_fl = world.fleet_registry.get_fleet(new_fid)
                    rec_fn_b(new_fl, str(claim_res_b.ship_id), int(claim_res_b.crew_assigned))
            except Exception:
                continue

    def _known_shipyard_context(
        self, world: MultiCityWorld, trader_id: str
    ) -> tuple[set[str], set[str], dict[str, Any]]:
        """嚴守非全知：僅含母港、自家商棧港、停靠船隊港與 BrokerIntel owner_ledger 已探明港。"""
        valid_ports = set(world.sea_chart.list_port_ids())
        live_ports: set[str] = set()
        known_ports: set[str] = set()
        legal_snaps: dict[str, Any] = {}
        hp = self._rival_home_ports.get(trader_id, "")
        if hp and hp in valid_ports:
            live_ports.add(hp)
            known_ports.add(hp)
        acct = AccountId(AccountType.TRADER, trader_id)
        for cid in world.list_city_ids():
            if cid in valid_ports and world.get_trader_warehouse(cid, trader_id) is not None:
                live_ports.add(cid)
                known_ports.add(cid)
        for fl in world.fleet_registry.list_fleets():
            if fl.owner_account == acct and fl.status is FleetStatus.DOCKED and fl.current_port_id:
                if fl.current_port_id in valid_ports:
                    live_ports.add(fl.current_port_id)
                    known_ports.add(fl.current_port_id)
        intel_hook = getattr(world, "_intel_sync_hook", None) or getattr(world, "intel_sync_hook", None)
        snap_fn = getattr(intel_hook, "owner_ledger_snapshot", None) if intel_hook is not None else None
        if callable(snap_fn):
            ledger_map = snap_fn(acct)
            for cid, snap in ledger_map.items():
                if (
                    cid in valid_ports
                    and getattr(snap, "observed_tick", 0) > 0
                    and not getattr(snap, "is_unknown_fallback", False)
                ):
                    known_ports.add(cid)
                    legal_snaps[cid] = snap
        return known_ports, live_ports, legal_snaps

    def _material_fulfillment_info(
        self,
        world: MultiCityWorld,
        port_id: str,
        physical_materials: Sequence[tuple[str, Any]],
        live_ports: set[str],
        legal_snaps: Mapping[str, Any],
    ) -> tuple[int, bool, int]:
        if not physical_materials:
            return PERCENT_SCALE, False, PERCENT_SCALE
        city_wh = None
        if port_id in live_ports:
            city_wh = world.get_city(port_id).city_warehouse
        snap = legal_snaps.get(port_id)
        pct_sum = 0
        count = 0
        has_active_cannons = False
        cannons_pct = PERCENT_SCALE
        for gid, req_qty in physical_materials:
            req_raw = int(req_qty.raw)
            if req_raw <= 0:
                continue
            have_raw = 0
            if city_wh is not None:
                have_raw = int(city_wh.quantity_of(gid).raw)
            elif snap is not None and callable(getattr(snap, "stock_of", None)):
                q_snap = snap.stock_of(gid)
                have_raw = int(q_snap.raw if hasattr(q_snap, "raw") else q_snap)
            mat_pct = min(PERCENT_SCALE, (max(0, have_raw) * PERCENT_SCALE) // req_raw)
            pct_sum += mat_pct
            count += 1
            if gid == CANNONS_GOOD_ID:
                has_active_cannons = True
                cannons_pct = mat_pct
        if count <= 0:
            return PERCENT_SCALE, False, PERCENT_SCALE
        return pct_sum // count, has_active_cannons, cannons_pct

    def _choose_best_ship_and_port(
        self,
        world: MultiCityWorld,
        *,
        trader_id: str,
        cash_frac: Fraction,
        owned_types: set[str],
        prefer_shallow: bool,
        allow_escort_for_fleet_speed: Fraction | None,
        budget_frac: Fraction,
        day_index: int,
        allowed_port_ids: set[str] | None = None,
    ) -> tuple[str, str] | None:
        _ = day_index
        sb = world.shipbuilding_manager
        if sb is None or not sb.enabled:
            return None
        doc = self._rival_doctrines.get(trader_id, "bulk_lifeline")
        affinities = self._config.doctrine_ship_affinity.get(
            doc, self._config.doctrine_ship_affinity.get("bulk_lifeline", {})
        )
        home_port = self._rival_home_ports.get(trader_id, "")
        acct = AccountId(AccountType.TRADER, trader_id)

        if self._config.merchant_ship_types:
            candidates_types: list[str] = list(self._config.merchant_ship_types)
        else:
            candidates_types = sorted(
                sid for sid, sp in sb.ship_types.items() if sp.is_ai_trade_ship and sp.buildable
            )
        # 若為既有高價值快船／深水幹線隊且商引達二階，可把不拖速之護航戰艦納入候選評分
        if (
            allow_escort_for_fleet_speed is not None
            and cash_frac >= self._config.escort_high_value_cash_threshold
        ):
            for sid, sp in sorted(sb.ship_types.items()):
                if (
                    sp.ship_role is ShipRole.WARSHIP
                    and sp.buildable
                    and sp.speed_cells_per_tick >= allow_escort_for_fleet_speed
                    and sid not in candidates_types
                ):
                    candidates_types.append(sid)

        known_ports, live_ports, legal_snaps = self._known_shipyard_context(world, trader_id)
        if allowed_port_ids:
            scoped_ports = sorted(known_ports & allowed_port_ids)
            port_ids = scoped_ports if scoped_ports else sorted(known_ports)
        else:
            port_ids = sorted(known_ports)
        if not port_ids:
            return None

        has_best = False
        best_score = 0
        best_tie_hash = 0
        best_pick: tuple[str, str] | None = None
        is_track_a = allow_escort_for_fleet_speed is not None
        target_draft = DRAFT_SHALLOW if prefer_shallow else DRAFT_DEEP
        pg = getattr(world, "polity_governance", None)

        for st_id in candidates_types:
            st_spec = sb.ship_types.get(st_id)
            if st_spec is None or not st_spec.buildable:
                continue
            if st_spec.reference_price > budget_frac:
                continue
            st_draft = st_spec.draft_class.value
            for pid in port_ids:
                try:
                    fac = sb.facility_of(pid)
                except Exception:
                    continue
                active_orders = sb.active_order_count_for_port(pid)
                if active_orders >= fac.max_active_orders(sb.config):
                    continue
                hl = world.harbor_lighterage_manager
                if hl is not None:
                    h_depth = hl.harbor_depth_of(pid)
                else:
                    from silver_sim.harbor_lighterage import HarborDepth
                    h_depth = HarborDepth.DEEP
                gov_prio, fee_mult = (
                    pg.governor_shipyard_terms(pid, acct)
                    if pg is not None and pg.enabled
                    else (False, Fraction(1, 1))
                )
                try:
                    q = sb.quote_order(
                        port_id=pid,
                        ship_type_id=st_id,
                        harbor_depth=h_depth,
                        is_governor_priority=gov_prio,
                        cash_fee_multiplier=fee_mult,
                    )
                except Exception:
                    continue
                if not q.eligible:
                    continue
                if st_spec.ship_role is ShipRole.WARSHIP:
                    if allow_escort_for_fleet_speed is None:
                        continue
                    tier = pg.standing_tier_for_city(acct, pid) if (pg is not None and pg.enabled) else 0
                    if not score_escort_candidate(
                        main_cargo_speed=allow_escort_for_fleet_speed,
                        escort_speed=st_spec.speed_cells_per_tick,
                        escort_deterrence=st_spec.deterrence_rating,
                        escort_role=st_spec.ship_role,
                        polity_tier=tier,
                        min_polity_tier=self._config.escort_min_polity_tier,
                        is_high_value_route=True,
                    ):
                        continue
                    score = 165
                else:
                    score = affinities.get(st_id, 100)
                    # 水深適配加成（Track A 額外懲罰混編不同吃水等級）
                    if prefer_shallow and st_draft == DRAFT_SHALLOW:
                        score += 35
                    elif not prefer_shallow and st_draft == DRAFT_DEEP:
                        score += 35
                    if is_track_a and st_draft != target_draft:
                        score -= TRACK_A_DRAFT_MISMATCH_PENALTY
                    # 尚未持有之船型多樣性大幅加分（驅動五種商船自然百花齊放）
                    if st_id not in owned_types:
                        score += int((score * self._config.diversity_unowned_bonus_bps) // BPS_DENOM)
                        # 對全球尚未大量建造之船型提供溫和輪替加成
                        already_ordered = self._orders_placed_by_type.get(st_id, 0)
                        score += max(0, 90 - already_ordered * 20)
                    if (
                        cash_frac >= self._config.wealthy_cash_threshold
                        and st_draft == DRAFT_DEEP
                        and st_spec.cargo_capacity >= self._config.wealthy_preferred_min_cargo_capacity
                    ):
                        score += 30
                if pid == home_port:
                    score += 12
                score -= self._config.shipyard_queue_penalty_per_order * active_orders
                fulfillment_pct, has_active_cannons, cannons_pct = self._material_fulfillment_info(
                    world, pid, q.physical_materials, live_ports, legal_snaps
                )
                score += (self._config.shipyard_material_full_bonus * fulfillment_pct) // PERCENT_SCALE
                if (
                    (st_draft == DRAFT_DEEP or has_active_cannons)
                    and fulfillment_pct < self._config.shipyard_light_fallback_material_threshold_pct
                ) or (
                    has_active_cannons
                    and cannons_pct < self._config.shipyard_light_fallback_material_threshold_pct
                ):
                    score -= HEAVY_SHIP_SCARCE_MATERIAL_PENALTY
                tie_hash = _deterministic_str_hash(f"{trader_id}|{pid}")
                is_better = False
                if not has_best:
                    is_better = True
                elif score > best_score:
                    is_better = True
                elif score == best_score and best_pick is not None:
                    if tie_hash < best_tie_hash:
                        is_better = True
                    elif tie_hash == best_tie_hash and (pid, st_id) < best_pick:
                        is_better = True
                if is_better:
                    has_best = True
                    best_score = score
                    best_tie_hash = tie_hash
                    best_pick = (pid, st_id)
        return best_pick

    def on_day_end(self, world: MultiCityWorld, day_index: int, tick_idx: int) -> None:
        if not self._config.enabled:
            return
        self._record_daily_loads(world)
        self._claim_ready_orders(world, day_index, tick_idx)

        tf = self._resolved_profile.trade_fleet
        review_interval = tf.fleet_review_interval_days
        if review_interval <= 0:
            return
        sb = world.shipbuilding_manager
        if sb is None or not sb.enabled:
            return

        agg = self._agg_profile()
        min_load_bps = max(
            1000,
            min(
                9800,
                int(self._config.add_ship_min_load_ratio * BPS_DENOM)
                + agg.load_ratio_delta_bps,
            ),
        )
        surplus_req = (
            self._config.new_fleet_min_retained_surplus
            * Fraction(agg.surplus_req_bps, BPS_DENOM)
        )
        reserve = self._config.working_capital_reserve

        all_fleets = list(world.fleet_registry.list_fleets())
        max_orders_review = max(1, tf.max_orders_per_review)
        max_ships_per_fleet = max(1, tf.max_ships_per_fleet)

        def _try_place_track_a(
            tid: str,
            acct: AccountId,
            fl: Any,
            owned_types: set[str],
            cash_frac: Fraction,
            budget_frac: Fraction,
        ) -> tuple[bool, Fraction, Fraction]:
            if len(fl.ships) >= max_ships_per_fleet:
                return False, cash_frac, budget_frac
            if sb.open_orders_for_fleet_count(fl.fleet_id) >= sb.config.max_concurrent_orders_per_fleet:
                return False, cash_frac, budget_frac
            samples = self._load_samples.get(fl.fleet_id, [])
            if not samples:
                return False, cash_frac, budget_frac
            avg_bps = sum(samples) // len(samples)
            if avg_bps < min_load_bps:
                return False, cash_frac, budget_frac
            min_spd = min(s.ship_type.speed_cells_per_tick for s in fl.ships)
            has_shallow = any(s.ship_type.draft_class.value == DRAFT_SHALLOW for s in fl.ships)
            liner_ports: set[str] | None = None
            get_ar_fn = getattr(world, "get_player_auto_route", None)
            if callable(get_ar_fn):
                ar = get_ar_fn(fl.fleet_id)
                if ar is not None and getattr(ar, "enabled", False):
                    stop_pids = {str(st.port_id) for st in getattr(ar, "stops", ())}
                    if stop_pids:
                        liner_ports = stop_pids
            pick_a = self._choose_best_ship_and_port(
                world,
                trader_id=tid,
                cash_frac=cash_frac,
                owned_types=owned_types,
                prefer_shallow=has_shallow,
                allow_escort_for_fleet_speed=min_spd,
                budget_frac=budget_frac,
                day_index=day_index,
                allowed_port_ids=liner_ports,
            )
            if pick_a is None:
                return False, cash_frac, budget_frac
            port_id, st_id = pick_a
            pg_a = getattr(world, "polity_governance", None)
            gov_prio_a, fee_mult_a = (
                pg_a.governor_shipyard_terms(port_id, acct)
                if pg_a is not None and pg_a.enabled
                else (False, Fraction(1, 1))
            )
            try:
                sb.place_order(
                    world=world,
                    port_id=port_id,
                    buyer_account=acct,
                    ship_type_id=st_id,
                    target_fleet_id=fl.fleet_id,
                    approved_day=day_index,
                    enforce_concurrent_limits=True,
                    max_ships_per_fleet=max_ships_per_fleet,
                    is_governor_priority=gov_prio_a,
                    cash_fee_multiplier=fee_mult_a,
                )
                self._orders_placed_by_type[st_id] = (
                    self._orders_placed_by_type.get(st_id, 0) + 1
                )
                self._track_a_orders += 1
                self._rivals_with_ship_order.add(tid)
                owned_types.add(st_id)
                new_cash, new_floor, new_budget = compute_rival_capital_guard(
                    world, tid, self._config
                )
                return True, new_cash, new_budget
            except Exception:
                return False, cash_frac, budget_frac

        director = getattr(world, "rival_tycoon_director", None)
        max_per_trader = min(
            sb.config.max_concurrent_orders_per_trader,
            self._config.max_concurrent_shipbuilding_orders_per_rival,
        )
        init_min_day = max(0, int(tf.initial_fleet_review_min_day_min))
        init_max_day = max(0, int(tf.initial_fleet_review_min_day_max))
        world_seed = int(getattr(world, "world_seed", 0))
        from silver_sim.shipbuilding import ShipbuildingStatus

        open_statuses = (
            ShipbuildingStatus.PENDING,
            ShipbuildingStatus.GATHERING_MATERIALS,
            ShipbuildingStatus.WAITING_SLIPWAY,
            ShipbuildingStatus.BUILDING,
            ShipbuildingStatus.READY_FOR_PICKUP,
        )
        for tid in self.active_rival_ids:
            if init_max_day > 0:
                if tid not in self._initial_review_day_by_rival:
                    self._initial_review_day_by_rival[tid] = (
                        compute_deterministic_initial_review_day(
                            world_seed, tid, init_min_day, init_max_day
                        )
                    )
                init_day = self._initial_review_day_by_rival[tid]
                if tid not in self._rivals_with_ship_order and day_index < init_day:
                    continue
                if (day_index - init_day) % review_interval != 0:
                    continue
            else:
                # 舊設定無首輪緩衝區間時，沿用確定性錯開公式避免同日擠爆造船廠
                if (day_index + (_deterministic_str_hash(tid) % review_interval)) % review_interval != 0:
                    continue
            if director is not None and director.is_investment_paused(tid):
                continue
            acct = AccountId(AccountType.TRADER, tid)
            if sb.open_orders_for_owner_count(acct) >= max_per_trader:
                continue
            cash, reserve, budget = compute_rival_capital_guard(world, tid, self._config)
            if budget <= 0:
                continue
            trader_fleets = [
                f for f in all_fleets if f.owner_account == acct
            ]
            if not trader_fleets:
                continue
            trader_fleets.sort(key=lambda f: f.fleet_id)

            owned_types: set[str] = set()
            for fl in trader_fleets:
                for sh in fl.ships:
                    owned_types.add(sh.ship_type.ship_type_id)

            orders_this_review = 0

            # 1) 優先執行軌道 B（保留盈餘另開新隊）：統一計入自由隊、商業／工業專線隊及在造新隊訂單
            max_fleets = (
                tf.max_fleets_wealthy
                if cash >= self._config.wealthy_cash_threshold
                else tf.max_fleets_general
            )
            pending_new_fleet_orders = sum(
                1
                for o in sb.list_orders(buyer_account=acct)
                if o.status in open_statuses and o.target_fleet_id is None
            )
            last_new_d = self._last_new_fleet_day.get(tid, -999)
            if (
                orders_this_review < max_orders_review
                and sb.open_orders_for_owner_count(acct) < max_per_trader
                and (len(trader_fleets) + pending_new_fleet_orders) < max_fleets
                and budget >= surplus_req
                and (day_index - last_new_d) >= agg.new_fleet_cooldown_days
            ):
                home_p = self._rival_home_ports.get(tid, "")
                hl = world.harbor_lighterage_manager
                hp_depth = (
                    hl.harbor_depth_of(home_p).value
                    if (hl is not None and home_p in world.list_city_ids())
                    else DRAFT_DEEP
                )
                pick_b = self._choose_best_ship_and_port(
                    world,
                    trader_id=tid,
                    cash_frac=cash,
                    owned_types=owned_types,
                    prefer_shallow=(hp_depth == DRAFT_SHALLOW),
                    allow_escort_for_fleet_speed=None,
                    budget_frac=budget,
                    day_index=day_index,
                )
                if pick_b is not None:
                    port_id, st_id = pick_b
                    pg_b = getattr(world, "polity_governance", None)
                    gov_prio_b, fee_mult_b = (
                        pg_b.governor_shipyard_terms(port_id, acct)
                        if pg_b is not None and pg_b.enabled
                        else (False, Fraction(1, 1))
                    )
                    try:
                        sb.place_order(
                            world=world,
                            port_id=port_id,
                            buyer_account=acct,
                            ship_type_id=st_id,
                            target_fleet_id=None,
                            approved_day=day_index,
                            enforce_concurrent_limits=True,
                            max_ships_per_fleet=max_ships_per_fleet,
                            is_governor_priority=gov_prio_b,
                            cash_fee_multiplier=fee_mult_b,
                        )
                        self._orders_placed_by_type[st_id] = (
                            self._orders_placed_by_type.get(st_id, 0) + 1
                        )
                        self._track_b_orders += 1
                        self._rivals_with_ship_order.add(tid)
                        self._last_new_fleet_day[tid] = day_index
                        owned_types.add(st_id)
                        orders_this_review += 1
                        cash, reserve, budget = compute_rival_capital_guard(
                            world, tid, self._config
                        )
                    except Exception:
                        pass

            # 2) 軌道 A：未開新隊或仍有額度時，優先對船數較少且同吃水適配之滿載船隊加船擴容
            for fl in trader_fleets:
                if orders_this_review >= max_orders_review:
                    break
                if sb.open_orders_for_owner_count(acct) >= max_per_trader:
                    break
                if budget <= 0:
                    break
                ok_a, cash, budget = _try_place_track_a(
                    tid, acct, fl, owned_types, cash, budget
                )
                if ok_a:
                    orders_this_review += 1
