"""階層共用滿意度與同日人口流動系統（升級、補職、遷入、失業降級、富人退級與離城）。

規格依據：
- docs/design/economy_v7.md §6（共用滿意度、非線性短缺扣減方案 a、消費品目標上限收斂、
  冷啟動空階層、同日 5 步人口流動順序、升級速率上限、最大餘數法補職、失業降級比例、
  升級與離城優先抽失業者、貧民保底暫定規則）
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


def update_class_satisfactions(
    *,
    populations: dict[ResidentClass, int],
    current_satisfactions: dict[ResidentClass, Fraction],
    consumption_records: tuple[ResidentConsumptionRecord, ...],
    necessity_shortage_penalties: dict[ResidentClass, dict[str, Fraction]],
    consumer_good_bonuses: dict[ResidentClass, dict[str, Fraction]],
    config: SatisfactionConfig,
) -> dict[ResidentClass, Fraction]:
    """依本輪居民用貨結果更新各階層共用滿意度（economy_v7.md §6）。

    規則：
    - 人口為 0 的空階層：滿意度固定等於 migration_threshold。
    - 任一必需品未滿足：只計短缺扣分（多種短缺權重疊加），採方案 a 非線性扣減：
      扣分 = 短缺總權重 × max(shortage_min_speed_ratio, 目前滿意度 / sat_max)，最低扣至 0。
    - 若開啟 rich_inherit_elite_consumer_quorum 且富人面對之精英消費品映射非空：
      基礎民生必需品（nec_map - elite_cons_map）全數滿足且 base_cap + 已滿足頂層奢侈品加成 >= sat_max 時，
      視為無短缺並正常回血至 sat_max；否則照常累加全部未滿足品項之罰分。
    - 必需品全數滿足：
      - 無消費品階層（貧民、富人）：目標上限 = sat_max。
      - 有消費品階層（中產、精英）：目標上限 = min(sat_max, base_cap + 已滿足消費品加成)。
      - 低於目標則按 rise_step 上升至不超過目標；高於目標則按 fall_step 回落至不低於目標。
    """
    sat_lookup: dict[tuple[ResidentClass, str], bool] = {
        (rec.resident_class, rec.good_id): rec.satisfied
        for rec in consumption_records
    }
    elite_cons_map = (
        consumer_good_bonuses.get(ResidentClass.ELITE, {})
        if config.rich_inherit_elite_consumer_quorum
        else {}
    )

    updated: dict[ResidentClass, Fraction] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        pop = populations.get(cls, 0)
        if pop == 0:
            updated[cls] = config.migration_threshold
            continue

        cur = current_satisfactions.get(cls, config.migration_threshold)
        nec_map = necessity_shortage_penalties.get(cls, {})
        unmet_penalty = Fraction(0)
        has_unmet_necessity = False

        if (
            config.rich_inherit_elite_consumer_quorum
            and cls is ResidentClass.RICH
            and elite_cons_map
        ):
            base_all_met = True
            elite_lux_bonus = Fraction(0)
            for good_id in sorted(nec_map.keys()):
                is_met = sat_lookup.get((cls, good_id), False)
                if good_id in elite_cons_map:
                    if is_met:
                        elite_lux_bonus += elite_cons_map[good_id]
                    else:
                        unmet_penalty += nec_map[good_id]
                elif not is_met:
                    base_all_met = False
                    unmet_penalty += nec_map[good_id]
            if not base_all_met or (config.base_cap + elite_lux_bonus) < config.sat_max:
                has_unmet_necessity = True
        else:
            for good_id in sorted(nec_map.keys()):
                if not sat_lookup.get((cls, good_id), False):
                    has_unmet_necessity = True
                    unmet_penalty += nec_map[good_id]

        if has_unmet_necessity:
            ratio = cur / config.sat_max
            speed_factor = max(config.shortage_min_speed_ratio, ratio)
            new_val = cur - unmet_penalty * speed_factor
            updated[cls] = max(Fraction(0), new_val)
        else:
            cons_map = consumer_good_bonuses.get(cls, {})
            if not cons_map:
                target = config.sat_max
            else:
                bonus = Fraction(0)
                for good_id in sorted(cons_map.keys()):
                    if sat_lookup.get((cls, good_id), False):
                        bonus += cons_map[good_id]
                target = min(config.sat_max, config.base_cap + bonus)

            if cur < target:
                updated[cls] = min(target, cur + config.rise_step)
            elif cur > target:
                updated[cls] = max(target, cur - config.fall_step)
            else:
                updated[cls] = cur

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


def run_daily_population_flow(
    *,
    populations: dict[ResidentClass, int],
    satisfactions: dict[ResidentClass, Fraction],
    total_beds: int,
    workshops: tuple[WorkshopLaborState, ...],
    config: PopulationFlowConfig,
    remainders: PopulationRemainderBuckets | None = None,
) -> PopulationFlowReport:
    """嚴格依 economy_v7.md §6 五步順序執行同日人口流動（含小數餘數滾存與條件中斷歸零）。

    順序：
    1. 升級（由高至低：精英→富人、中產→精英、貧民→中產；優先挑失業者，再按在職比例抽調）
    2. 本城補職（本城合資格失業者補進同階層職缺；最大餘數法，同分按建築 ID）
    3. 貧民遷入（看貧民滿意度與空床；先補剩餘貧民職缺，無職缺看失業貧民閾值）
    4. 本輪仍失業者降級（精英→中產、中產→貧民，同時判定只降一級，不當日補職）
    5. 富人退級與各階層離城（離城優先挑失業者；貧民受貧民保底限制；空職與空床留到下輪）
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
    ws_by_class: dict[ResidentClass, list[WorkshopLaborState]] = {
        cls: [] for cls in EMPLOYABLE_CLASSES
    }
    employed_by_class: dict[ResidentClass, int] = {
        cls: 0 for cls in EMPLOYABLE_CLASSES
    }
    vacancies_by_class: dict[ResidentClass, int] = {
        cls: 0 for cls in EMPLOYABLE_CLASSES
    }
    for w in sorted_ws:
        wid = w.workshop_id
        act = w.active_workers
        tgt = w.target_max_workers
        ws_workers[wid] = act
        ws_target[wid] = tgt
        wcls = w.worker_class
        ws_by_class[wcls].append(w)
        employed_by_class[wcls] += act
        if tgt > act:
            vacancies_by_class[wcls] += tgt - act

    def _employed(cls: ResidentClass) -> int:
        return employed_by_class[cls]

    def _unemployed(cls: ResidentClass) -> int:
        return pops[cls] - employed_by_class[cls]

    def _total_vacancies(cls: ResidentClass) -> int:
        return vacancies_by_class[cls]

    def _remove_from_class_workers(cls: ResidentClass, count: int) -> None:
        """優先由失業者扣除，不足時按各工坊在職人數比例（最大餘數法，同分按建築 ID）抽調。"""
        if count <= 0:
            return
        unemp = pops[cls] - employed_by_class[cls]
        from_employed = count - unemp
        if from_employed > 0:
            active_weights = tuple(
                (w.workshop_id, act)
                for w in ws_by_class[cls]
                if (act := ws_workers[w.workshop_id]) > 0
            )
            taken = allocate_largest_remainder(from_employed, active_weights)
            emp_delta = 0
            vac_delta = 0
            for bid, dec in taken.items():
                if dec > 0:
                    old_act = ws_workers[bid]
                    new_act = old_act - dec
                    ws_workers[bid] = new_act
                    emp_delta += dec
                    tgt = ws_target[bid]
                    old_vac = tgt - old_act
                    if old_vac < 0:
                        old_vac = 0
                    new_vac = tgt - new_act
                    if new_vac < 0:
                        new_vac = 0
                    vac_delta += new_vac - old_vac
            employed_by_class[cls] -= emp_delta
            vacancies_by_class[cls] += vac_delta

    def _assign_to_class_vacancies(cls: ResidentClass, count: int) -> None:
        if count <= 0:
            return
        vac_weights = tuple(
            (w.workshop_id, vac)
            for w in ws_by_class[cls]
            if (vac := ws_target[w.workshop_id] - ws_workers[w.workshop_id]) > 0
        )
        added = allocate_largest_remainder(count, vac_weights)
        emp_delta = 0
        vac_delta = 0
        for bid, inc in added.items():
            if inc > 0:
                old_act = ws_workers[bid]
                new_act = old_act + inc
                ws_workers[bid] = new_act
                emp_delta += inc
                tgt = ws_target[bid]
                old_vac = tgt - old_act
                new_vac = tgt - new_act
                vac_delta += (new_vac if new_vac > 0 else 0) - old_vac
        employed_by_class[cls] += emp_delta
        vacancies_by_class[cls] += vac_delta

    # 驗證期初合法性（各階層在職人數不得超過該階層人口）
    for cls in EMPLOYABLE_CLASSES:
        if _employed(cls) > pops[cls]:
            raise ValueError(
                f"Initial employed({_employed(cls)}) > population({pops[cls]}) for {cls.value}"
            )

    start_total_pop = sum(pops.values())
    # 離城當日釋出的床位不供同日遷入，故先在步驟 1–3 前鎖定空床基準
    empty_beds_for_today = max(0, total_beds - start_total_pop)

    # === 步驟 1：升級（由高至低：精英→富人，中產→精英，貧民→中產） ===
    upgraded_e_to_r, next_upgrade_rem[ResidentClass.ELITE] = _accumulate_and_take(
        prev_rem.upgrade_by_class.get(ResidentClass.ELITE, Fraction(0)),
        Fraction(pops[ResidentClass.ELITE], 1) * config.daily_upgrade_rate_cap,
        condition_met=(
            pops[ResidentClass.ELITE] > 0
            and sats[ResidentClass.ELITE] >= config.sat_max
        ),
        hard_cap=pops[ResidentClass.ELITE],
    )
    if upgraded_e_to_r > 0:
        _remove_from_class_workers(ResidentClass.ELITE, upgraded_e_to_r)
        pops[ResidentClass.ELITE] -= upgraded_e_to_r
        pops[ResidentClass.RICH] += upgraded_e_to_r

    elite_vac = _total_vacancies(ResidentClass.ELITE)
    upgraded_m_to_e, next_upgrade_rem[ResidentClass.MIDDLE] = _accumulate_and_take(
        prev_rem.upgrade_by_class.get(ResidentClass.MIDDLE, Fraction(0)),
        Fraction(pops[ResidentClass.MIDDLE], 1) * config.daily_upgrade_rate_cap,
        condition_met=(
            pops[ResidentClass.MIDDLE] > 0
            and sats[ResidentClass.MIDDLE] >= config.sat_max
            and elite_vac > 0
        ),
        hard_cap=min(pops[ResidentClass.MIDDLE], elite_vac),
    )
    if upgraded_m_to_e > 0:
        _remove_from_class_workers(ResidentClass.MIDDLE, upgraded_m_to_e)
        pops[ResidentClass.MIDDLE] -= upgraded_m_to_e
        pops[ResidentClass.ELITE] += upgraded_m_to_e
        _assign_to_class_vacancies(ResidentClass.ELITE, upgraded_m_to_e)

    middle_vac = _total_vacancies(ResidentClass.MIDDLE)
    upgraded_p_to_m, next_upgrade_rem[ResidentClass.POOR] = _accumulate_and_take(
        prev_rem.upgrade_by_class.get(ResidentClass.POOR, Fraction(0)),
        Fraction(pops[ResidentClass.POOR], 1) * config.daily_upgrade_rate_cap,
        condition_met=(
            pops[ResidentClass.POOR] > 0
            and sats[ResidentClass.POOR] >= config.sat_max
            and middle_vac > 0
        ),
        hard_cap=min(pops[ResidentClass.POOR], middle_vac),
    )
    if upgraded_p_to_m > 0:
        _remove_from_class_workers(ResidentClass.POOR, upgraded_p_to_m)
        pops[ResidentClass.POOR] -= upgraded_p_to_m
        pops[ResidentClass.MIDDLE] += upgraded_p_to_m
        _assign_to_class_vacancies(ResidentClass.MIDDLE, upgraded_p_to_m)

    # === 步驟 2：本城補職 ===
    local_hired: dict[ResidentClass, int] = {}
    for cls in (ResidentClass.ELITE, ResidentClass.MIDDLE, ResidentClass.POOR):
        hired = min(_unemployed(cls), _total_vacancies(cls))
        _assign_to_class_vacancies(cls, hired)
        local_hired[cls] = hired

    # === 步驟 3：貧民遷入 ===
    poor_vac = _total_vacancies(ResidentClass.POOR)
    unemp_poor_before_mig = _unemployed(ResidentClass.POOR)
    unemp_room = max(0, config.unemployed_poor_migration_threshold - unemp_poor_before_mig)
    max_mig_cap = min(empty_beds_for_today, poor_vac + unemp_room)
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
    migrated_to_jobs = min(total_mig_today, poor_vac)
    migrated_unemployed = total_mig_today - migrated_to_jobs
    if migrated_to_jobs > 0:
        pops[ResidentClass.POOR] += migrated_to_jobs
        _assign_to_class_vacancies(ResidentClass.POOR, migrated_to_jobs)
        empty_beds_for_today -= migrated_to_jobs
    if migrated_unemployed > 0:
        pops[ResidentClass.POOR] += migrated_unemployed
        empty_beds_for_today -= migrated_unemployed

    # === 步驟 4：本輪仍失業者降級（同時判定，每人至多降一級，當日不再補職） ===
    unemp_elite_before_demote = _unemployed(ResidentClass.ELITE)
    unemp_middle_before_demote = _unemployed(ResidentClass.MIDDLE)

    demoted_e_to_m, next_unemp_demote_rem[ResidentClass.ELITE] = _accumulate_and_take(
        prev_rem.unemployed_demote_by_class.get(ResidentClass.ELITE, Fraction(0)),
        Fraction(unemp_elite_before_demote, 1) * config.daily_unemployed_demote_ratio,
        condition_met=(unemp_elite_before_demote > 0),
        hard_cap=unemp_elite_before_demote,
    )
    demoted_m_to_p, next_unemp_demote_rem[ResidentClass.MIDDLE] = _accumulate_and_take(
        prev_rem.unemployed_demote_by_class.get(ResidentClass.MIDDLE, Fraction(0)),
        Fraction(unemp_middle_before_demote, 1) * config.daily_unemployed_demote_ratio,
        condition_met=(unemp_middle_before_demote > 0),
        hard_cap=unemp_middle_before_demote,
    )

    pops[ResidentClass.ELITE] -= demoted_e_to_m
    pops[ResidentClass.MIDDLE] += demoted_e_to_m - demoted_m_to_p
    pops[ResidentClass.POOR] += demoted_m_to_p

    # === 步驟 5：富人退級與各階層離城 ===
    pre_step5_pops = dict(pops)

    rich_deficit = max(
        Fraction(0), config.rich_demote_threshold - sats[ResidentClass.RICH]
    )
    demoted_r_to_e, next_rich_demote_rem = _accumulate_and_take(
        prev_rem.rich_demote,
        Fraction(pre_step5_pops[ResidentClass.RICH], 1)
        * rich_deficit
        * config.rich_demote_speed_per_point,
        condition_met=(
            pre_step5_pops[ResidentClass.RICH] > 0
            and sats[ResidentClass.RICH] < config.rich_demote_threshold
        ),
        hard_cap=pre_step5_pops[ResidentClass.RICH],
    )
    if demoted_r_to_e > 0:
        pops[ResidentClass.RICH] -= demoted_r_to_e
        pops[ResidentClass.ELITE] += demoted_r_to_e

    # 貧民保底（§6 暫定＋D1 鬼城防呆）：未達 25% 保底之一級城市工坊按 0.25 權重留守城鎮人口
    moth_weight = config.mothballed_poor_floor_weight
    m_num = moth_weight.numerator
    m_den = moth_weight.denominator
    vac_ratio = config.poor_floor_vacancy_ratio
    v_num = vac_ratio.numerator
    v_den = vac_ratio.denominator
    scaled_poor_slots = 0
    for w in ws_by_class[ResidentClass.POOR]:
        if w.is_city_owned and m_num > 0:
            tgt_scaled = w.target_max_workers * m_den
            floor_scaled = w.max_workers * m_num
            scaled_poor_slots += tgt_scaled if tgt_scaled >= floor_scaled else floor_scaled
        elif not w.is_mothballed:
            scaled_poor_slots += w.target_max_workers * m_den
    poor_floor = (scaled_poor_slots * v_num) // (m_den * v_den)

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
            if cls in EMPLOYABLE_CLASSES:
                _remove_from_class_workers(cls, actual_leave)
            pops[cls] -= actual_leave
        left_by_class[cls] = actual_leave

    # 若有階層因流動變成空階層（0 人口），滿意度重設為遷入門檻（§6 冷啟動空階層）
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
    )
