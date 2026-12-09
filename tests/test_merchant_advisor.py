"""測試 L3B 大商賈跨港交叉情報顧問（merchant_advisor）之情報衛生、產銷分離、四象限與權重計算。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim import (
    CityMarketIntel,
    FiveBandPriceModel,
    GoodPriceProfile,
    MarketQuadrant,
    MerchantAdvisorConfig,
    PriceBand,
    Quantity,
    analyze_external_good_view,
    classify_good_quadrant,
    compute_expansion_priority_score,
    filter_fresh_external_intels,
)
from silver_sim.pricing import DailyConsumptionSnapshot

QTY_SCALE = 1000
MONEY_SCALE = 100
TAX_RATE = Fraction(2, 100)


def _profile(base: int) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 5),
        price_ceiling=Fraction(base * 5, 2),
        elasticity=Fraction(1, 2),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _advisor_cfg() -> MerchantAdvisorConfig:
    return MerchantAdvisorConfig(
        high_price_ratio_of_base=Fraction(105, 100),
        hot_shortage_price_ratio_of_base=Fraction(115, 100),
        local_shortage_band_day_ratio=Fraction(50, 100),
        local_tight_stock_days=Fraction(15, 1),
        export_local_max_stock_days=Fraction(22, 1),
        external_shortage_port_ratio=Fraction(25, 100),
        external_producer_glut_port_ratio=Fraction(50, 100),
        external_priority_bonus_weight=Fraction(15, 100),
        mothball_extreme_glut_stock_days=Fraction(90, 1),
        intel_max_age_days=30,
    )


def _make_intel(
    city_id: str,
    *,
    observed_tick: int,
    stock_whole: int,
    cons_whole: int = 10,
    true_cons_whole: int | None = None,
    is_specialty: bool = False,
    good_id: str = "wine",
    base_price: int = 20,
) -> CityMarketIntel:
    model = FiveBandPriceModel({good_id: _profile(base_price)})
    ref_cons = DailyConsumptionSnapshot.from_mapping({good_id: Fraction(cons_whole, 1)})
    true_val = cons_whole if true_cons_whole is None else true_cons_whole
    true_cons = DailyConsumptionSnapshot.from_mapping({good_id: Fraction(true_val, 1)})
    specs = frozenset({good_id}) if is_specialty else frozenset()
    return CityMarketIntel(
        city_id=city_id,
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=TAX_RATE,
        price_model=model,
        daily_consumption=ref_cons,
        specialty_goods=specs,
        stocks_by_good={good_id: Quantity.from_whole(stock_whole, QTY_SCALE)},
        observed_tick=observed_tick,
        true_daily_consumption=true_cons,
    )


def test_filter_fresh_external_intels_dedup_expiry_and_observer_exclusion() -> None:
    """驗證跨城情報衛生：排除本城、同城只取最新 observed_tick、超時或未來快照全數作廢。"""
    raw_list = [
        _make_intel("self_city", observed_tick=1000, stock_whole=50),
        _make_intel("port_a", observed_tick=900, stock_whole=10),
        _make_intel("port_a", observed_tick=960, stock_whole=20),  # 同城較新覆蓋舊值
        _make_intel("port_b_stale", observed_tick=200, stock_whole=5),  # 年齡 800 > 720 作廢
        _make_intel("port_c_future", observed_tick=1050, stock_whole=5),  # 負年齡作廢
        _make_intel("port_d_edge", observed_tick=280, stock_whole=40),  # 剛好 720 tick 可留
    ]

    filtered = filter_fresh_external_intels(
        raw_list,
        observer_port_id="self_city",
        current_tick=1000,
        max_age_ticks=30 * 24,  # 720 ticks
    )
    assert list(filtered.keys()) == ["port_a", "port_d_edge"]
    assert filtered["port_a"].observed_tick == 960
    assert filtered["port_a"].stock_of("wine") == Quantity.from_whole(20, QTY_SCALE)

    with pytest.raises(ValueError, match="current_tick"):
        filter_fresh_external_intels(
            raw_list, observer_port_id="self_city", current_tick=-1, max_age_ticks=10
        )


def test_analyze_external_good_view_separates_shipping_bottleneck_and_band0_inputs() -> None:
    """驗證產地×銷地交叉檢核：產地過半 4 級判缺船；Band 3 產地不誤判過剩；產地全 0 級單獨標記。"""
    cfg = _advisor_cfg()

    # 1. 孤立港：無外部情報時安全歸零，不崩潰
    empty_view = analyze_external_good_view(
        "wine",
        base_price=Fraction(20, 1),
        fresh_external_intels={},
        config=cfg,
    )
    assert empty_view.has_consumer_intel is False
    assert empty_view.has_producer_intel is False
    assert empty_view.consumer_is_shortage is False
    assert empty_view.producer_is_glutted is False
    assert empty_view.producer_all_band0_critical is False

    # 2. 產地 A 在 Band 4 (stock=450, cons=10 -> > 40d 爆倉), 產地 B 在 Band 2 (stock=150) -> 1/2 = 50% >= 0.50 判產地爆倉；
    #    同時銷地 C 在 Band 0 (stock=10) -> consumer_is_shortage=True, producer_is_glutted=True（缺船假象）
    intels_bottleneck = {
        "prod_a": _make_intel("prod_a", observed_tick=100, stock_whole=450, is_specialty=True),
        "prod_b": _make_intel("prod_b", observed_tick=100, stock_whole=150, is_specialty=True),
        "cons_c": _make_intel("cons_c", observed_tick=100, stock_whole=10, is_specialty=False),
    }
    view_bn = analyze_external_good_view(
        "wine",
        base_price=Fraction(20, 1),
        fresh_external_intels=intels_bottleneck,
        config=cfg,
    )
    assert view_bn.consumer_is_shortage is True
    assert view_bn.producer_ports == 2
    assert view_bn.producer_glut_ports == 1
    assert view_bn.producer_is_glutted is True
    assert view_bn.producer_all_band0_critical is False

    # 3. 產地均位於 Band 3（約 32 天庫存，尚非 Band 4）：不得誤觸發 producer_is_glutted
    intels_b3 = {
        "prod_a": _make_intel("prod_a", observed_tick=100, stock_whole=320, is_specialty=True),
        "prod_b": _make_intel("prod_b", observed_tick=100, stock_whole=330, is_specialty=True),
        "cons_c": _make_intel("cons_c", observed_tick=100, stock_whole=10, is_specialty=False),
    }
    view_b3 = analyze_external_good_view(
        "wine",
        base_price=Fraction(20, 1),
        fresh_external_intels=intels_b3,
        config=cfg,
    )
    assert view_b3.producer_glut_ports == 0
    assert view_b3.producer_is_glutted is False

    # 4. 全部已知產地皆亮 Band 0 (stock=5 -> 0.5d)：producer_all_band0_critical = True
    intels_b0 = {
        "prod_a": _make_intel("prod_a", observed_tick=100, stock_whole=5, is_specialty=True),
        "prod_b": _make_intel("prod_b", observed_tick=100, stock_whole=10, is_specialty=True),
    }
    view_b0 = analyze_external_good_view(
        "wine",
        base_price=Fraction(20, 1),
        fresh_external_intels=intels_b0,
        config=cfg,
    )
    assert view_b0.producer_all_band0_critical is True


def test_classify_good_quadrant_and_priority_bonus() -> None:
    """驗證四象限統一判定與外港缺貨加權排序只在真缺貨且產地未爆倉時給予。"""
    cfg = _advisor_cfg()
    shortage_clean = analyze_external_good_view(
        "wine",
        base_price=Fraction(20, 1),
        fresh_external_intels={
            "prod_a": _make_intel("prod_a", observed_tick=100, stock_whole=150, is_specialty=True),
            "cons_c": _make_intel("cons_c", observed_tick=100, stock_whole=5, is_specialty=False),
        },
        config=cfg,
    )
    shortage_glut = analyze_external_good_view(
        "wine",
        base_price=Fraction(20, 1),
        fresh_external_intels={
            "prod_a": _make_intel("prod_a", observed_tick=100, stock_whole=500, is_specialty=True),
            "cons_c": _make_intel("cons_c", observed_tick=100, stock_whole=5, is_specialty=False),
        },
        config=cfg,
    )

    assert (
        classify_good_quadrant(
            local_band=PriceBand.BAND_4_GLUT,
            extreme_glut=False,
            severe_distress=True,
            local_tight_ok=False,
            ext_view=shortage_clean,
        )
        is MarketQuadrant.INPUT_DISTRESS
    )
    assert (
        classify_good_quadrant(
            local_band=PriceBand.BAND_4_GLUT,
            extreme_glut=False,
            severe_distress=False,
            local_tight_ok=False,
            ext_view=shortage_clean,
        )
        is MarketQuadrant.SHIPPING_BOTTLENECK
    )
    assert (
        classify_good_quadrant(
            local_band=PriceBand.BAND_4_GLUT,
            extreme_glut=True,
            severe_distress=False,
            local_tight_ok=False,
            ext_view=shortage_clean,
        )
        is MarketQuadrant.TRUE_GLUT
    )
    assert (
        classify_good_quadrant(
            local_band=PriceBand.BAND_1_SHORTAGE,
            extreme_glut=False,
            severe_distress=False,
            local_tight_ok=True,
            ext_view=shortage_glut,
        )
        is MarketQuadrant.TRUE_TIGHT
    )
    assert (
        classify_good_quadrant(
            local_band=PriceBand.BAND_2_EQUILIBRIUM,
            extreme_glut=False,
            severe_distress=False,
            local_tight_ok=False,
            ext_view=shortage_glut,
        )
        is MarketQuadrant.EQUILIBRIUM
    )

    score_clean = compute_expansion_priority_score(
        avg_local_price=Fraction(22, 1),
        base_price=Fraction(20, 1),
        ext_view=shortage_clean,
        config=cfg,
    )
    score_glut = compute_expansion_priority_score(
        avg_local_price=Fraction(22, 1),
        base_price=Fraction(20, 1),
        ext_view=shortage_glut,
        config=cfg,
    )
    # 産銷真緊缺有加分 (> 1.10)，缺船爆倉不給外港加分 (== 1.10)
    assert score_glut == Fraction(22, 20)
    assert score_clean > score_glut
