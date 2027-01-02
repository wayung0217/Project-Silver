"""L2 商會戰略顧問模組（純函數、無狀態、零副作用、玩家與 AI 100% 規則對等）。

設計原則（docs/design/economy_v11.md §7.3, §11.G）：
1. 完全與 World 解耦：不持有 World、Ledger 或 Fleet 實例，不修改任何遊戲狀態。
2. 玩家對等介面：未來玩家開啟「商會航線參謀面板」輸入自身牙行快照即可取得相同 FleetMandate。
3. 唯讀純代數估價與快取復用：借重 CityMarketIntel / FiveBandPriceModel 唯讀浮點快取極簡週檢耗時；私帳記憶介面仍保留精確 Fraction。
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping, Set as AbstractSet
from dataclasses import dataclass, field
from enum import Enum
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.fixed_point import Quantity
from silver_sim.pricing import FiveBandPriceModel, PriceBand
from silver_sim.sea_chart import compute_voyage_ticks

if TYPE_CHECKING:
    from silver_sim.trader_ai import CityMarketIntel


class MerchantArchetype(str, Enum):
    """商號公開流派（影響顧問距離衰減與貨類偏好，不改變實體成交價）。"""

    REGIONAL_STAPLE = "regional_staple"
    TRUNK_MERCHANT = "trunk_merchant"
    VENTURE_ARBITRAGEUR = "venture_arbitrageur"


class MandateRole(str, Enum):
    """顧問核發給旗下船隊的戰略委任角色。"""

    STAPLE_FEEDER_LOOP = "staple_feeder_loop"
    TRUNK_TRADE_LOOP = "trunk_trade_loop"
    OPPORTUNIST_ROAMER = "opportunist_roamer"


@dataclass(frozen=True)
class TraderAdvisorConfig:
    """L2 散商戰略顧問設定參數（全部集中於 data/economy_rules.json，零 magic number）。"""

    enabled: bool = False
    enable_liner_loops: bool = True
    enable_archetypes: bool = True
    enable_burn_memory: bool = True
    enable_staple_feeder_bonus: bool = True
    enable_mandate_hysteresis: bool = True
    enable_liner_circuit_breaker: bool = True
    review_interval_days: int = 7
    mandate_switch_hysteresis_ratio: Fraction = Fraction(6, 5)
    emergency_replan_cooldown_days: int = 3
    broken_loop_replan_delay_ticks: int = 12
    broken_consecutive_unprofitable_legs: int = 2
    roamer_exact_shortlist_size: int = 3
    distance_exponent_by_archetype: Mapping[MerchantArchetype, Fraction] = field(
        default_factory=lambda: {
            MerchantArchetype.REGIONAL_STAPLE: Fraction(6, 5),
            MerchantArchetype.TRUNK_MERCHANT: Fraction(1, 1),
            MerchantArchetype.VENTURE_ARBITRAGEUR: Fraction(9, 10),
        }
    )
    staple_score_multiplier_by_archetype: Mapping[MerchantArchetype, Fraction] = field(
        default_factory=lambda: {
            MerchantArchetype.REGIONAL_STAPLE: Fraction(5, 4),
            MerchantArchetype.TRUNK_MERCHANT: Fraction(1, 1),
            MerchantArchetype.VENTURE_ARBITRAGEUR: Fraction(1, 1),
        }
    )
    trunk_specialty_multiplier_by_archetype: Mapping[MerchantArchetype, Fraction] = (
        field(
            default_factory=lambda: {
                MerchantArchetype.REGIONAL_STAPLE: Fraction(1, 1),
                MerchantArchetype.TRUNK_MERCHANT: Fraction(6, 5),
                MerchantArchetype.VENTURE_ARBITRAGEUR: Fraction(1, 1),
            }
        )
    )
    urgent_shortage_multiplier_by_archetype: Mapping[MerchantArchetype, Fraction] = (
        field(
            default_factory=lambda: {
                MerchantArchetype.REGIONAL_STAPLE: Fraction(1, 1),
                MerchantArchetype.TRUNK_MERCHANT: Fraction(1, 1),
                MerchantArchetype.VENTURE_ARBITRAGEUR: Fraction(5, 4),
            }
        )
    )
    staple_feeder_low_stock_days: Fraction = Fraction(15, 1)
    home_staple_deficit_stock_days: Fraction = Fraction(5, 1)
    home_staple_recovery_stock_days: Fraction = Fraction(10, 1)
    home_staple_self_rescue_bonus: Fraction = Fraction(1, 1)
    staple_feeder_bonus_multiplier: Fraction = Fraction(3, 2)
    max_triangle_loops_per_anchor: int = 30
    triangle_neighbor_pool_size: int = 8
    triangle_min_complementary_legs: int = 2
    max_focus_goods_per_mandate: int = 4
    liner_fleet_ratio: Fraction = Fraction(7, 10)
    score_scale: int = 100
    burn_memory_horizon_days: int = 14
    burn_realization_threshold: Fraction = Fraction(3, 10)
    burn_initial_discount_ratio: Fraction = Fraction(65, 100)
    algebraic_dest_depth_days: Fraction = Fraction(4, 1)
    ticks_per_day: int = 24
    port_min_stay_ticks: int = 8
    min_voyage_ticks: int = 1
    default_good_cargo_space: Fraction = Fraction(1, 1)
    per_good_cargo_spaces: Mapping[str, Fraction] = field(default_factory=dict)
    staple_good_ids: frozenset[str] = field(default_factory=frozenset)
    prefer_shallow_draft_for_feeder: bool = False
    _ticks_per_day_f: float = field(init=False, repr=False, compare=False)
    _staple_feeder_low_stock_days_f: float = field(init=False, repr=False, compare=False)
    _algebraic_dest_depth_days_f: float = field(init=False, repr=False, compare=False)
    _default_good_cargo_space_f: float = field(init=False, repr=False, compare=False)
    _burn_initial_discount_ratio_f: float = field(init=False, repr=False, compare=False)
    _staple_feeder_bonus_multiplier_f: float = field(init=False, repr=False, compare=False)
    _per_good_cargo_spaces_f: dict[str, float] = field(init=False, repr=False, compare=False)
    _distance_exponent_f: dict[MerchantArchetype, float] = field(init=False, repr=False, compare=False)
    _staple_score_mult_f: dict[MerchantArchetype, float] = field(init=False, repr=False, compare=False)
    _trunk_specialty_mult_f: dict[MerchantArchetype, float] = field(init=False, repr=False, compare=False)
    _urgent_shortage_mult_f: dict[MerchantArchetype, float] = field(init=False, repr=False, compare=False)

    def __post_init__(self) -> None:
        for flag_name in (
            "enabled",
            "enable_liner_loops",
            "enable_archetypes",
            "enable_burn_memory",
            "enable_staple_feeder_bonus",
            "enable_mandate_hysteresis",
            "enable_liner_circuit_breaker",
            "prefer_shallow_draft_for_feeder",
        ):
            if not isinstance(getattr(self, flag_name), bool):
                raise ValueError(f"{flag_name} must be bool")
        if self.review_interval_days < 1:
            raise ValueError("review_interval_days must be >= 1")
        if self.mandate_switch_hysteresis_ratio < 1:
            raise ValueError("mandate_switch_hysteresis_ratio must be >= 1")
        if self.emergency_replan_cooldown_days < 0:
            raise ValueError("emergency_replan_cooldown_days must be >= 0")
        if self.broken_loop_replan_delay_ticks < 0:
            raise ValueError("broken_loop_replan_delay_ticks must be >= 0")
        if self.broken_consecutive_unprofitable_legs < 1:
            raise ValueError("broken_consecutive_unprofitable_legs must be >= 1")
        if self.roamer_exact_shortlist_size < 1:
            raise ValueError("roamer_exact_shortlist_size must be >= 1")
        if self.staple_feeder_low_stock_days < 0:
            raise ValueError("staple_feeder_low_stock_days must be >= 0")
        if self.home_staple_deficit_stock_days < 0:
            raise ValueError("home_staple_deficit_stock_days must be >= 0")
        if self.home_staple_recovery_stock_days < 0:
            raise ValueError("home_staple_recovery_stock_days must be >= 0")
        if self.home_staple_recovery_stock_days < self.home_staple_deficit_stock_days:
            raise ValueError(
                "home_staple_recovery_stock_days must be >= home_staple_deficit_stock_days"
            )
        if self.home_staple_self_rescue_bonus < 1:
            raise ValueError("home_staple_self_rescue_bonus must be >= 1")
        if self.staple_feeder_bonus_multiplier < 1:
            raise ValueError("staple_feeder_bonus_multiplier must be >= 1")
        if self.max_triangle_loops_per_anchor < 0:
            raise ValueError("max_triangle_loops_per_anchor must be >= 0")
        if self.triangle_neighbor_pool_size < 1:
            raise ValueError("triangle_neighbor_pool_size must be >= 1")
        if not (1 <= self.triangle_min_complementary_legs <= 3):
            raise ValueError("triangle_min_complementary_legs must be in [1, 3]")
        if self.max_focus_goods_per_mandate < 1:
            raise ValueError("max_focus_goods_per_mandate must be >= 1")
        if not (0 <= self.liner_fleet_ratio <= 1):
            raise ValueError("liner_fleet_ratio must be in [0, 1]")
        if self.score_scale < 1:
            raise ValueError("score_scale must be >= 1")
        if self.burn_memory_horizon_days < 1:
            raise ValueError("burn_memory_horizon_days must be >= 1")
        if not (0 <= self.burn_realization_threshold <= 1):
            raise ValueError("burn_realization_threshold must be in [0, 1]")
        if not (0 <= self.burn_initial_discount_ratio <= 1):
            raise ValueError("burn_initial_discount_ratio must be in [0, 1]")
        if self.algebraic_dest_depth_days <= 0:
            raise ValueError("algebraic_dest_depth_days must be > 0")
        if self.ticks_per_day < 1 or self.port_min_stay_ticks < 0 or self.min_voyage_ticks < 1:
            raise ValueError("invalid time configuration")
        if self.default_good_cargo_space <= 0:
            raise ValueError("default_good_cargo_space must be > 0")
        for arch in MerchantArchetype:
            if arch not in self.distance_exponent_by_archetype:
                raise ValueError(f"missing distance_exponent_by_archetype[{arch.value}]")
            if self.distance_exponent_by_archetype[arch] <= 0:
                raise ValueError("distance_exponent must be > 0")
            for map_name in (
                "staple_score_multiplier_by_archetype",
                "trunk_specialty_multiplier_by_archetype",
                "urgent_shortage_multiplier_by_archetype",
            ):
                mp = getattr(self, map_name)
                if arch not in mp or mp[arch] <= 0:
                    raise ValueError(f"invalid {map_name}[{arch.value}]")
        object.__setattr__(self, "_ticks_per_day_f", float(self.ticks_per_day))
        object.__setattr__(
            self, "_staple_feeder_low_stock_days_f", float(self.staple_feeder_low_stock_days)
        )
        object.__setattr__(
            self, "_algebraic_dest_depth_days_f", float(self.algebraic_dest_depth_days)
        )
        object.__setattr__(
            self, "_default_good_cargo_space_f", float(self.default_good_cargo_space)
        )
        object.__setattr__(
            self, "_burn_initial_discount_ratio_f", float(self.burn_initial_discount_ratio)
        )
        object.__setattr__(
            self, "_staple_feeder_bonus_multiplier_f", float(self.staple_feeder_bonus_multiplier)
        )
        object.__setattr__(
            self,
            "_per_good_cargo_spaces_f",
            {gid: float(sp) for gid, sp in self.per_good_cargo_spaces.items()},
        )
        object.__setattr__(
            self,
            "_distance_exponent_f",
            {arch: float(val) for arch, val in self.distance_exponent_by_archetype.items()},
        )
        object.__setattr__(
            self,
            "_staple_score_mult_f",
            {
                arch: float(val)
                for arch, val in self.staple_score_multiplier_by_archetype.items()
            },
        )
        object.__setattr__(
            self,
            "_trunk_specialty_mult_f",
            {
                arch: float(val)
                for arch, val in self.trunk_specialty_multiplier_by_archetype.items()
            },
        )
        object.__setattr__(
            self,
            "_urgent_shortage_mult_f",
            {
                arch: float(val)
                for arch, val in self.urgent_shortage_multiplier_by_archetype.items()
            },
        )


@dataclass(frozen=True)
class FleetProfile:
    """傳入顧問的純資料船隊規格摘要（不含 World／Fleet 參考）。"""

    fleet_id: str
    home_port_id: str | None
    bound_to_home_port: bool
    current_or_dest_port_id: str
    cargo_capacity: Fraction
    speed_cells_per_tick: Fraction
    has_deep_draft_ship: bool = False
    deep_draft_cargo_capacity: Fraction = Fraction(0)


@dataclass(frozen=True)
class FleetBurnRecord:
    """自家船隊在特定港口銷售特定貨物遭遇砸價虧損之私帳記憶。"""

    port_id: str
    good_id: str
    last_burn_tick: int
    severity: Fraction = Fraction(1, 1)


@dataclass(frozen=True)
class MerchantTradeMemoryView:
    """單一商會之自家交易踩坑私帳唯讀檢視。"""

    records_by_key: Mapping[tuple[str, str], FleetBurnRecord] = field(
        default_factory=dict
    )

    def burn_multiplier(
        self,
        port_id: str,
        good_id: str,
        *,
        current_tick: int,
        config: TraderAdvisorConfig,
    ) -> Fraction:
        if not config.enable_burn_memory:
            return Fraction(1, 1)
        rec = self.records_by_key.get((port_id, good_id))
        if rec is None:
            return Fraction(1, 1)
        age_ticks = current_tick - rec.last_burn_tick
        if age_ticks < 0:
            return Fraction(1, 1)
        horizon_ticks = config.burn_memory_horizon_days * config.ticks_per_day
        if age_ticks >= horizon_ticks:
            return Fraction(1, 1)
        floor_ratio = Fraction(1, 1) - (
            Fraction(1, 1) - config.burn_initial_discount_ratio
        ) * rec.severity
        if floor_ratio < 0:
            floor_ratio = Fraction(0)
        if floor_ratio >= 1:
            return Fraction(1, 1)
        recovery = Fraction(age_ticks, horizon_ticks)
        return floor_ratio + (Fraction(1, 1) - floor_ratio) * recovery


@dataclass(frozen=True)
class PortSupplyDemandProfile:
    """單一港口供需提煉摘要（步驟 1 產出）。"""

    city_id: str
    surplus_goods: frozenset[str]
    deficit_goods: frozenset[str]
    staple_deficit_goods: frozenset[str]
    urgent_buy_order_goods: frozenset[str]
    glut_specialty_goods: frozenset[str] = frozenset()


@dataclass(frozen=True)
class FleetMandate:
    """商會戰略顧問層對船長執行層的唯一輸出契約。"""

    fleet_id: str
    role: MandateRole
    loop_ports: tuple[str, ...]
    focus_goods: tuple[str, ...]
    issued_tick: int
    expected_daily_score: int
    reason_tag: str
    home_rescue_goods: tuple[str, ...] = ()


def _round_half_up_ratio(numerator: int, ratio: Fraction) -> int:
    prod = Fraction(numerator, 1) * ratio
    return (prod.numerator * 2 + prod.denominator) // (2 * prod.denominator)


def _band_five_band_float(
    price_model: FiveBandPriceModel,
    good_id: str,
    stock_f: float,
    cons_ref_f: float,
    *,
    is_specialty: bool,
    band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
) -> PriceBand:
    """僅透過 FiveBandPriceModel 預計算邊界以 O(1) 估算價位燈號。"""
    bounds_key = (good_id, is_specialty)
    bounds = band_bounds_cache.get(bounds_key) if band_bounds_cache is not None else None
    if bounds is None:
        bounds = price_model.band_bounds_float(good_id, is_specialty=is_specialty)
        if band_bounds_cache is not None:
            band_bounds_cache[bounds_key] = bounds
    d1, d2_low, d2_high, d3, _ = bounds

    if cons_ref_f <= 0.0:
        return PriceBand.BAND_4_GLUT

    d = stock_f / cons_ref_f
    if d < d1:
        return PriceBand.BAND_0_CRITICAL
    if d < d2_low:
        return PriceBand.BAND_1_SHORTAGE
    if d <= d2_high:
        return PriceBand.BAND_2_EQUILIBRIUM
    if d <= d3:
        return PriceBand.BAND_3_SURPLUS
    return PriceBand.BAND_4_GLUT


def _eval_five_band_float(
    price_model: FiveBandPriceModel,
    good_id: str,
    stock_f: float,
    cons_ref_f: float,
    *,
    is_specialty: bool,
    band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
) -> tuple[float, PriceBand]:
    """透過 FiveBandPriceModel 浮點折點快取以 O(1) 估算點價與價位燈號。"""
    bounds_key = (good_id, is_specialty)
    bounds = band_bounds_cache.get(bounds_key) if band_bounds_cache is not None else None
    if bounds is None:
        bounds = price_model.band_bounds_float(good_id, is_specialty=is_specialty)
        if band_bounds_cache is not None:
            band_bounds_cache[bounds_key] = bounds
    d1, d2_low, d2_high, d3, floor_f = bounds

    if cons_ref_f <= 0.0:
        return (floor_f, PriceBand.BAND_4_GLUT)

    d = stock_f / cons_ref_f
    knots = price_model.clamped_days_knots_float(good_id, is_specialty=is_specialty)
    if d <= knots[0][0]:
        px_f = knots[0][1]
    elif d >= knots[-1][0]:
        px_f = knots[-1][1]
    else:
        px_f = knots[-1][1]
        for idx in range(len(knots) - 1):
            x0, y0 = knots[idx]
            x1, y1 = knots[idx + 1]
            if d <= x1:
                px_f = y0 if x1 <= x0 else y0 + (y1 - y0) * ((d - x0) / (x1 - x0))
                break

    if d < d1:
        band = PriceBand.BAND_0_CRITICAL
    elif d < d2_low:
        band = PriceBand.BAND_1_SHORTAGE
    elif d <= d2_high:
        band = PriceBand.BAND_2_EQUILIBRIUM
    elif d <= d3:
        band = PriceBand.BAND_3_SURPLUS
    else:
        band = PriceBand.BAND_4_GLUT
    return (px_f, band)


def extract_port_supply_demand_profiles(
    known_intels: Mapping[str, CityMarketIntel],
    *,
    config: TraderAdvisorConfig,
    _band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
    _local_prod_goods_by_city: Mapping[str, AbstractSet[str]] | None = None,
) -> dict[str, PortSupplyDemandProfile]:
    """步驟 1：提煉各已知港口的穩定出口源、進口缺口與民生缺糧警戒貨種。"""
    low_stock_days_f = config._staple_feeder_low_stock_days_f  # noqa: SLF001
    staple_goods = config.staple_good_ids
    bounds_cache = _band_bounds_cache if _band_bounds_cache is not None else {}
    profiles: dict[str, PortSupplyDemandProfile] = {}
    for cid in sorted(known_intels.keys()):
        intel = known_intels[cid]
        surplus: set[str] = set()
        deficit: set[str] = set()
        staple_deficit: set[str] = set()
        urgent_orders: set[str] = set()
        glut_specialty: set[str] = set()
        is_five_band = intel._is_five_band  # noqa: SLF001
        local_prod_map = intel.local_daily_production
        pos_prod_set = (
            _local_prod_goods_by_city.get(cid)
            if _local_prod_goods_by_city is not None
            else None
        )
        true_dc = intel.true_daily_consumption

        for gid in intel.list_tradable_goods():
            is_spec = intel.is_specialty(gid)
            if is_five_band:
                assert isinstance(intel.price_model, FiveBandPriceModel)
                stock_f = intel.stock_float(gid)
                cons_ref_f = intel.consumption_float(gid)
                true_cons_f = (
                    float(true_dc.consumption_of(gid))
                    if true_dc is not None
                    else cons_ref_f
                )
                if pos_prod_set is not None and gid not in pos_prod_set:
                    local_prod_f = 0.0
                else:
                    local_prod_f = (
                        float(local_prod_map[gid])
                        if local_prod_map is not None and gid in local_prod_map
                        else 0.0
                    )
                band = _band_five_band_float(
                    intel.price_model,
                    gid,
                    stock_f,
                    cons_ref_f,
                    is_specialty=is_spec,
                    band_bounds_cache=bounds_cache,
                )
            else:
                stock_qty = intel.stock_of(gid)
                cons_ref = intel.consumption_of(gid)
                stock_f = stock_qty.raw / intel.qty_scale
                cons_ref_f = float(cons_ref)
                true_cons_f = float(intel.true_consumption_of(gid))
                local_prod_f = float(intel.local_production_of(gid))
                band = intel.price_model.band_at(
                    gid, stock_qty, cons_ref, is_specialty=is_spec
                )

            if band in (PriceBand.BAND_3_SURPLUS, PriceBand.BAND_4_GLUT) or (
                band is PriceBand.BAND_2_EQUILIBRIUM
                and (is_spec or local_prod_f > true_cons_f)
            ):
                surplus.add(gid)
            if band is PriceBand.BAND_4_GLUT and is_spec:
                glut_specialty.add(gid)

            orders = intel.buy_orders_of(gid)
            if orders:
                urgent_orders.add(gid)
                deficit.add(gid)

            if gid in staple_goods and local_prod_f <= 0.0 and true_cons_f > 0.0:
                deficit.add(gid)
                stock_days_f = (stock_f / cons_ref_f) if cons_ref_f > 0.0 else 0.0
                if (
                    stock_days_f <= low_stock_days_f
                    or band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE)
                ):
                    staple_deficit.add(gid)

            if band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE) and (
                true_cons_f > 0.0 or bool(orders)
            ):
                deficit.add(gid)

        profiles[cid] = PortSupplyDemandProfile(
            city_id=cid,
            surplus_goods=frozenset(sorted(surplus)),
            deficit_goods=frozenset(sorted(deficit)),
            staple_deficit_goods=frozenset(sorted(staple_deficit)),
            urgent_buy_order_goods=frozenset(sorted(urgent_orders)),
            glut_specialty_goods=frozenset(sorted(glut_specialty)),
        )
    return profiles


def generate_candidate_loops(
    *,
    anchor_port_id: str,
    known_port_ids: Iterable[str],
    profiles: Mapping[str, PortSupplyDemandProfile],
    distance_cells_by_pair: Mapping[tuple[str, str], Fraction],
    config: TraderAdvisorConfig,
    _distance_floats_by_pair: Mapping[tuple[str, str], float] | None = None,
) -> tuple[tuple[str, ...], ...]:
    """步驟 2：為錨點港生成雙港往復線與精選互補三角環線（不跑昂貴 Waterfilling）。"""
    ports = tuple(sorted({pid for pid in known_port_ids if pid != anchor_port_id}))
    two_port_loops: list[tuple[str, ...]] = []
    valid_ports: list[str] = []
    for pid in ports:
        if (anchor_port_id, pid) in distance_cells_by_pair and (
            pid,
            anchor_port_id,
        ) in distance_cells_by_pair:
            two_port_loops.append((anchor_port_id, pid))
            valid_ports.append(pid)

    if config.max_triangle_loops_per_anchor <= 0 or len(valid_ports) < 2:
        return tuple(two_port_loops)

    dist_f = (
        _distance_floats_by_pair
        if _distance_floats_by_pair is not None
        else {pair: float(val) for pair, val in distance_cells_by_pair.items()}
    )
    sorted_by_dist = sorted(
        valid_ports,
        key=lambda p: (
            dist_f[(anchor_port_id, p)] + dist_f[(p, anchor_port_id)],
            p,
        ),
    )
    pool_set: set[str] = set(sorted_by_dist[: config.triangle_neighbor_pool_size])
    for p in valid_ports:
        prof = profiles.get(p)
        if prof is not None and (
            prof.staple_deficit_goods
            or prof.urgent_buy_order_goods
            or prof.glut_specialty_goods
        ):
            pool_set.add(p)
    pool = sorted(pool_set)

    anchor_prof = profiles.get(anchor_port_id)
    if anchor_prof is None:
        return tuple(two_port_loops)

    ranked_triangles: list[
        tuple[tuple[int, int, int, float, str, str], tuple[str, ...]]
    ] = []
    for a in pool:
        prof_a = profiles.get(a)
        if prof_a is None:
            continue
        d_anchor_a = dist_f[(anchor_port_id, a)]
        for b in pool:
            if b == a or (a, b) not in dist_f:
                continue
            prof_b = profiles.get(b)
            if prof_b is None:
                continue
            legs = ((anchor_prof, prof_a), (prof_a, prof_b), (prof_b, anchor_prof))
            comp_legs = 0
            staple_hits = 0
            urgent_hits = 0
            for orig_p, dest_p in legs:
                has_comp = bool(orig_p.surplus_goods & dest_p.deficit_goods)
                has_staple = bool(orig_p.surplus_goods & dest_p.staple_deficit_goods)
                if has_comp or has_staple:
                    comp_legs += 1
                if has_staple:
                    staple_hits += 1
                if orig_p.surplus_goods & dest_p.urgent_buy_order_goods:
                    urgent_hits += 1
            if comp_legs < config.triangle_min_complementary_legs:
                continue
            loop_dist_f = d_anchor_a + dist_f[(a, b)] + dist_f[(b, anchor_port_id)]
            rank_key = (staple_hits, urgent_hits, comp_legs, -loop_dist_f, a, b)
            ranked_triangles.append((rank_key, (anchor_port_id, a, b)))

    ranked_triangles.sort(
        key=lambda item: (
            -item[0][0],
            -item[0][1],
            -item[0][2],
            -item[0][3],
            item[0][4],
            item[0][5],
        )
    )
    selected_triangles = [
        item[1] for item in ranked_triangles[: config.max_triangle_loops_per_anchor]
    ]
    return tuple(two_port_loops + selected_triangles)


def _build_leg_candidates(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    dest_profile: PortSupplyDemandProfile | None,
    travel_ticks: int,
    archetype: MerchantArchetype,
    current_tick: int,
    config: TraderAdvisorConfig,
    trade_memory: MerchantTradeMemoryView | None,
    band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
    orig_positive_prod_goods: AbstractSet[str] | None = None,
    per_good_spaces_f: Mapping[str, float] | None = None,
) -> tuple[tuple[float, float, str, bool, bool], ...]:
    """預建與船隻載重無關的單段候選貨種排序表，供不同船型共用。"""
    k_buy_f = origin_intel._k_buy_float  # noqa: SLF001
    k_sell_f = dest_intel._k_sell_float  # noqa: SLF001
    if k_sell_f <= 0.0:
        return ()

    voyage_days_f = travel_ticks / config._ticks_per_day_f  # noqa: SLF001
    depth_days_f = config._algebraic_dest_depth_days_f  # noqa: SLF001
    def_sp_f = config._default_good_cargo_space_f  # noqa: SLF001
    pg_f = (
        per_good_spaces_f
        if per_good_spaces_f is not None
        else config._per_good_cargo_spaces_f  # noqa: SLF001
    )
    staple_goods = config.staple_good_ids
    if orig_positive_prod_goods is None:
        local_prod_orig = origin_intel.local_daily_production
        pos_prod_goods: AbstractSet[str] = (
            frozenset(local_prod_orig.keys())
            if local_prod_orig
            else frozenset()
        )
    else:
        pos_prod_goods = orig_positive_prod_goods

    if config.enable_archetypes:
        arch_staple_mult_f = config._staple_score_mult_f[archetype]  # noqa: SLF001
        arch_trunk_mult_f = config._trunk_specialty_mult_f[archetype]  # noqa: SLF001
        arch_urgent_mult_f = config._urgent_shortage_mult_f[archetype]  # noqa: SLF001
    else:
        arch_staple_mult_f = 1.0
        arch_trunk_mult_f = 1.0
        arch_urgent_mult_f = 1.0

    burn_records = (
        trade_memory.records_by_key
        if (trade_memory is not None and config.enable_burn_memory and trade_memory.records_by_key)
        else None
    )
    disc_f = config._burn_initial_discount_ratio_f  # noqa: SLF001
    horizon_ticks = config.burn_memory_horizon_days * config.ticks_per_day
    horizon_ticks_f = float(horizon_ticks)
    dest_city_id = dest_intel.city_id
    dest_qty_scale = dest_intel.qty_scale
    dest_model = dest_intel.price_model
    is_five_band_dest = dest_intel._is_five_band  # noqa: SLF001
    staple_def_set = dest_profile.staple_deficit_goods if dest_profile is not None else ()

    candidates: list[tuple[float, float, str, bool, bool]] = []
    for gid in origin_intel.list_tradable_goods():
        avail_qty_f = origin_intel.stock_float(gid)
        if avail_qty_f <= 0.0:
            continue
        unit_sp_f = pg_f.get(gid, def_sp_f)
        if unit_sp_f <= 0.0:
            continue
        orig_cost_f = origin_intel.spot_price_float(gid) * k_buy_f
        if orig_cost_f <= 0.0:
            continue

        dest_stock_f = dest_intel.stock_float(gid)
        draw_f = dest_intel.net_daily_drawdown_float(gid) * voyage_days_f
        proj_stock_f = (dest_stock_f - draw_f) if dest_stock_f > draw_f else 0.0
        cons_ref_f = dest_intel.consumption_float(gid)
        is_dest_spec = dest_intel.is_specialty(gid)
        if is_five_band_dest:
            assert isinstance(dest_model, FiveBandPriceModel)
            if proj_stock_f == dest_stock_f:
                proj_spot_f = dest_intel.spot_price_float(gid)
                dest_band = _band_five_band_float(
                    dest_model,
                    gid,
                    proj_stock_f,
                    cons_ref_f,
                    is_specialty=is_dest_spec,
                    band_bounds_cache=band_bounds_cache,
                )
            else:
                proj_spot_f, dest_band = _eval_five_band_float(
                    dest_model,
                    gid,
                    proj_stock_f,
                    cons_ref_f,
                    is_specialty=is_dest_spec,
                    band_bounds_cache=band_bounds_cache,
                )
        else:
            proj_qty = Quantity(
                raw=max(0, int(proj_stock_f * dest_qty_scale)),
                scale=dest_qty_scale,
            )
            dest_band = dest_model.band_at(
                gid, proj_qty, dest_intel.consumption_of(gid), is_specialty=is_dest_spec
            )
            proj_spot_f = float(dest_intel.current_price(gid, stock_override=proj_qty))

        orders_f = dest_intel.buy_orders_float_of(gid)
        order_rem_f = 0.0
        top_order_px_f = 0.0
        if orders_f:
            for oq_f, opx_f in orders_f:
                order_rem_f += oq_f
                if opx_f > top_order_px_f:
                    top_order_px_f = opx_f
        eff_sell_px_f = (
            top_order_px_f
            if (order_rem_f > 0.0 and top_order_px_f > proj_spot_f)
            else proj_spot_f
        )
        margin_unit_f = eff_sell_px_f * k_sell_f - orig_cost_f
        if margin_unit_f <= 0.0:
            continue

        dest_cap_qty_f = cons_ref_f * depth_days_f
        if order_rem_f > dest_cap_qty_f:
            dest_cap_qty_f = order_rem_f
        if dest_cap_qty_f <= 0.0:
            continue
        usable_qty_f = avail_qty_f if avail_qty_f < dest_cap_qty_f else dest_cap_qty_f
        usable_space_f = usable_qty_f * unit_sp_f
        if usable_space_f <= 0.0:
            continue

        mult_f = 1.0
        if gid in staple_goods:
            mult_f *= arch_staple_mult_f
        elif origin_intel.is_specialty(gid):
            mult_f *= arch_trunk_mult_f
        has_urgent = bool(orders_f) or dest_band is PriceBand.BAND_0_CRITICAL
        if has_urgent:
            mult_f *= arch_urgent_mult_f
        if burn_records is not None:
            rec = burn_records.get((dest_city_id, gid))
            if rec is not None and horizon_ticks > 0:
                age_ticks = current_tick - rec.last_burn_tick
                if 0 <= age_ticks < horizon_ticks:
                    floor_r = 1.0 - (1.0 - disc_f) * float(rec.severity)
                    if floor_r < 0.0:
                        floor_r = 0.0
                    if floor_r < 1.0:
                        recovery_f = age_ticks / horizon_ticks_f
                        mult_f *= floor_r + (1.0 - floor_r) * recovery_f

        weighted_margin_per_space = (margin_unit_f / unit_sp_f) * mult_f
        is_feeder_good = (
            gid in staple_goods
            and gid in pos_prod_goods
            and gid in staple_def_set
        )
        candidates.append(
            (weighted_margin_per_space, usable_space_f, gid, is_feeder_good, has_urgent)
        )

    if not candidates:
        return ()

    candidates.sort(key=lambda x: (x[0], x[2]), reverse=True)
    return tuple(candidates)


def _pack_leg_candidates(
    candidates: tuple[tuple[float, float, str, bool, bool], ...],
    cap_f: float,
) -> tuple[float, bool, set[str], bool]:
    """依船隊實際倉容上限於 O(goods) 累計單段純代數潛力。"""
    if not candidates or cap_f <= 0.0:
        return (0.0, False, set(), False)
    rem_space_f = cap_f
    leg_score_f = 0.0
    has_feeder = False
    has_urgent_hit = False
    top_goods: set[str] = set()
    for w_mps_f, max_sp_f, gid, is_feeder, is_urg in candidates:
        if rem_space_f <= 0.0:
            break
        take_sp_f = max_sp_f if max_sp_f <= rem_space_f else rem_space_f
        leg_score_f += w_mps_f * take_sp_f
        rem_space_f -= take_sp_f
        top_goods.add(gid)
        if is_feeder:
            has_feeder = True
        if is_urg:
            has_urgent_hit = True
    return (leg_score_f, has_feeder, top_goods, has_urgent_hit)


def _score_leg_algebraic(
    *,
    origin_intel: CityMarketIntel,
    dest_intel: CityMarketIntel,
    dest_profile: PortSupplyDemandProfile | None,
    travel_ticks: int,
    cargo_capacity: Fraction,
    archetype: MerchantArchetype,
    current_tick: int,
    config: TraderAdvisorConfig,
    trade_memory: MerchantTradeMemoryView | None,
) -> tuple[float, bool, set[str], bool]:
    """純代數快速單段評分（復用唯讀浮點快取，不跑 Waterfilling 與高頻 Fraction 運算）。"""
    ranked = _build_leg_candidates(
        origin_intel=origin_intel,
        dest_intel=dest_intel,
        dest_profile=dest_profile,
        travel_ticks=travel_ticks,
        archetype=archetype,
        current_tick=current_tick,
        config=config,
        trade_memory=trade_memory,
    )
    return _pack_leg_candidates(ranked, float(cargo_capacity))


def score_candidate_loop(
    *,
    loop_ports: tuple[str, ...],
    fleet: FleetProfile,
    archetype: MerchantArchetype,
    known_intels: Mapping[str, CityMarketIntel],
    profiles: Mapping[str, PortSupplyDemandProfile],
    distance_cells_by_pair: Mapping[tuple[str, str], Fraction],
    current_tick: int,
    config: TraderAdvisorConfig,
    trade_memory: MerchantTradeMemoryView | None = None,
    shallow_port_ids: AbstractSet[str] = frozenset(),
    lighterage_extra_stay_ticks: int = 0,
    lighterage_fee_per_deep_cap: Fraction = Fraction(0),
    _leg_cache: dict[tuple[str, str, Fraction, Fraction], tuple[float, bool, set[str], bool]]
    | None = None,
    _leg_candidates_cache: dict[
        tuple[str, str, int], tuple[tuple[float, float, str, bool, bool], ...]
    ]
    | None = None,
    _band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
    _local_prod_goods_by_city: Mapping[str, AbstractSet[str]] | None = None,
    _per_good_spaces_f: Mapping[str, float] | None = None,
    _voyage_ticks_cache: dict[tuple[str, str, Fraction], int] | None = None,
) -> tuple[int, tuple[str, ...], bool, str]:
    """步驟 3：依純代數潛力、流派距離指數、踩坑折減與穩糧獎勵計算環線日均分（含深吃水淺港駁船成本）。"""
    n_stops = len(loop_ports)
    if n_stops < 2:
        return (0, (), False, "INVALID:too_short")

    total_potential_f = 0.0
    total_ticks = 0
    any_feeder = False
    any_urgent = False
    focus_goods: set[str] = set()
    feeder_targets: list[str] = []
    cap_f = float(fleet.cargo_capacity)
    deep_lighterage_fee_f = (
        float(fleet.deep_draft_cargo_capacity * lighterage_fee_per_deep_cap)
        if fleet.has_deep_draft_ship and lighterage_fee_per_deep_cap > 0
        else 0.0
    )

    for i in range(n_stops):
        orig_id = loop_ports[i]
        dest_id = loop_ports[(i + 1) % n_stops]
        vt_key = (orig_id, dest_id, fleet.speed_cells_per_tick)
        travel_ticks = (
            _voyage_ticks_cache.get(vt_key) if _voyage_ticks_cache is not None else None
        )
        orig_intel = known_intels.get(orig_id)
        dest_intel = known_intels.get(dest_id)
        if orig_intel is None or dest_intel is None:
            return (0, (), False, "INVALID:missing_leg")
        if travel_ticks is None:
            dist_cells = distance_cells_by_pair.get((orig_id, dest_id))
            if dist_cells is None:
                return (0, (), False, "INVALID:missing_leg")
            travel_ticks = compute_voyage_ticks(
                dist_cells,
                fleet.speed_cells_per_tick,
                min_voyage_ticks=config.min_voyage_ticks,
            )
            if _voyage_ticks_cache is not None:
                _voyage_ticks_cache[vt_key] = travel_ticks
        total_ticks += travel_ticks + config.port_min_stay_ticks
        if fleet.has_deep_draft_ship and dest_id in shallow_port_ids:
            if lighterage_extra_stay_ticks > 0:
                total_ticks += lighterage_extra_stay_ticks
            total_potential_f -= deep_lighterage_fee_f

        cache_key = (orig_id, dest_id, fleet.cargo_capacity, fleet.speed_cells_per_tick)
        cached = _leg_cache.get(cache_key) if _leg_cache is not None else None
        if cached is None:
            cand_key = (orig_id, dest_id, travel_ticks)
            ranked = (
                _leg_candidates_cache.get(cand_key)
                if _leg_candidates_cache is not None
                else None
            )
            if ranked is None:
                orig_pos = (
                    _local_prod_goods_by_city.get(orig_id)
                    if _local_prod_goods_by_city is not None
                    else None
                )
                ranked = _build_leg_candidates(
                    origin_intel=orig_intel,
                    dest_intel=dest_intel,
                    dest_profile=profiles.get(dest_id),
                    travel_ticks=travel_ticks,
                    archetype=archetype,
                    current_tick=current_tick,
                    config=config,
                    trade_memory=trade_memory,
                    band_bounds_cache=_band_bounds_cache,
                    orig_positive_prod_goods=orig_pos,
                    per_good_spaces_f=_per_good_spaces_f,
                )
                if _leg_candidates_cache is not None:
                    _leg_candidates_cache[cand_key] = ranked
            cached = _pack_leg_candidates(ranked, cap_f)
            if _leg_cache is not None:
                _leg_cache[cache_key] = cached

        leg_score_f, leg_feeder, leg_goods, leg_urgent = cached
        total_potential_f += leg_score_f
        focus_goods.update(leg_goods)
        if leg_feeder:
            any_feeder = True
            feeder_targets.append(dest_id)
        if leg_urgent:
            any_urgent = True

    if total_potential_f <= 0.0 or total_ticks <= 0:
        return (0, tuple(sorted(focus_goods))[: config.max_focus_goods_per_mandate], False, "NO_PROFIT")

    if any_feeder and config.enable_staple_feeder_bonus:
        total_potential_f *= config._staple_feeder_bonus_multiplier_f  # noqa: SLF001

    alpha_f = (
        config._distance_exponent_f[archetype]  # noqa: SLF001
        if config.enable_archetypes
        else 1.0
    )
    loop_days_f = total_ticks / config._ticks_per_day_f  # noqa: SLF001
    denom_f = loop_days_f if alpha_f == 1.0 else (loop_days_f ** alpha_f)
    if denom_f <= 0.0:
        return (0, (), False, "INVALID:denom")
    score_int = max(1, int(round((total_potential_f / denom_f) * config.score_scale)))

    top_goods = tuple(sorted(focus_goods))[: config.max_focus_goods_per_mandate]
    if any_feeder and feeder_targets:
        reason = f"FEEDER:staple@{feeder_targets[0]}"
    elif any_urgent:
        reason = f"TRUNK:urgent@{loop_ports[1]}"
    else:
        reason = f"TRUNK:{'->'.join(loop_ports)}"
    return (score_int, top_goods, any_feeder, reason)


def _primary_staple_for_anchor(
    anchor_intel: CityMarketIntel,
    *,
    staple_good_ids: frozenset[str],
) -> tuple[str, float] | None:
    """動態選取母港在 staple_good_ids 中真實日耗最大（同分依貨名排序）的核心主食。"""
    true_dc = anchor_intel.true_daily_consumption
    best_gid: str | None = None
    best_cons_f = 0.0
    for gid in sorted(staple_good_ids):
        true_cons_f = (
            float(true_dc.consumption_of(gid))
            if true_dc is not None
            else anchor_intel.consumption_float(gid)
        )
        if true_cons_f <= 0.0:
            continue
        if best_gid is None or true_cons_f > best_cons_f:
            best_gid = gid
            best_cons_f = true_cons_f
    if best_gid is None:
        return None
    return (best_gid, best_cons_f)


def _compute_deficient_home_staples(
    anchor_intel: CityMarketIntel | None,
    *,
    staple_good_ids: frozenset[str],
    threshold_days_f: float,
    recovery_threshold_days_f: float | None = None,
    continuing_rescue_goods: AbstractSet[str] = frozenset(),
    archetype: MerchantArchetype = MerchantArchetype.REGIONAL_STAPLE,
    band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
) -> dict[str, float]:
    """判斷歸屬母港之核心主食是否處於結構性缺口（僅限近海民生商 5 天進／10 天出遲滯，非民生商不介入）。"""
    del band_bounds_cache
    if (
        archetype is not MerchantArchetype.REGIONAL_STAPLE
        or anchor_intel is None
        or threshold_days_f <= 0.0
        or not staple_good_ids
    ):
        return {}
    primary = _primary_staple_for_anchor(anchor_intel, staple_good_ids=staple_good_ids)
    if primary is None:
        return {}
    primary_gid, true_cons_f = primary
    local_prod_map = anchor_intel.local_daily_production
    local_prod_f = (
        float(local_prod_map.get(primary_gid, 0))
        if local_prod_map is not None
        else float(anchor_intel.local_production_of(primary_gid))
    )
    if local_prod_f >= true_cons_f:
        return {}
    stock_f = anchor_intel.stock_float(primary_gid)
    cons_ref_f = anchor_intel.consumption_float(primary_gid)
    stock_days_f = (stock_f / cons_ref_f) if cons_ref_f > 0.0 else 0.0
    eff_recovery_f = (
        max(threshold_days_f, recovery_threshold_days_f)
        if recovery_threshold_days_f is not None
        else threshold_days_f
    )
    limit_f = eff_recovery_f if primary_gid in continuing_rescue_goods else threshold_days_f
    return {primary_gid: stock_days_f} if stock_days_f < limit_f else {}


def _packed_goods_for_return_leg(
    loop_ports: tuple[str, ...],
    *,
    anchor: str,
    fleet: FleetProfile,
    leg_cache: Mapping[
        tuple[str, str, Fraction, Fraction], tuple[float, bool, set[str], bool]
    ],
) -> AbstractSet[str]:
    """自快取擷取返港航段實際裝艙後仍有分配艙位（且正邊際毛利）的貨種集合。"""
    if len(loop_ports) < 2 or anchor not in loop_ports:
        return frozenset()
    return_orig = loop_ports[(loop_ports.index(anchor) - 1) % len(loop_ports)]
    cached = leg_cache.get(
        (return_orig, anchor, fleet.cargo_capacity, fleet.speed_cells_per_tick)
    )
    if cached is None:
        return frozenset()
    return cached[2]


def _home_fed_staple_goods(
    loop_ports: tuple[str, ...],
    *,
    anchor: str,
    deficient_home_staples: Mapping[str, float],
    known_intels: Mapping[str, CityMarketIntel],
    profiles: Mapping[str, PortSupplyDemandProfile] | None = None,
    packed_return_goods: AbstractSet[str],
    band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
) -> tuple[str, frozenset[str]]:
    """檢查環線返抵母港那一段是否自合格淨出口產地（自身未亮 BAND_0_CRITICAL）實際裝艙載回母港短缺民生品。"""
    del profiles
    if not deficient_home_staples or len(loop_ports) < 2 or anchor not in loop_ports:
        return ("", frozenset())
    anchor_idx = loop_ports.index(anchor)
    return_orig = loop_ports[(anchor_idx - 1) % len(loop_ports)]
    orig_intel = known_intels.get(return_orig)
    if orig_intel is None:
        return (return_orig, frozenset())
    local_prod_map = orig_intel.local_daily_production
    true_dc = orig_intel.true_daily_consumption
    is_orig_five_band = orig_intel._is_five_band  # noqa: SLF001
    matched: set[str] = set()
    for gid in deficient_home_staples:
        if gid not in packed_return_goods:
            continue
        stock_f = orig_intel.stock_float(gid)
        if stock_f <= 0.0:
            continue
        cons_ref_f = orig_intel.consumption_float(gid)
        true_cons_f = (
            float(true_dc.consumption_of(gid))
            if true_dc is not None
            else cons_ref_f
        )
        local_prod_f = (
            float(local_prod_map[gid])
            if local_prod_map is not None and gid in local_prod_map
            else 0.0
        )
        if local_prod_f <= true_cons_f:
            continue
        if is_orig_five_band:
            assert isinstance(orig_intel.price_model, FiveBandPriceModel)
            orig_band = _band_five_band_float(
                orig_intel.price_model,
                gid,
                stock_f,
                cons_ref_f,
                is_specialty=orig_intel.is_specialty(gid),
                band_bounds_cache=band_bounds_cache,
            )
        else:
            orig_band = orig_intel.price_model.band_at(
                gid,
                orig_intel.stock_of(gid),
                orig_intel.consumption_of(gid),
                is_specialty=orig_intel.is_specialty(gid),
            )
        if orig_band is PriceBand.BAND_0_CRITICAL:
            continue
        matched.add(gid)
    return (return_orig, frozenset(matched))


def _evaluate_feeder_loop_priority(
    *,
    role: MandateRole,
    archetype: MerchantArchetype,
    is_home_bound: bool,
    anchor: str,
    loop_ports: tuple[str, ...],
    base_score: int,
    is_external_feeder: bool,
    base_reason: str,
    deficient_home_staples: Mapping[str, float],
    most_urgent_home_staple: str | None,
    known_intels: Mapping[str, CityMarketIntel],
    profiles: Mapping[str, PortSupplyDemandProfile],
    packed_return_goods: AbstractSet[str],
    config: TraderAdvisorConfig,
    band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ]
    | None = None,
) -> tuple[int, int, str, tuple[str, ...]]:
    """計算班輪對稱與流派分層優先級（僅限近海民生商執行母港核心主食自救，其餘流派一律維持正常對外／商業排程）。"""
    if role is not MandateRole.STAPLE_FEEDER_LOOP:
        return (0, base_score, base_reason, ())
    if (
        archetype is MerchantArchetype.REGIONAL_STAPLE
        and is_home_bound
        and deficient_home_staples
    ):
        return_orig, home_fed = _home_fed_staple_goods(
            loop_ports,
            anchor=anchor,
            deficient_home_staples=deficient_home_staples,
            known_intels=known_intels,
            profiles=profiles,
            packed_return_goods=packed_return_goods,
            band_bounds_cache=band_bounds_cache,
        )
        if home_fed:
            fed_sorted = tuple(sorted(home_fed))
            eff_score = base_score
            if (not is_external_feeder) and config.enable_staple_feeder_bonus:
                eff_score = max(
                    1,
                    int(
                        round(eff_score * config._staple_feeder_bonus_multiplier_f)  # noqa: SLF001
                    ),
                )
            tier = (
                3
                if (
                    most_urgent_home_staple is not None
                    and most_urgent_home_staple in home_fed
                )
                else 2
            )
            eff_reason = f"HOME_FEEDER:{'+'.join(fed_sorted)}@{return_orig}->{anchor}"
            return (tier, eff_score, eff_reason, fed_sorted)
    tier = 1 if is_external_feeder else 0
    return (tier, base_score, base_reason, ())


def assign_guild_mandates(
    *,
    owner_key: str,
    archetype: MerchantArchetype,
    home_port_id: str | None,
    fleets: tuple[FleetProfile, ...],
    known_intels: Mapping[str, CityMarketIntel],
    distance_cells_by_pair: Mapping[tuple[str, str], Fraction],
    current_tick: int,
    config: TraderAdvisorConfig,
    existing_mandates: Mapping[str, FleetMandate] | None = None,
    trade_memory: MerchantTradeMemoryView | None = None,
    broken_fleet_ids: AbstractSet[str] = frozenset(),
    shallow_port_ids: AbstractSet[str] = frozenset(),
    lighterage_extra_stay_ticks: int = 0,
    lighterage_fee_per_deep_cap: Fraction = Fraction(0),
    _distance_floats_by_pair: Mapping[tuple[str, str], float] | None = None,
) -> dict[str, FleetMandate]:
    """步驟 4：依商會情報與船隊結構產生全商會「班輪＋機動」雙軌不重疊航線委任狀。"""
    del owner_key  # 純函數不依賴商會名稱，僅以結構資料與玩家一視同仁運算
    if not fleets:
        return {}

    if not config.enable_liner_loops:
        return {
            fl.fleet_id: FleetMandate(
                fleet_id=fl.fleet_id,
                role=MandateRole.OPPORTUNIST_ROAMER,
                loop_ports=(),
                focus_goods=(),
                issued_tick=current_tick,
                expected_daily_score=0,
                reason_tag="ROAMER:liner_loops_disabled",
            )
            for fl in fleets
        }

    band_bounds_cache: dict[
        tuple[str, bool], tuple[float, float, float, float, float]
    ] = {}
    local_prod_goods_by_city: dict[str, frozenset[str]] = {
        cid: (
            frozenset(intel.local_daily_production.keys())
            if intel.local_daily_production
            else frozenset()
        )
        for cid, intel in known_intels.items()
    }
    distance_floats_by_pair: Mapping[tuple[str, str], float] = (
        _distance_floats_by_pair
        if _distance_floats_by_pair is not None
        else {pair: float(dist_val) for pair, dist_val in distance_cells_by_pair.items()}
    )
    per_good_spaces_f = config._per_good_cargo_spaces_f  # noqa: SLF001
    profiles = extract_port_supply_demand_profiles(
        known_intels,
        config=config,
        _band_bounds_cache=band_bounds_cache,
        _local_prod_goods_by_city=local_prod_goods_by_city,
    )
    known_port_ids = tuple(sorted(known_intels.keys()))
    loop_pool_by_anchor: dict[str, tuple[tuple[str, ...], ...]] = {}
    leg_cache: dict[
        tuple[str, str, Fraction, Fraction], tuple[float, bool, set[str], bool]
    ] = {}
    leg_candidates_cache: dict[
        tuple[str, str, int], tuple[tuple[float, float, str, bool, bool], ...]
    ] = {}
    voyage_ticks_cache: dict[tuple[str, str, Fraction], int] = {}

    def _loops_for_anchor(anchor: str) -> tuple[tuple[str, ...], ...]:
        if anchor not in loop_pool_by_anchor:
            loop_pool_by_anchor[anchor] = generate_candidate_loops(
                anchor_port_id=anchor,
                known_port_ids=known_port_ids,
                profiles=profiles,
                distance_cells_by_pair=distance_cells_by_pair,
                config=config,
                _distance_floats_by_pair=distance_floats_by_pair,
            )
        return loop_pool_by_anchor[anchor]

    n_fleets = len(fleets)
    fleet_ids_set = {fl.fleet_id for fl in fleets}
    reuse_roles = (
        config.enable_mandate_hysteresis
        and existing_mandates is not None
        and set(existing_mandates.keys()) == fleet_ids_set
    )

    roles_by_fleet: dict[str, MandateRole] = {}
    if reuse_roles and existing_mandates is not None:
        for fl in fleets:
            roles_by_fleet[fl.fleet_id] = existing_mandates[fl.fleet_id].role
    else:
        if n_fleets == 1:
            only_role = (
                MandateRole.STAPLE_FEEDER_LOOP
                if archetype is MerchantArchetype.REGIONAL_STAPLE
                else MandateRole.TRUNK_TRADE_LOOP
            )
            roles_by_fleet[fleets[0].fleet_id] = only_role
        else:
            num_liners = max(
                1,
                min(
                    n_fleets - 1,
                    _round_half_up_ratio(n_fleets, config.liner_fleet_ratio),
                ),
            )
            num_roamers = n_fleets - num_liners
            # 按純屬性挑選體型／吃水角色：開啟 prefer_shallow_draft_for_feeder 時，輕快淺吃水船優先任機動與淺港民生支線
            roamer_candidates = sorted(fleets, key=lambda f: f.fleet_id, reverse=True)
            if config.prefer_shallow_draft_for_feeder:
                roamer_candidates.sort(
                    key=lambda f: (
                        1 if f.has_deep_draft_ship else 0,
                        -f.speed_cells_per_tick,
                        f.cargo_capacity,
                    )
                )
            else:
                roamer_candidates.sort(
                    key=lambda f: (f.cargo_capacity, -f.speed_cells_per_tick)
                )
            roamer_ids = {f.fleet_id for f in roamer_candidates[:num_roamers]}
            for fid in roamer_ids:
                roles_by_fleet[fid] = MandateRole.OPPORTUNIST_ROAMER

            liners = [f for f in fleets if f.fleet_id not in roamer_ids]
            if len(liners) == 1:
                only_l = liners[0]
                roles_by_fleet[only_l.fleet_id] = (
                    MandateRole.STAPLE_FEEDER_LOOP
                    if archetype is MerchantArchetype.REGIONAL_STAPLE
                    else MandateRole.TRUNK_TRADE_LOOP
                )
            else:
                feeder_cnt = len(liners) // 2
                if config.prefer_shallow_draft_for_feeder:
                    liners_for_feeder = sorted(
                        liners,
                        key=lambda f: (
                            1 if f.has_deep_draft_ship else 0,
                            (
                                f.deep_draft_cargo_capacity
                                if f.has_deep_draft_ship
                                else Fraction(0)
                            ),
                            (
                                f.cargo_capacity
                                if f.has_deep_draft_ship
                                else -f.cargo_capacity
                            ),
                            -f.speed_cells_per_tick,
                            f.fleet_id,
                        ),
                    )
                else:
                    liners_for_feeder = sorted(
                        liners,
                        key=lambda f: (
                            f.cargo_capacity,
                            -f.speed_cells_per_tick,
                            f.fleet_id,
                        ),
                    )
                feeder_ids = {f.fleet_id for f in liners_for_feeder[:feeder_cnt]}
                for f in liners:
                    roles_by_fleet[f.fleet_id] = (
                        MandateRole.STAPLE_FEEDER_LOOP
                        if f.fleet_id in feeder_ids
                        else MandateRole.TRUNK_TRADE_LOOP
                    )

    result: dict[str, FleetMandate] = {}
    for fl in fleets:
        if roles_by_fleet[fl.fleet_id] is MandateRole.OPPORTUNIST_ROAMER:
            result[fl.fleet_id] = FleetMandate(
                fleet_id=fl.fleet_id,
                role=MandateRole.OPPORTUNIST_ROAMER,
                loop_ports=(),
                focus_goods=(),
                issued_tick=current_tick,
                expected_daily_score=0,
                reason_tag="ROAMER:flexible_arbitrage",
            )

    liner_fleets = [
        fl for fl in fleets if roles_by_fleet[fl.fleet_id] is not MandateRole.OPPORTUNIST_ROAMER
    ]
    if config.prefer_shallow_draft_for_feeder:
        if archetype is MerchantArchetype.REGIONAL_STAPLE:
            liner_fleets.sort(
                key=lambda f: (
                    0 if roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP else 1,
                    (
                        (1 if f.has_deep_draft_ship else 0)
                        if roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP
                        else (0 if f.has_deep_draft_ship else 1)
                    ),
                    (
                        f.deep_draft_cargo_capacity
                        if (
                            roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP
                            and f.has_deep_draft_ship
                        )
                        else (
                            -f.deep_draft_cargo_capacity
                            if roles_by_fleet[f.fleet_id] is not MandateRole.STAPLE_FEEDER_LOOP
                            else Fraction(0)
                        )
                    ),
                    (
                        f.cargo_capacity
                        if (
                            roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP
                            and f.has_deep_draft_ship
                        )
                        else -f.cargo_capacity
                    ),
                    f.fleet_id,
                )
            )
        else:
            liner_fleets.sort(
                key=lambda f: (
                    0 if roles_by_fleet[f.fleet_id] is MandateRole.TRUNK_TRADE_LOOP else 1,
                    0 if f.has_deep_draft_ship else 1,
                    -f.deep_draft_cargo_capacity,
                    -f.cargo_capacity,
                    f.fleet_id,
                )
            )
    elif archetype is MerchantArchetype.REGIONAL_STAPLE:
        liner_fleets.sort(
            key=lambda f: (
                0 if roles_by_fleet[f.fleet_id] is MandateRole.STAPLE_FEEDER_LOOP else 1,
                f.cargo_capacity,
                f.fleet_id,
            )
        )
    else:
        liner_fleets.sort(
            key=lambda f: (
                0 if roles_by_fleet[f.fleet_id] is MandateRole.TRUNK_TRADE_LOOP else 1,
                -f.cargo_capacity,
                f.fleet_id,
            )
        )

    used_ext_sets: list[frozenset[str]] = []
    used_ext_ports: set[str] = set()
    home_deficits_cache: dict[
        tuple[str, MerchantArchetype, frozenset[str]], dict[str, float]
    ] = {}
    home_deficit_threshold_f = float(config.home_staple_deficit_stock_days)
    home_recovery_threshold_f = float(config.home_staple_recovery_stock_days)

    for fl in liner_fleets:
        role = roles_by_fleet[fl.fleet_id]
        is_home_bound = fl.bound_to_home_port and home_port_id is not None
        anchor = home_port_id if is_home_bound and home_port_id is not None else fl.current_or_dest_port_id
        candidate_loops = _loops_for_anchor(anchor)

        deficient_home_staples: Mapping[str, float] = {}
        most_urgent_home_staple: str | None = None
        if (
            archetype is MerchantArchetype.REGIONAL_STAPLE
            and is_home_bound
            and role is MandateRole.STAPLE_FEEDER_LOOP
        ):
            prev_m = (
                existing_mandates.get(fl.fleet_id)
                if existing_mandates is not None
                else None
            )
            continuing_rescue: frozenset[str] = (
                frozenset(prev_m.home_rescue_goods)
                if (
                    archetype is MerchantArchetype.REGIONAL_STAPLE
                    and prev_m is not None
                    and prev_m.role is MandateRole.STAPLE_FEEDER_LOOP
                    and prev_m.home_rescue_goods
                )
                else frozenset()
            )
            def_cache_key = (anchor, archetype, continuing_rescue)
            if def_cache_key not in home_deficits_cache:
                home_deficits_cache[def_cache_key] = _compute_deficient_home_staples(
                    known_intels.get(anchor),
                    staple_good_ids=config.staple_good_ids,
                    threshold_days_f=home_deficit_threshold_f,
                    recovery_threshold_days_f=home_recovery_threshold_f,
                    continuing_rescue_goods=continuing_rescue,
                    archetype=archetype,
                    band_bounds_cache=band_bounds_cache,
                )
            deficient_home_staples = home_deficits_cache[def_cache_key]
            if deficient_home_staples:
                most_urgent_home_staple = min(
                    deficient_home_staples,
                    key=lambda gid: (deficient_home_staples[gid], gid),
                )

        scored: list[
            tuple[
                tuple[int, int, int, int, int, tuple[str, ...]],
                tuple[str, ...],
                int,
                tuple[str, ...],
                str,
                int,
                tuple[str, ...],
            ]
        ] = []
        for loop in candidate_loops:
            ext_set = (
                frozenset(p for p in loop if p != anchor)
                if is_home_bound
                else frozenset(loop)
            )
            if ext_set in used_ext_sets:
                continue
            sc, goods, is_feeder, reason = score_candidate_loop(
                loop_ports=loop,
                fleet=fl,
                archetype=archetype,
                known_intels=known_intels,
                profiles=profiles,
                distance_cells_by_pair=distance_cells_by_pair,
                current_tick=current_tick,
                config=config,
                trade_memory=trade_memory,
                shallow_port_ids=shallow_port_ids,
                lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                _leg_cache=leg_cache,
                _leg_candidates_cache=leg_candidates_cache,
                _band_bounds_cache=band_bounds_cache,
                _local_prod_goods_by_city=local_prod_goods_by_city,
                _per_good_spaces_f=per_good_spaces_f,
                _voyage_ticks_cache=voyage_ticks_cache,
            )
            if sc <= 0:
                continue
            packed_ret_goods = (
                _packed_goods_for_return_leg(
                    loop,
                    anchor=anchor,
                    fleet=fl,
                    leg_cache=leg_cache,
                )
                if (is_home_bound and deficient_home_staples)
                else frozenset()
            )
            tier, eff_sc, eff_reason, home_rescue_goods = _evaluate_feeder_loop_priority(
                role=role,
                archetype=archetype,
                is_home_bound=is_home_bound,
                anchor=anchor,
                loop_ports=loop,
                base_score=sc,
                is_external_feeder=is_feeder,
                base_reason=reason,
                deficient_home_staples=deficient_home_staples,
                most_urgent_home_staple=most_urgent_home_staple,
                known_intels=known_intels,
                profiles=profiles,
                packed_return_goods=packed_ret_goods,
                config=config,
                band_bounds_cache=band_bounds_cache,
            )
            disjoint_bonus = 1 if not (ext_set & used_ext_ports) else 0
            shallow_pref = 0
            if config.prefer_shallow_draft_for_feeder and shallow_port_ids:
                shallow_cnt = sum(1 for p in loop if p in shallow_port_ids)
                if fl.has_deep_draft_ship:
                    shallow_pref = -shallow_cnt
                elif role is MandateRole.STAPLE_FEEDER_LOOP:
                    shallow_pref = shallow_cnt
            sort_key = (tier, disjoint_bonus, eff_sc, shallow_pref, -len(loop), loop)
            scored.append((sort_key, loop, eff_sc, goods, eff_reason, tier, home_rescue_goods))

        scored.sort(
            key=lambda item: (
                -item[0][0],
                -item[0][1],
                -item[0][2],
                -item[0][3],
                -item[0][4],
                item[0][5],
            )
        )

        chosen_loop: tuple[str, ...] = ()
        chosen_score = 0
        chosen_goods: tuple[str, ...] = ()
        chosen_reason = "NO_VIABLE_LOOP"
        chosen_tier = 0
        chosen_home_rescue_goods: tuple[str, ...] = ()

        if scored:
            (
                _,
                chosen_loop,
                chosen_score,
                chosen_goods,
                chosen_reason,
                chosen_tier,
                chosen_home_rescue_goods,
            ) = scored[0]

        if (
            config.enable_mandate_hysteresis
            and existing_mandates is not None
            and fl.fleet_id in existing_mandates
            and fl.fleet_id not in broken_fleet_ids
        ):
            old_m = existing_mandates[fl.fleet_id]
            if len(old_m.loop_ports) >= 2 and anchor in old_m.loop_ports:
                old_ext = (
                    frozenset(p for p in old_m.loop_ports if p != anchor)
                    if is_home_bound
                    else frozenset(old_m.loop_ports)
                )
                if old_ext not in used_ext_sets:
                    old_sc, old_goods, old_is_feeder, old_reason = score_candidate_loop(
                        loop_ports=old_m.loop_ports,
                        fleet=fl,
                        archetype=archetype,
                        known_intels=known_intels,
                        profiles=profiles,
                        distance_cells_by_pair=distance_cells_by_pair,
                        current_tick=current_tick,
                        config=config,
                        trade_memory=trade_memory,
                        shallow_port_ids=shallow_port_ids,
                        lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                        lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                        _leg_cache=leg_cache,
                        _leg_candidates_cache=leg_candidates_cache,
                        _band_bounds_cache=band_bounds_cache,
                        _local_prod_goods_by_city=local_prod_goods_by_city,
                        _per_good_spaces_f=per_good_spaces_f,
                        _voyage_ticks_cache=voyage_ticks_cache,
                    )
                    if old_sc > 0:
                        old_packed_ret_goods = (
                            _packed_goods_for_return_leg(
                                old_m.loop_ports,
                                anchor=anchor,
                                fleet=fl,
                                leg_cache=leg_cache,
                            )
                            if (is_home_bound and deficient_home_staples)
                            else frozenset()
                        )
                        old_tier, old_eff_sc, old_eff_reason, old_home_rescue_goods = (
                            _evaluate_feeder_loop_priority(
                                role=role,
                                archetype=archetype,
                                is_home_bound=is_home_bound,
                                anchor=anchor,
                                loop_ports=old_m.loop_ports,
                                base_score=old_sc,
                                is_external_feeder=old_is_feeder,
                                base_reason=old_reason,
                                deficient_home_staples=deficient_home_staples,
                                most_urgent_home_staple=most_urgent_home_staple,
                                known_intels=known_intels,
                                profiles=profiles,
                                packed_return_goods=old_packed_ret_goods,
                                config=config,
                                band_bounds_cache=band_bounds_cache,
                            )
                        )
                        force_home_rescue_upgrade = (
                            chosen_tier >= 2 and old_tier < chosen_tier
                        )
                        if (not force_home_rescue_upgrade) and (
                            not chosen_loop
                            or Fraction(chosen_score, 1)
                            < Fraction(old_eff_sc, 1)
                            * config.mandate_switch_hysteresis_ratio
                        ):
                            chosen_loop = old_m.loop_ports
                            chosen_score = old_eff_sc
                            chosen_goods = old_goods
                            chosen_reason = old_eff_reason
                            chosen_tier = old_tier
                            chosen_home_rescue_goods = old_home_rescue_goods

        if not chosen_loop:
            result[fl.fleet_id] = FleetMandate(
                fleet_id=fl.fleet_id,
                role=MandateRole.OPPORTUNIST_ROAMER,
                loop_ports=(),
                focus_goods=(),
                issued_tick=current_tick,
                expected_daily_score=0,
                reason_tag="ROAMER:fallback_no_viable_loop",
            )
            continue

        chosen_ext = (
            frozenset(p for p in chosen_loop if p != anchor)
            if (fl.bound_to_home_port and home_port_id is not None)
            else frozenset(chosen_loop)
        )
        used_ext_sets.append(chosen_ext)
        used_ext_ports.update(chosen_ext)
        result[fl.fleet_id] = FleetMandate(
            fleet_id=fl.fleet_id,
            role=role,
            loop_ports=chosen_loop,
            focus_goods=chosen_goods,
            issued_tick=current_tick,
            expected_daily_score=chosen_score,
            reason_tag=chosen_reason,
            home_rescue_goods=chosen_home_rescue_goods,
        )

    # 在 prefer_shallow_draft_for_feeder 開啟時，執行確定性成對班輪環線交換檢查：
    # 確保深吃水倉容較大之主力班輪優先獲得淺水港數較少之環線，最小化 deep_cap × shallow_port_count 駁船曝險，
    # 同時嚴格保留既有母港穩糧自救（home_rescue_goods）、錨點約束與雙邊正期望評分。
    if config.prefer_shallow_draft_for_feeder and shallow_port_ids:
        fleet_by_id = {fl.fleet_id: fl for fl in liner_fleets}
        assigned_liner_ids = sorted(
            fid
            for fid, m in result.items()
            if m.role is not MandateRole.OPPORTUNIST_ROAMER and m.loop_ports
        )
        if len(assigned_liner_ids) >= 2:
            max_swap_iters = len(assigned_liner_ids) * (len(assigned_liner_ids) - 1)
            for _ in range(max_swap_iters):
                swapped = False
                for idx_a in range(len(assigned_liner_ids)):
                    fid_a = assigned_liner_ids[idx_a]
                    m_a = result[fid_a]
                    if m_a.home_rescue_goods:
                        continue
                    fl_a = fleet_by_id[fid_a]
                    d_a = (
                        fl_a.deep_draft_cargo_capacity
                        if fl_a.has_deep_draft_ship
                        else Fraction(0)
                    )
                    s_a = sum(1 for p in m_a.loop_ports if p in shallow_port_ids)
                    is_hb_a = fl_a.bound_to_home_port and home_port_id is not None
                    anchor_a = (
                        home_port_id
                        if is_hb_a and home_port_id is not None
                        else fl_a.current_or_dest_port_id
                    )

                    for idx_b in range(idx_a + 1, len(assigned_liner_ids)):
                        fid_b = assigned_liner_ids[idx_b]
                        m_b = result[fid_b]
                        if m_b.home_rescue_goods:
                            continue
                        fl_b = fleet_by_id[fid_b]
                        d_b = (
                            fl_b.deep_draft_cargo_capacity
                            if fl_b.has_deep_draft_ship
                            else Fraction(0)
                        )
                        s_b = sum(1 for p in m_b.loop_ports if p in shallow_port_ids)
                        if (d_a - d_b) * (s_a - s_b) <= 0:
                            continue

                        is_hb_b = fl_b.bound_to_home_port and home_port_id is not None
                        anchor_b = (
                            home_port_id
                            if is_hb_b and home_port_id is not None
                            else fl_b.current_or_dest_port_id
                        )
                        if (
                            anchor_a not in m_b.loop_ports
                            or anchor_b not in m_a.loop_ports
                        ):
                            continue

                        sc_ab, goods_ab, is_feeder_ab, reason_ab = score_candidate_loop(
                            loop_ports=m_b.loop_ports,
                            fleet=fl_a,
                            archetype=archetype,
                            known_intels=known_intels,
                            profiles=profiles,
                            distance_cells_by_pair=distance_cells_by_pair,
                            current_tick=current_tick,
                            config=config,
                            trade_memory=trade_memory,
                            shallow_port_ids=shallow_port_ids,
                            lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                            lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                            _leg_cache=leg_cache,
                            _leg_candidates_cache=leg_candidates_cache,
                            _band_bounds_cache=band_bounds_cache,
                            _local_prod_goods_by_city=local_prod_goods_by_city,
                            _per_good_spaces_f=per_good_spaces_f,
                            _voyage_ticks_cache=voyage_ticks_cache,
                        )
                        if sc_ab <= 0:
                            continue
                        sc_ba, goods_ba, is_feeder_ba, reason_ba = score_candidate_loop(
                            loop_ports=m_a.loop_ports,
                            fleet=fl_b,
                            archetype=archetype,
                            known_intels=known_intels,
                            profiles=profiles,
                            distance_cells_by_pair=distance_cells_by_pair,
                            current_tick=current_tick,
                            config=config,
                            trade_memory=trade_memory,
                            shallow_port_ids=shallow_port_ids,
                            lighterage_extra_stay_ticks=lighterage_extra_stay_ticks,
                            lighterage_fee_per_deep_cap=lighterage_fee_per_deep_cap,
                            _leg_cache=leg_cache,
                            _leg_candidates_cache=leg_candidates_cache,
                            _band_bounds_cache=band_bounds_cache,
                            _local_prod_goods_by_city=local_prod_goods_by_city,
                            _per_good_spaces_f=per_good_spaces_f,
                            _voyage_ticks_cache=voyage_ticks_cache,
                        )
                        if sc_ba <= 0:
                            continue

                        _, eff_sc_ab, eff_reason_ab, rescue_ab = (
                            _evaluate_feeder_loop_priority(
                                role=m_a.role,
                                archetype=archetype,
                                is_home_bound=is_hb_a,
                                anchor=anchor_a,
                                loop_ports=m_b.loop_ports,
                                base_score=sc_ab,
                                is_external_feeder=is_feeder_ab,
                                base_reason=reason_ab,
                                deficient_home_staples={},
                                most_urgent_home_staple=None,
                                known_intels=known_intels,
                                profiles=profiles,
                                packed_return_goods=frozenset(),
                                config=config,
                                band_bounds_cache=band_bounds_cache,
                            )
                        )
                        _, eff_sc_ba, eff_reason_ba, rescue_ba = (
                            _evaluate_feeder_loop_priority(
                                role=m_b.role,
                                archetype=archetype,
                                is_home_bound=is_hb_b,
                                anchor=anchor_b,
                                loop_ports=m_a.loop_ports,
                                base_score=sc_ba,
                                is_external_feeder=is_feeder_ba,
                                base_reason=reason_ba,
                                deficient_home_staples={},
                                most_urgent_home_staple=None,
                                known_intels=known_intels,
                                profiles=profiles,
                                packed_return_goods=frozenset(),
                                config=config,
                                band_bounds_cache=band_bounds_cache,
                            )
                        )
                        if (
                            eff_sc_ab <= 0
                            or eff_sc_ba <= 0
                            or rescue_ab
                            or rescue_ba
                        ):
                            continue

                        result[fid_a] = FleetMandate(
                            fleet_id=fid_a,
                            role=m_a.role,
                            loop_ports=m_b.loop_ports,
                            focus_goods=goods_ab,
                            issued_tick=current_tick,
                            expected_daily_score=eff_sc_ab,
                            reason_tag=eff_reason_ab,
                            home_rescue_goods=m_a.home_rescue_goods,
                        )
                        result[fid_b] = FleetMandate(
                            fleet_id=fid_b,
                            role=m_b.role,
                            loop_ports=m_a.loop_ports,
                            focus_goods=goods_ba,
                            issued_tick=current_tick,
                            expected_daily_score=eff_sc_ba,
                            reason_tag=eff_reason_ba,
                            home_rescue_goods=m_b.home_rescue_goods,
                        )
                        swapped = True
                        break
                    if swapped:
                        break
                if not swapped:
                    break

    return result
