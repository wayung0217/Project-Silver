"""階層共用滿意度與同日人口流動系統（統一市民勞動力池、40-30-20-10 金字塔與 Quorum 規則）。

規格依據：
- docs/design/economy_v15.md & G43-P7 C12+T3B 定案（貧民 → 中產 → 精英 → 富戶）
- T2「4 選 3」與 T3「4 選 2」滿意度 Quorum、保級封頂 75 / 65
- 統一可就業勞動力池（貧民 + 中產 + 精英；富戶不勞動）
- 同日 5 步流動順序、40-30-20-10 比例上限、富戶餘裕勞力護欄、低滿意度逐級退級
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction

from silver_sim.settlement import (
    EMPLOYABLE_CLASSES,
    RESIDENT_SUPPLY_PRIORITY,
    ResidentClass,
    ResidentConsumptionRecord,
)


def _floor_fraction(val: Fraction) -> int:
    return val.numerator // val.denominator


def allocate_largest_remainder(
    total: int, weights: tuple[tuple[str, int], ...]
) -> dict[str, int]:
    """最大餘數法確定性分配（同分按建築 ID 字典序）。

    Args:
        total: 待分配總人數（須 >= 0 且 <= 總權重上限）。
        weights: (building_id, weight) 列表，每個 weight 同時是比例權重與該建築可承接上限。
    """
    if total < 0:
        raise ValueError(f"total must be >= 0, got {total}")

    sorted_weights = sorted(weights, key=lambda x: x[0])
    result: dict[str, int] = {bid: 0 for bid, _ in sorted_weights}
    if total == 0:
        return result

    positive = [(bid, w) for bid, w in sorted_weights if w > 0]
    weight_sum = sum(w for _, w in positive)
    if total > weight_sum:
        raise ValueError(
            f"Cannot allocate total={total} exceeding sum of weights={weight_sum}"
        )

    remainders: list[tuple[int, str]] = []
    allocated_sum = 0
    for bid, w in positive:
        base, rem = divmod(total * w, weight_sum)
        result[bid] = base
        allocated_sum += base
        remainders.append((rem, bid))

    leftover = total - allocated_sum
    # 餘數由大到小；同餘數時按建築 ID 字典序升冪（確定性破平手）
    remainders.sort(key=lambda item: (-item[0], item[1]))
    for idx in range(leftover):
        _, bid = remainders[idx]
        result[bid] += 1

    return result


@dataclass(frozen=True)
class SatisfactionConfig:
    """滿意度更新參數（全部由外部設定傳入，無 magic number）。"""

    sat_max: Fraction
    base_cap: Fraction
    migration_threshold: Fraction
    rise_step: Fraction
    fall_step: Fraction
    shortage_min_speed_ratio: Fraction
    rich_inherit_elite_consumer_quorum: bool = False
    elite_t2_quorum_promote: int = 3
    elite_t2_quorum_hold: int = 2
    elite_t2_hold_cap: Fraction = Fraction(75)
    rich_t2_quorum_promote: int = 3
    rich_t2_quorum_hold: int = 2
    rich_t3_quorum_promote: int = 2
    rich_t3_quorum_hold: int = 1
    rich_hold_cap: Fraction = Fraction(65)
    quorum_item_penalty: Fraction = Fraction(3)

    def __post_init__(self) -> None:
        if self.sat_max <= 0:
            raise ValueError("sat_max must be > 0")
        if self.base_cap < 0 or self.base_cap > self.sat_max:
            raise ValueError("base_cap must be in [0, sat_max]")
        if self.migration_threshold < 0 or self.migration_threshold > self.sat_max:
            raise ValueError("migration_threshold must be in [0, sat_max]")
        if self.rise_step < 0 or self.fall_step < 0:
            raise ValueError("rise_step and fall_step must be >= 0")
        if (
            self.shortage_min_speed_ratio <= 0
            or self.shortage_min_speed_ratio > 1
        ):
            raise ValueError("shortage_min_speed_ratio must be in (0, 1]")
        if self.elite_t2_quorum_hold < 0 or self.elite_t2_quorum_promote < self.elite_t2_quorum_hold:
            raise ValueError("elite T2 quorum thresholds invalid")
        if self.rich_t2_quorum_hold < 0 or self.rich_t2_quorum_promote < self.rich_t2_quorum_hold:
            raise ValueError("rich T2 quorum thresholds invalid")
        if self.rich_t3_quorum_hold < 0 or self.rich_t3_quorum_promote < self.rich_t3_quorum_hold:
            raise ValueError("rich T3 quorum thresholds invalid")
        if self.elite_t2_hold_cap < 0 or self.elite_t2_hold_cap > self.sat_max:
            raise ValueError("elite_t2_hold_cap must be in [0, sat_max]")
        if self.rich_hold_cap < 0 or self.rich_hold_cap > self.sat_max:
            raise ValueError("rich_hold_cap must be in [0, sat_max]")
        if self.quorum_item_penalty < 0:
            raise ValueError("quorum_item_penalty must be >= 0")


def update_class_satisfactions(
    *,
    populations: dict[ResidentClass, int],
    current_satisfactions: dict[ResidentClass, Fraction],
    consumption_records: tuple[ResidentConsumptionRecord, ...],
    necessity_shortage_penalties: dict[ResidentClass, dict[str, Fraction]],
    consumer_good_bonuses: dict[ResidentClass, dict[str, Fraction]],
    config: SatisfactionConfig,
) -> dict[ResidentClass, Fraction]:
    """依本輪居民用貨結果更新各階層共用滿意度（T2 4選3 / T3 4選2 Quorum 規則）。

    規則（G43-P7 C12+T3B 定案）：
    - 人口為 0 的空階層：滿意度固定等於 migration_threshold。
    - 貧民：硬必需品（米 15、鹽 10）缺貨走非線性扣減；全齊時依消費品（茶、糖）加成收斂至目標上限。
    - 中產：T1 四品（米 15、鹽 10、茶 6、糖 6）缺貨走非線性扣減；全齊時依 T2 四品加成收斂。
    - 精英：T1 四品為硬必需；T1 缺貨或 T2 滿足 < hold(2) 時扣分；
      T1 全齊且 T2 滿足 >= promote(3) 時依 T3 四奢加成收斂（齊 2 達 100）；
      T1 全齊且 T2 滿足 == hold(2) 時收斂至 elite_t2_hold_cap(75) 保級。
    - 富戶：T1 全齊且 T2 >= promote(3) 且 T3 >= promote(2) 時收斂至 sat_max(100)；
      T1 全齊且 T2 >= hold(2) 且 T3 >= hold(1) 時收斂至 rich_hold_cap(65) 保級；
      否則依 T1 缺口與 T2/T3 未達保級門檻數扣分。
    """
    sat_lookup: dict[tuple[ResidentClass, str], bool] = {
        (rec.resident_class, rec.good_id): rec.satisfied
        for rec in consumption_records
    }
    sat_max = config.sat_max
    base_cap = config.base_cap
    rise_step = config.rise_step
    fall_step = config.fall_step
    min_speed = config.shortage_min_speed_ratio
    q_pen = config.quorum_item_penalty

    def _apply_penalty(cur: Fraction, penalty: Fraction) -> Fraction:
        ratio = cur / sat_max
        speed_factor = min_speed if min_speed > ratio else ratio
        new_val = cur - penalty * speed_factor
        return new_val if new_val > 0 else Fraction(0)

    def _move_to_target(cur: Fraction, target: Fraction) -> Fraction:
        if cur < target:
            cand = cur + rise_step
            return target if cand > target else cand
        if cur > target:
            cand = cur - fall_step
            return target if cand < target else cand
        return cur

    t1_nec_map = necessity_shortage_penalties.get(ResidentClass.MIDDLE, {})
    t2_bon_map = consumer_good_bonuses.get(ResidentClass.MIDDLE, {})
    t3_bon_map = consumer_good_bonuses.get(ResidentClass.ELITE, {})
    use_quorum = bool(t2_bon_map)

    updated: dict[ResidentClass, Fraction] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        pop = populations.get(cls, 0)
        if pop == 0:
            updated[cls] = config.migration_threshold
            continue

        cur = current_satisfactions.get(cls, config.migration_threshold)
        if cls is ResidentClass.POOR or cls is ResidentClass.MIDDLE or not use_quorum:
            nec_map = necessity_shortage_penalties.get(cls, {})
            unmet_penalty = Fraction(0)
            for gid in sorted(nec_map.keys()):
                if not sat_lookup.get((cls, gid), False):
                    unmet_penalty += nec_map[gid]
            if unmet_penalty > 0:
                updated[cls] = _apply_penalty(cur, unmet_penalty)
            else:
                cons_map = consumer_good_bonuses.get(cls, {})
                if not cons_map:
                    target = sat_max
                else:
                    bonus = Fraction(0)
                    for gid in sorted(cons_map.keys()):
                        if sat_lookup.get((cls, gid), False):
                            bonus += cons_map[gid]
                    target = min(sat_max, base_cap + bonus)
                updated[cls] = _move_to_target(cur, target)
        elif cls is ResidentClass.ELITE:
            t1_penalty = Fraction(0)
            for gid in sorted(t1_nec_map.keys()):
                if not sat_lookup.get((cls, gid), False):
                    t1_penalty += t1_nec_map[gid]
            t2_met = sum(1 for gid in t2_bon_map if sat_lookup.get((cls, gid), False))
            t3_bonus = Fraction(0)
            for gid in sorted(t3_bon_map.keys()):
                if sat_lookup.get((cls, gid), False):
                    t3_bonus += t3_bon_map[gid]
            if t1_penalty > 0 or t2_met < config.elite_t2_quorum_hold:
                t2_short = max(0, config.elite_t2_quorum_hold - t2_met)
                updated[cls] = _apply_penalty(cur, t1_penalty + q_pen * t2_short)
            elif t2_met >= config.elite_t2_quorum_promote:
                target = min(sat_max, base_cap + t3_bonus)
                updated[cls] = _move_to_target(cur, target)
            else:
                updated[cls] = _move_to_target(cur, config.elite_t2_hold_cap)
        else:  # ResidentClass.RICH
            t1_penalty = Fraction(0)
            for gid in sorted(t1_nec_map.keys()):
                if not sat_lookup.get((cls, gid), False):
                    t1_penalty += t1_nec_map[gid]
            t2_met = sum(1 for gid in t2_bon_map if sat_lookup.get((cls, gid), False))
            t3_met = sum(1 for gid in t3_bon_map if sat_lookup.get((cls, gid), False))
            if (
                t1_penalty == 0
                and t2_met >= config.rich_t2_quorum_promote
                and t3_met >= config.rich_t3_quorum_promote
            ):
                updated[cls] = _move_to_target(cur, sat_max)
            elif (
                t1_penalty == 0
                and t2_met >= config.rich_t2_quorum_hold
                and t3_met >= config.rich_t3_quorum_hold
            ):
                updated[cls] = _move_to_target(cur, config.rich_hold_cap)
            else:
                penalty = t1_penalty
                if t2_met < config.rich_t2_quorum_hold:
                    penalty += q_pen * (config.rich_t2_quorum_hold - t2_met)
                if t3_met < config.rich_t3_quorum_hold:
                    penalty += q_pen
                updated[cls] = _apply_penalty(cur, penalty)

    return updated


@dataclass(frozen=True, slots=True)
class WorkshopLaborState:
    """工坊勞力狀態（城市工坊與玩家工坊一視同仁；支援業主減產上限 effective_max_workers）。"""

    workshop_id: str
    worker_class: ResidentClass
    active_workers: int
    max_workers: int
    is_mothballed: bool
    is_city_owned: bool = True
    effective_max_workers: int | None = None

    def __post_init__(self) -> None:
        if not self.workshop_id:
            raise ValueError("workshop_id must be non-empty")
        if self.worker_class not in EMPLOYABLE_CLASSES:
            raise ValueError(
                f"Workshop worker_class must be employable, got {self.worker_class.value}"
            )
        if self.max_workers < 1:
            raise ValueError("max_workers must be >= 1")
        if self.effective_max_workers is not None:
            if isinstance(self.effective_max_workers, bool) or not isinstance(
                self.effective_max_workers, int
            ):
                raise TypeError("effective_max_workers must be int | None")
            if self.effective_max_workers < 0 or self.effective_max_workers > self.max_workers:
                raise ValueError(
                    f"effective_max_workers must be in [0, {self.max_workers}], "
                    f"got {self.effective_max_workers}"
                )
        if self.active_workers < 0 or self.active_workers > self.max_workers:
            raise ValueError(
                f"active_workers must be in [0, {self.max_workers}], got {self.active_workers}"
            )

    @property
    def target_max_workers(self) -> int:
        if self.is_mothballed:
            return 0
        if self.effective_max_workers is not None:
            return self.effective_max_workers
        return self.max_workers

    @property
    def open_vacancies(self) -> int:
        return max(0, self.target_max_workers - self.active_workers)


@dataclass(frozen=True)
class PopulationFlowConfig:
    """人口流動參數（全部由外部設定傳入，無 magic number）。"""

    sat_max: Fraction
    migration_threshold: Fraction
    leave_threshold: Fraction
    rich_demote_threshold: Fraction
    daily_upgrade_rate_cap: Fraction
    daily_unemployed_demote_ratio: Fraction
    migration_speed_per_point: Fraction
    unemployed_poor_migration_threshold: int
    leave_speed_per_point: Fraction
    rich_demote_speed_per_point: Fraction
    poor_floor_vacancy_ratio: Fraction
    mothballed_poor_floor_weight: Fraction = Fraction(0)
    rich_can_leave_city_directly: bool = True
    upgrade_rate_poor_to_middle: Fraction = Fraction(8, 1000)
    upgrade_rate_middle_to_elite: Fraction = Fraction(4, 1000)
    upgrade_rate_elite_to_rich: Fraction = Fraction(3, 1000)
    max_middle_ratio: Fraction = Fraction(30, 100)
    max_non_poor_ratio: Fraction = Fraction(60, 100)
    max_elite_ratio: Fraction = Fraction(20, 100)
    max_elite_plus_rich_ratio: Fraction = Fraction(30, 100)
    max_rich_ratio: Fraction = Fraction(10, 100)
    rich_promotion_requires_labor_surplus: bool = True

    def __post_init__(self) -> None:
        if self.sat_max <= 0:
            raise ValueError("sat_max must be > 0")
        if self.daily_upgrade_rate_cap < 0 or self.daily_upgrade_rate_cap > 1:
            raise ValueError("daily_upgrade_rate_cap must be in [0, 1]")
        if (
            self.daily_unemployed_demote_ratio < 0
            or self.daily_unemployed_demote_ratio > 1
        ):
            raise ValueError("daily_unemployed_demote_ratio must be in [0, 1]")
        if self.migration_speed_per_point < 0:
            raise ValueError("migration_speed_per_point must be >= 0")
        if self.unemployed_poor_migration_threshold < 0:
            raise ValueError("unemployed_poor_migration_threshold must be >= 0")
        if self.leave_speed_per_point < 0:
            raise ValueError("leave_speed_per_point must be >= 0")
        if self.rich_demote_speed_per_point < 0:
            raise ValueError("rich_demote_speed_per_point must be >= 0")
        if self.poor_floor_vacancy_ratio < 0:
            raise ValueError("poor_floor_vacancy_ratio must be >= 0")
        if (
            self.mothballed_poor_floor_weight < 0
            or self.mothballed_poor_floor_weight > 1
        ):
            raise ValueError("mothballed_poor_floor_weight must be in [0, 1]")
        for name, val in (
            ("upgrade_rate_poor_to_middle", self.upgrade_rate_poor_to_middle),
            ("upgrade_rate_middle_to_elite", self.upgrade_rate_middle_to_elite),
            ("upgrade_rate_elite_to_rich", self.upgrade_rate_elite_to_rich),
            ("max_middle_ratio", self.max_middle_ratio),
            ("max_non_poor_ratio", self.max_non_poor_ratio),
            ("max_elite_ratio", self.max_elite_ratio),
            ("max_elite_plus_rich_ratio", self.max_elite_plus_rich_ratio),
            ("max_rich_ratio", self.max_rich_ratio),
        ):
            if val < 0 or val > 1:
                raise ValueError(f"{name} must be in [0, 1]")


@dataclass(frozen=True)
class PopulationRemainderBuckets:
    """各項人口流動之小數餘數滾存桶（防止小城因向下取整永久卡死於 0，條件中斷即歸零）。"""

    upgrade_by_class: dict[ResidentClass, Fraction]
    poor_migration: Fraction
    unemployed_demote_by_class: dict[ResidentClass, Fraction]
    rich_demote: Fraction
    leave_by_class: dict[ResidentClass, Fraction]

    @classmethod
    def zero(cls) -> PopulationRemainderBuckets:
        return cls(
            upgrade_by_class={
                ResidentClass.ELITE: Fraction(0),
                ResidentClass.MIDDLE: Fraction(0),
                ResidentClass.POOR: Fraction(0),
            },
            poor_migration=Fraction(0),
            unemployed_demote_by_class={
                ResidentClass.ELITE: Fraction(0),
                ResidentClass.MIDDLE: Fraction(0),
            },
            rich_demote=Fraction(0),
            leave_by_class={
                ResidentClass.RICH: Fraction(0),
                ResidentClass.ELITE: Fraction(0),
                ResidentClass.MIDDLE: Fraction(0),
                ResidentClass.POOR: Fraction(0),
            },
        )


def _accumulate_and_take(
    prev_rem: Fraction,
    daily_amount: Fraction,
    *,
    condition_met: bool,
    hard_cap: int,
) -> tuple[int, Fraction]:
    """累加餘數並取出整數人數；條件中斷或達硬上限時餘數歸零。"""
    if not condition_met or daily_amount <= 0 or hard_cap <= 0:
        return 0, Fraction(0)
    total = prev_rem + daily_amount
    whole = _floor_fraction(total)
    if whole >= hard_cap:
        return hard_cap, Fraction(0)
    return whole, total - whole


@dataclass(frozen=True)
class PopulationFlowReport:
    """單輪人口流動結果與明細。"""

    populations: dict[ResidentClass, int]
    satisfactions: dict[ResidentClass, Fraction]
    workshops: tuple[WorkshopLaborState, ...]
    remainders: PopulationRemainderBuckets
    upgraded_elite_to_rich: int
    upgraded_middle_to_elite: int
    upgraded_poor_to_middle: int
    local_hired_by_class: dict[ResidentClass, int]
    migrated_poor_to_jobs: int
    migrated_poor_unemployed: int
    demoted_elite_to_middle: int
    demoted_middle_to_poor: int
    demoted_rich_to_elite: int
    left_by_class: dict[ResidentClass, int]
    rich_labor_guard_triggered: bool = False


def run_daily_population_flow(
    *,
    populations: dict[ResidentClass, int],
    satisfactions: dict[ResidentClass, Fraction],
    total_beds: int,
    workshops: tuple[WorkshopLaborState, ...],
    config: PopulationFlowConfig,
    remainders: PopulationRemainderBuckets | None = None,
) -> PopulationFlowReport:
    """統一市民勞動力池（貧民+中產+精英）＋ 40-30-20-10 階梯金字塔 ＋ 富戶餘裕勞力護欄。

    順序：
    1. 階梯晉升（精英→富戶、中產→精英、貧民→中產；受比例上限與富戶餘裕勞力護欄限制，工坊不因工人晉升拔除在職工位）
    2. 本城統一勞動力池補職（以可就業總人口減在職總數對全城空缺執行最大餘數法，同分按 workshop_id 升冪）
    3. 貧民遷入（看貧民滿意度、空床與全城總空缺及總待業空間）
    4. 低滿意度逐級退級（精英→中產、中產→貧民，僅在 sat < rich_demote_threshold 時觸發）
    5. 富戶退級、貧民保底與各階層離城（若離城後總在職 > 可就業總人口，依在職比例縮減）
    """
    if total_beds < 0:
        raise ValueError(f"total_beds must be >= 0, got {total_beds}")

    prev_rem = PopulationRemainderBuckets.zero() if remainders is None else remainders
    next_upgrade_rem: dict[ResidentClass, Fraction] = dict(prev_rem.upgrade_by_class)
    next_unemp_demote_rem: dict[ResidentClass, Fraction] = dict(
        prev_rem.unemployed_demote_by_class
    )
    next_leave_rem: dict[ResidentClass, Fraction] = dict(prev_rem.leave_by_class)

    pops: dict[ResidentClass, int] = {
        cls: populations.get(cls, 0) for cls in RESIDENT_SUPPLY_PRIORITY
    }
    sats: dict[ResidentClass, Fraction] = {
        cls: satisfactions.get(cls, config.migration_threshold)
        for cls in RESIDENT_SUPPLY_PRIORITY
    }
    is_sorted = True
    prev_wid = ""
    for w in workshops:
        wid = w.workshop_id
        if wid < prev_wid:
            is_sorted = False
            break
        prev_wid = wid
    sorted_ws: tuple[WorkshopLaborState, ...] = (
        workshops
        if is_sorted
        else tuple(sorted(workshops, key=lambda w: w.workshop_id))
    )

    ws_workers: dict[str, int] = {}
    ws_target: dict[str, int] = {}
    total_employed = 0
    total_open_vac = 0
    for w in sorted_ws:
        wid = w.workshop_id
        act = w.active_workers
        tgt = w.target_max_workers
        ws_workers[wid] = act
        ws_target[wid] = tgt
        total_employed += act
        if tgt > act:
            total_open_vac += tgt - act

    def _total_employable() -> int:
        return (
            pops[ResidentClass.POOR]
            + pops[ResidentClass.MIDDLE]
            + pops[ResidentClass.ELITE]
        )

    def _total_unemployed() -> int:
        return max(0, _total_employable() - total_employed)

    def _assign_to_vacancies(count: int) -> int:
        nonlocal total_employed, total_open_vac
        actual = min(count, total_open_vac)
        if actual <= 0:
            return 0
        vac_weights = tuple(
            (w.workshop_id, vac)
            for w in sorted_ws
            if (vac := ws_target[w.workshop_id] - ws_workers[w.workshop_id]) > 0
        )
        added = allocate_largest_remainder(actual, vac_weights)
        for bid, inc in added.items():
            if inc > 0:
                ws_workers[bid] += inc
                total_employed += inc
                total_open_vac -= inc
        return actual

    def _trim_excess_workers(excess: int) -> None:
        nonlocal total_employed, total_open_vac
        if excess <= 0:
            return
        active_weights = tuple(
            (w.workshop_id, act)
            for w in sorted_ws
            if (act := ws_workers[w.workshop_id]) > 0
        )
        taken = allocate_largest_remainder(excess, active_weights)
        for bid, dec in taken.items():
            if dec > 0:
                old_act = ws_workers[bid]
                new_act = old_act - dec
                ws_workers[bid] = new_act
                total_employed -= dec
                tgt = ws_target[bid]
                old_vac = tgt - old_act if tgt > old_act else 0
                new_vac = tgt - new_act if tgt > new_act else 0
                total_open_vac += new_vac - old_vac

    if total_employed > _total_employable():
        raise ValueError(
            f"Unified labor pool violated: employed({total_employed}) > "
            f"employable({_total_employable()})"
        )

    start_total_pop = sum(pops.values())
    empty_beds_for_today = max(0, total_beds - start_total_pop)

    # === 步驟 1：階梯晉升（40-30-20-10 金字塔，工坊不因工人晉升拔除工位） ===
    # 1a. 精英 → 富戶（受 max_rich_ratio 與餘裕勞力護欄限制）
    rich_cap = _floor_fraction(Fraction(start_total_pop, 1) * config.max_rich_ratio)
    rich_room = max(0, rich_cap - pops[ResidentClass.RICH])
    labor_surplus = _total_employable() - total_employed
    rich_labor_guard_triggered = (
        config.rich_promotion_requires_labor_surplus
        and pops[ResidentClass.ELITE] > 0
        and sats[ResidentClass.ELITE] >= config.sat_max
        and rich_room > 0
        and labor_surplus <= 0
    )

    e_to_r_cap = min(pops[ResidentClass.ELITE], rich_room)
    if config.rich_promotion_requires_labor_surplus:
        e_to_r_cap = min(e_to_r_cap, max(0, labor_surplus))

    upgraded_e_to_r, next_upgrade_rem[ResidentClass.ELITE] = _accumulate_and_take(
        prev_rem.upgrade_by_class.get(ResidentClass.ELITE, Fraction(0)),
        Fraction(pops[ResidentClass.ELITE], 1) * config.upgrade_rate_elite_to_rich,
        condition_met=(
            pops[ResidentClass.ELITE] > 0
            and sats[ResidentClass.ELITE] >= config.sat_max
            and e_to_r_cap > 0
        ),
        hard_cap=e_to_r_cap,
    )
    if upgraded_e_to_r > 0:
        pops[ResidentClass.ELITE] -= upgraded_e_to_r
        pops[ResidentClass.RICH] += upgraded_e_to_r

    # 1b. 中產 → 精英（精英 <= 20% 且 精英+富戶 <= 30%）
    elite_cap_self = _floor_fraction(Fraction(start_total_pop, 1) * config.max_elite_ratio)
    elite_cap_cum = _floor_fraction(
        Fraction(start_total_pop, 1) * config.max_elite_plus_rich_ratio
    )
    elite_room = max(
        0,
        min(
            elite_cap_self - pops[ResidentClass.ELITE],
            elite_cap_cum - (pops[ResidentClass.ELITE] + pops[ResidentClass.RICH]),
        ),
    )
    upgraded_m_to_e, next_upgrade_rem[ResidentClass.MIDDLE] = _accumulate_and_take(
        prev_rem.upgrade_by_class.get(ResidentClass.MIDDLE, Fraction(0)),
        Fraction(pops[ResidentClass.MIDDLE], 1) * config.upgrade_rate_middle_to_elite,
        condition_met=(
            pops[ResidentClass.MIDDLE] > 0
            and sats[ResidentClass.MIDDLE] >= config.sat_max
            and elite_room > 0
        ),
        hard_cap=min(pops[ResidentClass.MIDDLE], elite_room),
    )
    if upgraded_m_to_e > 0:
        pops[ResidentClass.MIDDLE] -= upgraded_m_to_e
        pops[ResidentClass.ELITE] += upgraded_m_to_e

    # 1c. 貧民 → 中產（中產 <= 30% 且 中+精+富 <= 60%）
    middle_cap_self = _floor_fraction(Fraction(start_total_pop, 1) * config.max_middle_ratio)
    middle_cap_cum = _floor_fraction(Fraction(start_total_pop, 1) * config.max_non_poor_ratio)
    non_poor_now = (
        pops[ResidentClass.MIDDLE] + pops[ResidentClass.ELITE] + pops[ResidentClass.RICH]
    )
    middle_room = max(
        0,
        min(
            middle_cap_self - pops[ResidentClass.MIDDLE],
            middle_cap_cum - non_poor_now,
        ),
    )
    upgraded_p_to_m, next_upgrade_rem[ResidentClass.POOR] = _accumulate_and_take(
        prev_rem.upgrade_by_class.get(ResidentClass.POOR, Fraction(0)),
        Fraction(pops[ResidentClass.POOR], 1) * config.upgrade_rate_poor_to_middle,
        condition_met=(
            pops[ResidentClass.POOR] > 0
            and sats[ResidentClass.POOR] >= config.sat_max
            and middle_room > 0
        ),
        hard_cap=min(pops[ResidentClass.POOR], middle_room),
    )
    if upgraded_p_to_m > 0:
        pops[ResidentClass.POOR] -= upgraded_p_to_m
        pops[ResidentClass.MIDDLE] += upgraded_p_to_m

    # === 步驟 2：本城統一勞動力池補職 ===
    hired_total = _assign_to_vacancies(_total_unemployed())
    local_hired: dict[ResidentClass, int] = {
        ResidentClass.ELITE: 0,
        ResidentClass.MIDDLE: 0,
        ResidentClass.POOR: hired_total,
    }

    # === 步驟 3：貧民遷入 ===
    unemp_before_mig = _total_unemployed()
    unemp_room = max(0, config.unemployed_poor_migration_threshold - unemp_before_mig)
    max_mig_cap = min(empty_beds_for_today, total_open_vac + unemp_room)
    mig_excess = max(Fraction(0), sats[ResidentClass.POOR] - config.migration_threshold)
    total_mig_today, next_mig_rem = _accumulate_and_take(
        prev_rem.poor_migration,
        mig_excess * config.migration_speed_per_point,
        condition_met=(
            sats[ResidentClass.POOR] > config.migration_threshold
            and max_mig_cap > 0
        ),
        hard_cap=max_mig_cap,
    )
    migrated_to_jobs = min(total_mig_today, total_open_vac)
    migrated_unemployed = total_mig_today - migrated_to_jobs
    if migrated_to_jobs > 0:
        pops[ResidentClass.POOR] += migrated_to_jobs
        _assign_to_vacancies(migrated_to_jobs)
        empty_beds_for_today -= migrated_to_jobs
    if migrated_unemployed > 0:
        pops[ResidentClass.POOR] += migrated_unemployed
        empty_beds_for_today -= migrated_unemployed

    # === 步驟 4：低滿意度逐級退級（移除失業強制降級） ===
    pre_step4_pops = dict(pops)
    demote_thresh = config.rich_demote_threshold
    demote_speed = config.rich_demote_speed_per_point

    elite_deficit = max(Fraction(0), demote_thresh - sats[ResidentClass.ELITE])
    demoted_e_to_m, next_unemp_demote_rem[ResidentClass.ELITE] = _accumulate_and_take(
        prev_rem.unemployed_demote_by_class.get(ResidentClass.ELITE, Fraction(0)),
        Fraction(pre_step4_pops[ResidentClass.ELITE], 1) * elite_deficit * demote_speed,
        condition_met=(
            pre_step4_pops[ResidentClass.ELITE] > 0
            and sats[ResidentClass.ELITE] < demote_thresh
        ),
        hard_cap=pre_step4_pops[ResidentClass.ELITE],
    )
    middle_deficit = max(Fraction(0), demote_thresh - sats[ResidentClass.MIDDLE])
    demoted_m_to_p, next_unemp_demote_rem[ResidentClass.MIDDLE] = _accumulate_and_take(
        prev_rem.unemployed_demote_by_class.get(ResidentClass.MIDDLE, Fraction(0)),
        Fraction(pre_step4_pops[ResidentClass.MIDDLE], 1) * middle_deficit * demote_speed,
        condition_met=(
            pre_step4_pops[ResidentClass.MIDDLE] > 0
            and sats[ResidentClass.MIDDLE] < demote_thresh
        ),
        hard_cap=pre_step4_pops[ResidentClass.MIDDLE],
    )

    pops[ResidentClass.ELITE] -= demoted_e_to_m
    pops[ResidentClass.MIDDLE] += demoted_e_to_m - demoted_m_to_p
    pops[ResidentClass.POOR] += demoted_m_to_p

    # === 步驟 5：富戶退級與各階層離城 ===
    pre_step5_pops = dict(pops)

    rich_deficit = max(
        Fraction(0), demote_thresh - sats[ResidentClass.RICH]
    )
    demoted_r_to_e, next_rich_demote_rem = _accumulate_and_take(
        prev_rem.rich_demote,
        Fraction(pre_step5_pops[ResidentClass.RICH], 1) * rich_deficit * demote_speed,
        condition_met=(
            pre_step5_pops[ResidentClass.RICH] > 0
            and sats[ResidentClass.RICH] < demote_thresh
        ),
        hard_cap=pre_step5_pops[ResidentClass.RICH],
    )
    if demoted_r_to_e > 0:
        pops[ResidentClass.RICH] -= demoted_r_to_e
        pops[ResidentClass.ELITE] += demoted_r_to_e

    # 貧民保底：按全城工坊計算最低留守勞動人口
    moth_weight = config.mothballed_poor_floor_weight
    m_num = moth_weight.numerator
    m_den = moth_weight.denominator
    vac_ratio = config.poor_floor_vacancy_ratio
    v_num = vac_ratio.numerator
    v_den = vac_ratio.denominator
    scaled_slots = 0
    for w in sorted_ws:
        if w.is_city_owned and m_num > 0:
            tgt_scaled = w.target_max_workers * m_den
            floor_scaled = w.max_workers * m_num
            scaled_slots += tgt_scaled if tgt_scaled >= floor_scaled else floor_scaled
        elif not w.is_mothballed:
            scaled_slots += w.target_max_workers * m_den
    poor_floor = (scaled_slots * v_num) // (m_den * v_den)

    rich_can_leave = config.rich_can_leave_city_directly
    left_by_class: dict[ResidentClass, int] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        if cls is ResidentClass.RICH and not rich_can_leave:
            left_by_class[cls] = 0
            next_leave_rem[cls] = Fraction(0)
            continue
        eligible_pop = (
            pops[ResidentClass.RICH]
            if cls is ResidentClass.RICH
            else pre_step5_pops[cls]
        )
        leave_cap = (
            max(0, pops[ResidentClass.POOR] - poor_floor)
            if cls is ResidentClass.POOR
            else eligible_pop
        )
        deficit = max(Fraction(0), config.leave_threshold - sats[cls])
        actual_leave, next_leave_rem[cls] = _accumulate_and_take(
            prev_rem.leave_by_class.get(cls, Fraction(0)),
            Fraction(eligible_pop, 1) * deficit * config.leave_speed_per_point,
            condition_met=(
                eligible_pop > 0
                and sats[cls] < config.leave_threshold
                and leave_cap > 0
            ),
            hard_cap=leave_cap,
        )
        if actual_leave > 0:
            pops[cls] -= actual_leave
        left_by_class[cls] = actual_leave

    # 若離城造成總在職人數 > 可就業總人口，依在職比例縮減
    excess_workers = total_employed - _total_employable()
    if excess_workers > 0:
        _trim_excess_workers(excess_workers)

    # 若有階層因流動變成空階層（0 人口），滿意度重設為遷入門檻
    for cls in RESIDENT_SUPPLY_PRIORITY:
        if pops[cls] == 0:
            sats[cls] = config.migration_threshold

    # 人口守恆斷言：期初總人口 + 遷入 - 離城 == 期末總人口
    total_migrated = migrated_to_jobs + migrated_unemployed
    total_left = sum(left_by_class.values())
    end_total_pop = sum(pops.values())
    if start_total_pop + total_migrated - total_left != end_total_pop:
        raise RuntimeError(
            f"Population conservation violated: start({start_total_pop}) + "
            f"migrated({total_migrated}) - left({total_left}) != end({end_total_pop})"
        )

    final_workshops = tuple(
        w
        if ws_workers[w.workshop_id] == w.active_workers
        else WorkshopLaborState(
            workshop_id=w.workshop_id,
            worker_class=w.worker_class,
            active_workers=ws_workers[w.workshop_id],
            max_workers=w.max_workers,
            is_mothballed=w.is_mothballed,
            is_city_owned=w.is_city_owned,
            effective_max_workers=w.effective_max_workers,
        )
        for w in sorted_ws
    )

    next_remainders = PopulationRemainderBuckets(
        upgrade_by_class=next_upgrade_rem,
        poor_migration=next_mig_rem,
        unemployed_demote_by_class=next_unemp_demote_rem,
        rich_demote=next_rich_demote_rem,
        leave_by_class=next_leave_rem,
    )

    return PopulationFlowReport(
        populations=pops,
        satisfactions=sats,
        workshops=final_workshops,
        remainders=next_remainders,
        upgraded_elite_to_rich=upgraded_e_to_r,
        upgraded_middle_to_elite=upgraded_m_to_e,
        upgraded_poor_to_middle=upgraded_p_to_m,
        local_hired_by_class=local_hired,
        migrated_poor_to_jobs=migrated_to_jobs,
        migrated_poor_unemployed=migrated_unemployed,
        demoted_elite_to_middle=demoted_e_to_m,
        demoted_middle_to_poor=demoted_m_to_p,
        demoted_rich_to_elite=demoted_r_to_e,
        left_by_class=left_by_class,
        rich_labor_guard_triggered=rich_labor_guard_triggered,
    )
