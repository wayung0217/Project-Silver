"""測試階段四：階層共用滿意度（方案 a 非線性扣減、消費品收斂、空階層）與 5 步人口流動。"""

from __future__ import annotations

from fractions import Fraction

from silver_sim.fixed_point import Money, Quantity
from silver_sim.population import (
    PopulationFlowConfig,
    SatisfactionConfig,
    WorkshopLaborState,
    allocate_largest_remainder,
    run_daily_population_flow,
    update_class_satisfactions,
)
from silver_sim.settlement import ResidentClass, ResidentConsumptionRecord

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000


def _sat_cfg() -> SatisfactionConfig:
    return SatisfactionConfig(
        sat_max=Fraction(100, 1),
        base_cap=Fraction(80, 1),
        migration_threshold=Fraction(60, 1),
        rise_step=Fraction(5, 1),
        fall_step=Fraction(2, 1),
        shortage_min_speed_ratio=Fraction(10, 100),
    )


def _flow_cfg(
    *,
    upgrade_cap: Fraction = Fraction(20, 100),
    unemp_demote_ratio: Fraction = Fraction(1, 1),
    poor_floor_ratio: Fraction = Fraction(50, 100),
) -> PopulationFlowConfig:
    return PopulationFlowConfig(
        sat_max=Fraction(100, 1),
        migration_threshold=Fraction(60, 1),
        leave_threshold=Fraction(30, 1),
        rich_demote_threshold=Fraction(40, 1),
        daily_upgrade_rate_cap=upgrade_cap,
        daily_unemployed_demote_ratio=unemp_demote_ratio,
        migration_speed_per_point=Fraction(1, 2),
        unemployed_poor_migration_threshold=5,
        leave_speed_per_point=Fraction(5, 100),
        rich_demote_speed_per_point=Fraction(5, 100),
        poor_floor_vacancy_ratio=poor_floor_ratio,
    )


def _rec(cls: ResidentClass, good: str, satisfied: bool) -> ResidentConsumptionRecord:
    q = Quantity.from_whole(1, TEST_QTY_SCALE)
    return ResidentConsumptionRecord(
        resident_class=cls,
        good_id=good,
        demanded=q,
        supplied=q if satisfied else Quantity.zero(TEST_QTY_SCALE),
        satisfied=satisfied,
        payment=Money.zero(TEST_MONEY_SCALE),
    )


def test_largest_remainder_tie_breaks_by_building_id() -> None:
    # 三間工坊缺口同為 10，分配 4 人：每人先拿 1 人（餘數皆 1/3），剩餘 1 人由 ID 最小者拿
    alloc = allocate_largest_remainder(
        4,
        (("ws_c", 10), ("ws_a", 10), ("ws_b", 10)),
    )
    assert alloc == {"ws_a": 2, "ws_b": 1, "ws_c": 1}


def test_empty_class_cold_start_and_nonlinear_shortage_decay_scheme_a() -> None:
    cfg = _sat_cfg()
    # 空階層（富人 = 0 人）滿意度固定等於遷入門檻 60
    # 精英 100 分缺 1 種必需品（權重 20）：扣 20 * (100/100) = 20 -> 80
    # 中產 50 分缺同樣 1 種必需品（權重 20）：扣 20 * (50/100) = 10 -> 40（越低扣越慢！）
    # 貧民 50 分缺 2 種必需品（權重 20 + 10 = 30，疊加）：扣 30 * (50/100) = 15 -> 35
    updated = update_class_satisfactions(
        populations={
            ResidentClass.RICH: 0,
            ResidentClass.ELITE: 10,
            ResidentClass.MIDDLE: 10,
            ResidentClass.POOR: 10,
        },
        current_satisfactions={
            ResidentClass.RICH: Fraction(10, 1),
            ResidentClass.ELITE: Fraction(100, 1),
            ResidentClass.MIDDLE: Fraction(50, 1),
            ResidentClass.POOR: Fraction(50, 1),
        },
        consumption_records=(
            _rec(ResidentClass.ELITE, "rice", False),
            _rec(ResidentClass.MIDDLE, "rice", False),
            _rec(ResidentClass.MIDDLE, "cloth", True),  # 必需品未滿時消費品加成不生效
            _rec(ResidentClass.POOR, "rice", False),
            _rec(ResidentClass.POOR, "salt", False),
        ),
        necessity_shortage_penalties={
            ResidentClass.ELITE: {"rice": Fraction(20, 1)},
            ResidentClass.MIDDLE: {"rice": Fraction(20, 1)},
            ResidentClass.POOR: {"rice": Fraction(20, 1), "salt": Fraction(10, 1)},
        },
        consumer_good_bonuses={
            ResidentClass.MIDDLE: {"cloth": Fraction(20, 1)},
        },
        config=cfg,
    )

    # G43-P7 Quorum: 精英(T1缺rice, T2=0/4 -> 罰 20 + 3*2 = 26 -> 100 - 26 = 74)
    assert updated[ResidentClass.RICH] == Fraction(60, 1)
    assert updated[ResidentClass.ELITE] == Fraction(74, 1)
    assert updated[ResidentClass.MIDDLE] == Fraction(40, 1)
    assert updated[ResidentClass.POOR] == Fraction(35, 1)


def test_consumer_good_target_convergence_separate_rise_and_fall_steps() -> None:
    cfg = _sat_cfg()
    # 中產：必需品全滿、消費品(cloth)缺貨 -> 目標上限為 base_cap=80；原滿意度 90 -> 按 fall_step=2 回落至 88
    # 精英：必需品全滿、消費品(wine)滿足(+20) -> 目標上限 100；原滿意度 82 -> 按 rise_step=5 上升至 87
    # 貧民：無消費品，必需品全滿 -> 目標上限為 sat_max=100；原滿意度 98 -> 上升至 100（不超過上限）
    updated = update_class_satisfactions(
        populations={
            ResidentClass.RICH: 0,
            ResidentClass.ELITE: 10,
            ResidentClass.MIDDLE: 10,
            ResidentClass.POOR: 10,
        },
        current_satisfactions={
            ResidentClass.ELITE: Fraction(82, 1),
            ResidentClass.MIDDLE: Fraction(90, 1),
            ResidentClass.POOR: Fraction(98, 1),
        },
        consumption_records=(
            _rec(ResidentClass.ELITE, "rice", True),
            _rec(ResidentClass.ELITE, "wine", True),
            _rec(ResidentClass.MIDDLE, "rice", True),
            _rec(ResidentClass.MIDDLE, "cloth", False),
            _rec(ResidentClass.POOR, "rice", True),
        ),
        necessity_shortage_penalties={
            ResidentClass.ELITE: {"rice": Fraction(20, 1)},
            ResidentClass.MIDDLE: {"rice": Fraction(20, 1)},
            ResidentClass.POOR: {"rice": Fraction(20, 1)},
        },
        consumer_good_bonuses={
            ResidentClass.ELITE: {"wine": Fraction(20, 1)},
            ResidentClass.MIDDLE: {"cloth": Fraction(20, 1)},
        },
        config=cfg,
    )

    # G43-P7 Quorum: 精英(T1全齊, T2=0/4 < 2 -> 扣 3*2 * (82/100) = 4.92 -> 77.08)
    assert updated[ResidentClass.MIDDLE] == Fraction(88, 1)
    assert updated[ResidentClass.ELITE] == Fraction(1927, 25)
    assert updated[ResidentClass.POOR] == Fraction(100, 1)


def test_elite_upgrade_frees_slot_for_middle_same_day_and_unemployed_first() -> None:
    # 精英 10 人（全滿在職 10/10），滿意度 100 -> 升級速率上限 20% = 2 人升富人（免職缺），釋出 2 個精英職缺
    # 中產 10 人（8 人在職、2 人失業），滿意度 100 -> 升級速率上限 20% = 2 人升精英，剛好補進剛釋出的 2 個精英職缺！
    # 因中產有 2 名失業者，升級優先挑失業者，原本中產工坊 8 名在職員工完全不受打擾！
    workshops = (
        WorkshopLaborState("ws_elite_1", ResidentClass.ELITE, 10, 10, False),
        WorkshopLaborState("ws_mid_1", ResidentClass.MIDDLE, 8, 10, False),
    )
    # G43-P7 統一勞力池 + 40-30-20-10 金字塔 + 餘裕勞力護欄：
    # 總人口 20 -> rich_cap=2；精英 10 + 中產 10，在職 18 -> 餘裕勞力 = 2；
    # 採 0.008 / 0.004 / 0.003 新制速率（本例單日增量 < 1，但中產失業 2 人即刻補進統一勞力池）
    cfg_py = _flow_cfg(upgrade_cap=Fraction(20, 100))
    from dataclasses import replace as _dc_replace
    cfg_py = _dc_replace(
        cfg_py,
        upgrade_rate_elite_to_rich=Fraction(20, 100),
        upgrade_rate_middle_to_elite=Fraction(20, 100),
        upgrade_rate_poor_to_middle=Fraction(20, 100),
        max_rich_ratio=Fraction(50, 100),
        max_elite_ratio=Fraction(60, 100),
        max_elite_plus_rich_ratio=Fraction(80, 100),
    )
    report = run_daily_population_flow(
        populations={
            ResidentClass.RICH: 0,
            ResidentClass.ELITE: 10,
            ResidentClass.MIDDLE: 10,
            ResidentClass.POOR: 0,
        },
        satisfactions={
            ResidentClass.RICH: Fraction(60, 1),
            ResidentClass.ELITE: Fraction(100, 1),
            ResidentClass.MIDDLE: Fraction(100, 1),
            ResidentClass.POOR: Fraction(60, 1),
        },
        total_beds=50,
        workshops=workshops,
        config=cfg_py,
    )

    assert report.upgraded_elite_to_rich == 2
    assert report.upgraded_middle_to_elite == 2
    assert report.populations[ResidentClass.RICH] == 2
    assert report.populations[ResidentClass.ELITE] == 10
    assert report.populations[ResidentClass.MIDDLE] == 8
    by_ws = {w.workshop_id: w.active_workers for w in report.workshops}
    assert by_ws["ws_elite_1"] == 10
    assert by_ws["ws_mid_1"] == 8  # 總人數未增加、無失業勞力故在職人數維持 8


def test_migration_unemployed_demotion_rich_demote_and_poor_floor_leaving() -> None:
    # 場景 1：中產有 4 名失業者，每日降級比例 50% -> 2 名降為貧民（當日不補職）
    # 富人 10 人滿意度 20（低於退級門檻 40 -> 退 10*20*0.05 = 10? 改設滿意度 36 -> deficit=4 -> floor(10*4*0.05)=2 退為精英，不當日再降或補職）
    # 貧民 10 人（在職 8 人、失業 2 人），工坊總職位 10 -> 貧民保底 = floor(10 * 0.5) = 5 人
    # 貧民滿意度 10（低於離城門檻 30，deficit=20 -> raw_leave=floor(10*20*0.05)=10），但受保底 5 人保護，最多只離城 5 人！
    # 離城 5 人優先扣 2 名失業者，再從工坊扣 3 名在職者 -> 工坊剩 5 人在職。
    workshops = (
        WorkshopLaborState("ws_poor_1", ResidentClass.POOR, 8, 10, False),
        WorkshopLaborState("ws_mid_1", ResidentClass.MIDDLE, 6, 6, False),
    )
    report = run_daily_population_flow(
        populations={
            ResidentClass.RICH: 10,
            ResidentClass.ELITE: 0,
            ResidentClass.MIDDLE: 10,  # 6 在職 + 4 失業
            ResidentClass.POOR: 10,  # 8 在職 + 2 失業
        },
        satisfactions={
            ResidentClass.RICH: Fraction(36, 1),  # 低於退級 40，高於離城 30 -> 只退級不離城
            ResidentClass.ELITE: Fraction(60, 1),
            ResidentClass.MIDDLE: Fraction(50, 1),  # 介於離城 30 與遷入 60 之間
            ResidentClass.POOR: Fraction(10, 1),  # 嚴重不滿 -> 觸發離城但受貧民保底保護
        },
        total_beds=100,
        workshops=workshops,
        config=_flow_cfg(
            unemp_demote_ratio=Fraction(50, 100),
            poor_floor_ratio=Fraction(50, 100),
        ),
    )

    # G43-P7 統一勞力池＋移除失業強制降級（中產滿意度 50 >= 退級門檻 40 不退級）；
    # 貧民 10 人 + 全城工坊總上限 16 -> 保底 floor(16 * 0.5) = 8；貧民滿意度 10 -> 離城上限 10 - 8 = 2 人
    assert report.local_hired_by_class[ResidentClass.POOR] == 2
    assert report.demoted_middle_to_poor == 0
    assert report.demoted_rich_to_elite == 2
    assert report.left_by_class[ResidentClass.POOR] == 2
    assert report.populations[ResidentClass.RICH] == 8
    assert report.populations[ResidentClass.ELITE] == 2
    assert report.populations[ResidentClass.MIDDLE] == 10
    assert report.populations[ResidentClass.POOR] == 8


def test_poor_class_consumer_good_ladder_and_rich_no_consumer_goods() -> None:
    cfg = _sat_cfg()
    # 貧民有必需品(rice) + 消費品(beer，也是中產必需品)；若 beer 缺貨則貧民卡在 base_cap=80；
    # 若 beer 滿足(+20) 則貧民目標上限達 100；富人無額外消費品，必需品全滿直接達 100
    no_beer = update_class_satisfactions(
        populations={ResidentClass.POOR: 10, ResidentClass.RICH: 5},
        current_satisfactions={
            ResidentClass.POOR: Fraction(80, 1),
            ResidentClass.RICH: Fraction(98, 1),
        },
        consumption_records=(
            _rec(ResidentClass.POOR, "rice", True),
            _rec(ResidentClass.POOR, "beer", False),
            _rec(ResidentClass.RICH, "rice", True),
            _rec(ResidentClass.RICH, "wine", True),
        ),
        necessity_shortage_penalties={
            ResidentClass.POOR: {"rice": Fraction(20, 1)},
            ResidentClass.RICH: {"rice": Fraction(20, 1), "wine": Fraction(20, 1)},
        },
        consumer_good_bonuses={
            ResidentClass.POOR: {"beer": Fraction(20, 1)},
        },
        config=cfg,
    )
    assert no_beer[ResidentClass.POOR] == Fraction(80, 1)
    assert no_beer[ResidentClass.RICH] == Fraction(100, 1)

    with_beer = update_class_satisfactions(
        populations={ResidentClass.POOR: 10},
        current_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        consumption_records=(
            _rec(ResidentClass.POOR, "rice", True),
            _rec(ResidentClass.POOR, "beer", True),
        ),
        necessity_shortage_penalties={
            ResidentClass.POOR: {"rice": Fraction(20, 1)},
        },
        consumer_good_bonuses={
            ResidentClass.POOR: {"beer": Fraction(20, 1)},
        },
        config=cfg,
    )
    assert with_beer[ResidentClass.POOR] == Fraction(85, 1)


def test_small_city_fractional_remainder_carry_over_and_reset_on_break() -> None:
    # 小城只有 5 名精英，每日升級比例上限 10% -> 每日算出 0.5 人
    # 第 1 天：累積 0.5 -> 升 0 人，餘數桶留 1/2
    # 第 2 天：累積 0.5 + 0.5 = 1.0 -> 升 1 人，餘數桶變 0（精英剩 4 人）
    # 第 3 天：4 * 10% = 0.4 -> 升 0 人，餘數桶留 2/5
    # 第 4 天：精英滿意度跌破滿分（90 < 100）-> 條件中斷，餘數桶立刻歸零！
    from dataclasses import replace as _dc_replace2
    cfg = _dc_replace2(
        _flow_cfg(upgrade_cap=Fraction(10, 100)),
        upgrade_rate_elite_to_rich=Fraction(10, 100),
        max_rich_ratio=Fraction(50, 100),
        rich_promotion_requires_labor_surplus=False,
    )
    workshops = (WorkshopLaborState("ws_e", ResidentClass.ELITE, 5, 10, False),)

    r1 = run_daily_population_flow(
        populations={ResidentClass.ELITE: 5},
        satisfactions={ResidentClass.ELITE: Fraction(100, 1)},
        total_beds=20,
        workshops=workshops,
        config=cfg,
    )
    assert r1.upgraded_elite_to_rich == 0
    assert r1.remainders.upgrade_by_class[ResidentClass.ELITE] == Fraction(1, 2)

    r2 = run_daily_population_flow(
        populations=r1.populations,
        satisfactions={ResidentClass.ELITE: Fraction(100, 1), ResidentClass.RICH: Fraction(60, 1)},
        total_beds=20,
        workshops=r1.workshops,
        config=cfg,
        remainders=r1.remainders,
    )
    assert r2.upgraded_elite_to_rich == 1
    assert r2.populations[ResidentClass.ELITE] == 4
    assert r2.populations[ResidentClass.RICH] == 1
    assert r2.remainders.upgrade_by_class[ResidentClass.ELITE] == Fraction(0)

    r3 = run_daily_population_flow(
        populations=r2.populations,
        satisfactions={ResidentClass.ELITE: Fraction(100, 1), ResidentClass.RICH: Fraction(60, 1)},
        total_beds=20,
        workshops=r2.workshops,
        config=cfg,
        remainders=r2.remainders,
    )
    assert r3.upgraded_elite_to_rich == 0
    assert r3.remainders.upgrade_by_class[ResidentClass.ELITE] == Fraction(2, 5)

    r4 = run_daily_population_flow(
        populations=r3.populations,
        satisfactions={ResidentClass.ELITE: Fraction(90, 1), ResidentClass.RICH: Fraction(60, 1)},
        total_beds=20,
        workshops=r3.workshops,
        config=cfg,
        remainders=r3.remainders,
    )
    assert r4.upgraded_elite_to_rich == 0
    assert r4.remainders.upgrade_by_class[ResidentClass.ELITE] == Fraction(0)


def test_mothballed_poor_floor_weight_prevents_zero_pop_ghost_town() -> None:
    """驗證 P1 鬼城防呆：全一級城市工坊封存時，預設 0 維持既有行為，啟用 0.25 權重可留住基礎城鎮人口（玩家封存廠不計入）。"""
    from dataclasses import replace

    mothballed_workshops = (
        WorkshopLaborState("ws_city_t1", ResidentClass.POOR, 0, 30, True, is_city_owned=True),
        WorkshopLaborState("ws_player_t1", ResidentClass.POOR, 0, 30, True, is_city_owned=False),
    )

    # 預設 mothballed_poor_floor_weight = 0：全數可離城，低滿意度會把 4 人全趕走（L1/L2 舊行為相容）
    cfg_zero = replace(
        _flow_cfg(),
        leave_speed_per_point=Fraction(1, 1),
        mothballed_poor_floor_weight=Fraction(0),
    )
    res_zero = run_daily_population_flow(
        populations={ResidentClass.POOR: 4},
        satisfactions={ResidentClass.POOR: Fraction(0, 1)},
        total_beds=100,
        workshops=mothballed_workshops,
        config=cfg_zero,
    )
    assert res_zero.populations[ResidentClass.POOR] == 0

    # 啟用 0.25 權重：城市封存 30*0.25 = 7.5 算入貧民保底 0.50 -> poor_floor = floor(7.5*0.50) = 3（玩家封存廠不計入）
    cfg_p1 = replace(
        _flow_cfg(),
        leave_speed_per_point=Fraction(1, 1),
        mothballed_poor_floor_weight=Fraction(1, 4),
    )
    res_p1 = run_daily_population_flow(
        populations={ResidentClass.POOR: 4},
        satisfactions={ResidentClass.POOR: Fraction(0, 1)},
        total_beds=100,
        workshops=mothballed_workshops,
        config=cfg_p1,
    )
    assert res_p1.left_by_class[ResidentClass.POOR] == 1
    assert res_p1.populations[ResidentClass.POOR] == 3


def test_monotonic_p1_poor_floor_across_20pct_throttled_and_0pct_city_workshops() -> None:
    """驗證 P1 單調保底：城市一級工坊在 40%(12職位→保底6)、20%(6職位<7.5→保底3)、0%(0<7.5→保底3) 嚴格單調；玩家廠不享 0.25 城市留守權重。"""
    from dataclasses import replace

    cfg = replace(
        _flow_cfg(),
        leave_speed_per_point=Fraction(1, 1),
        poor_floor_vacancy_ratio=Fraction(1, 2),
        mothballed_poor_floor_weight=Fraction(1, 4),
    )

    def _retained_floor(workshops: tuple[WorkshopLaborState, ...]) -> int:
        res = run_daily_population_flow(
            populations={ResidentClass.POOR: 10},
            satisfactions={ResidentClass.POOR: Fraction(0, 1)},
            total_beds=100,
            workshops=workshops,
            config=cfg,
        )
        return res.populations[ResidentClass.POOR]

    # 城市 T1 max=30：40% -> cap=12 -> floor(12*0.5)=6；20% -> cap=6 < 7.5 -> max(6,7.5)=7.5 -> 3；0% -> 3
    pop_40 = _retained_floor(
        (WorkshopLaborState("ws_c", ResidentClass.POOR, 0, 30, False, is_city_owned=True, effective_max_workers=12),)
    )
    pop_20 = _retained_floor(
        (WorkshopLaborState("ws_c", ResidentClass.POOR, 0, 30, False, is_city_owned=True, effective_max_workers=6),)
    )
    pop_0 = _retained_floor(
        (WorkshopLaborState("ws_c", ResidentClass.POOR, 0, 30, True, is_city_owned=True, effective_max_workers=0),)
    )
    assert pop_40 == 6
    assert pop_20 == 3
    assert pop_0 == 3
    assert pop_40 >= pop_20 >= pop_0

    # 玩家 T1 max=30：僅按 effective_max_workers 計（20%->3, 0%->0），無城市 0.25 留守權重
    player_20 = _retained_floor(
        (WorkshopLaborState("ws_p", ResidentClass.POOR, 0, 30, False, is_city_owned=False, effective_max_workers=6),)
    )
    player_0 = _retained_floor(
        (WorkshopLaborState("ws_p", ResidentClass.POOR, 0, 30, True, is_city_owned=False, effective_max_workers=0),)
    )
    assert player_20 == 3
    assert player_0 == 0


def test_wave3_integer_allocate_largest_remainder_exact_tie_break() -> None:
    """Wave 3 等價驗證：純整數 divmod 版 allocate_largest_remainder 在多組平手餘數與亂序輸入下必須與 Fraction 原版完全一致。"""
    cases: tuple[tuple[int, tuple[tuple[str, int], ...]], ...] = (
        (0, (("b_2", 3), ("b_1", 3))),
        (1, (("ws_c", 2), ("ws_a", 2), ("ws_b", 2), ("ws_z", 0))),
        (5, (("ws_3", 4), ("ws_1", 4), ("ws_2", 4), ("ws_0", 2))),
        (7, (("b_d", 10), ("b_b", 5), ("b_a", 5), ("b_c", 0), ("b_e", 3))),
        (13, (("w_9", 7), ("w_2", 7), ("w_5", 7), ("w_1", 11))),
    )
    for total, weights in cases:
        sorted_w = sorted(weights, key=lambda item: item[0])
        ref: dict[str, int] = {bid: 0 for bid, _ in sorted_w}
        if total > 0:
            positive = [(bid, w) for bid, w in sorted_w if w > 0]
            w_sum = sum(w for _, w in positive)
            rems: list[tuple[Fraction, str]] = []
            alloc_sum = 0
            for bid, w in positive:
                exact = Fraction(total * w, w_sum)
                base = exact.numerator // exact.denominator
                ref[bid] = base
                alloc_sum += base
                rems.append((exact - base, bid))
            rems.sort(key=lambda item: (-item[0], item[1]))
            for idx in range(total - alloc_sum):
                ref[rems[idx][1]] += 1
        assert allocate_largest_remainder(total, weights) == ref

    # 穩態人口流動中未更動在職人數之工坊直接保留原實例
    ws_unchanged = WorkshopLaborState("ws_keep", ResidentClass.POOR, 10, 10, False)
    rep = run_daily_population_flow(
        populations={ResidentClass.POOR: 10},
        satisfactions={ResidentClass.POOR: Fraction(60, 1)},
        total_beds=20,
        workshops=(ws_unchanged,),
        config=_flow_cfg(),
    )
    assert rep.workshops[0] is ws_unchanged

