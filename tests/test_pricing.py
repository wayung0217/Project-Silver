"""測試每日消耗量計算與五段式折線價格模型（0–4 燈號、特產加寬、對稱彈性、梯形積分）。"""

from __future__ import annotations

from fractions import Fraction

from silver_sim.fixed_point import Quantity
from silver_sim.pricing import (
    FiveBandPriceModel,
    GoodPriceProfile,
    PriceBand,
    WorkshopDemandSpec,
    compute_city_daily_consumption,
)

TEST_QTY_SCALE = 1000


def _make_profile(
    *,
    base_price: Fraction = Fraction(100, 1),
    price_floor: Fraction = Fraction(20, 1),
    price_ceiling: Fraction = Fraction(250, 1),
    elasticity: Fraction = Fraction(1, 1),
) -> GoodPriceProfile:
    # 測試專用參數，完全不依賴 config/ 佔位值：
    # Band 0: [0, 3) 天
    # Band 1: [3, 10) 天（寬 7 天）
    # Band 2（非特產）: [10, 20] 天（寬 10 天，中點 15 天 = base_price）
    # Band 2（特產 x2）: [10, 30] 天（寬 20 天，往高庫存側加寬，中點 20 天 = base_price）
    # Band 3（非特產）: (20, 27] 天（寬 7 天，與 Band 1 對稱）
    # Band 4（非特產）: > 27 天（斜率與 Band 0 對稱，直到觸及地板價後卡平）
    return GoodPriceProfile(
        base_price=base_price,
        price_floor=price_floor,
        price_ceiling=price_ceiling,
        elasticity=elasticity,
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
        band0_swing_ratio=Fraction(60, 100),
    )


def test_daily_consumption_scheme_a_weights_and_player_exclusion() -> None:
    workshops = (
        # 城市工坊、未封存、未滿編（6/10 人）：按 6/10 計入 -> 6 單位米
        WorkshopDemandSpec(
            workshop_id="ws_city_partial",
            is_city_owned=True,
            is_mothballed=False,
            active_workers=6,
            max_workers=10,
            full_input_demands=(("rice", Quantity.from_whole(10, TEST_QTY_SCALE)),),
        ),
        # 城市工坊、已封存：按 滿編(50) × inactive_weight 計入
        WorkshopDemandSpec(
            workshop_id="ws_city_mothballed",
            is_city_owned=True,
            is_mothballed=True,
            active_workers=10,
            max_workers=10,
            full_input_demands=(("rice", Quantity.from_whole(50, TEST_QTY_SCALE)),),
        ),
        # 城市工坊、無員工：按 滿編(40) × inactive_weight 計入
        WorkshopDemandSpec(
            workshop_id="ws_city_empty",
            is_city_owned=True,
            is_mothballed=False,
            active_workers=0,
            max_workers=10,
            full_input_demands=(("rice", Quantity.from_whole(40, TEST_QTY_SCALE)),),
        ),
        # 玩家工坊、滿編運作中：不論權重為何一律不計入城市消耗量
        WorkshopDemandSpec(
            workshop_id="ws_player_active",
            is_city_owned=False,
            is_mothballed=False,
            active_workers=10,
            max_workers=10,
            full_input_demands=(
                ("rice", Quantity.from_whole(100, TEST_QTY_SCALE)),
                ("iron", Quantity.from_whole(20, TEST_QTY_SCALE)),
            ),
        ),
    )
    residents = {
        "rice": Quantity.from_whole(10, TEST_QTY_SCALE),
        "cloth": Quantity.from_whole(4, TEST_QTY_SCALE),
    }

    # 權重 100%（防死亡螺旋）：10 + 6 + 50 + 40 = 106
    snap_full = compute_city_daily_consumption(
        resident_entitled_demands=residents,
        workshops=workshops,
        inactive_city_workshop_weight=Fraction(1, 1),
    )
    assert snap_full.consumption_of("rice") == Fraction(106, 1)
    assert snap_full.consumption_of("cloth") == Fraction(4, 1)
    assert snap_full.consumption_of("iron") == Fraction(0, 1)
    assert snap_full.list_goods() == ("cloth", "rice")

    # 權重 50%：10 + 6 + 25 + 20 = 61
    snap_half = compute_city_daily_consumption(
        resident_entitled_demands=residents,
        workshops=workshops,
        inactive_city_workshop_weight=Fraction(1, 2),
    )
    assert snap_half.consumption_of("rice") == Fraction(61, 1)
    assert snap_half.consumption_of("iron") == Fraction(0, 1)

    # 權重 0%：10 + 6 = 16
    snap_zero = compute_city_daily_consumption(
        resident_entitled_demands=residents,
        workshops=workshops,
        inactive_city_workshop_weight=Fraction(0, 1),
    )
    assert snap_zero.consumption_of("rice") == Fraction(16, 1)


def test_per_good_floor_and_ceiling_scale_with_each_goods_base_price() -> None:
    rice = GoodPriceProfile.from_base_ratios(
        base_price=Fraction(10, 1),
        floor_ratio_of_base=Fraction(20, 100),
        ceiling_ratio_of_base=Fraction(250, 100),
        elasticity=Fraction(1, 2),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
        band0_swing_ratio=Fraction(60, 100),
    )
    silk = GoodPriceProfile.from_base_ratios(
        base_price=Fraction(200, 1),
        floor_ratio_of_base=Fraction(20, 100),
        ceiling_ratio_of_base=Fraction(250, 100),
        elasticity=Fraction(1, 1),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
        band0_swing_ratio=Fraction(60, 100),
    )
    spice_custom = GoodPriceProfile.from_base_ratios(
        base_price=Fraction(300, 1),
        floor_ratio_of_base=Fraction(20, 100),
        ceiling_ratio_of_base=Fraction(250, 100),
        elasticity=Fraction(1, 1),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
        band0_swing_ratio=Fraction(60, 100),
        price_floor_override=Fraction(45, 1),
        price_ceiling_override=Fraction(900, 1),
    )

    assert rice.price_floor == Fraction(2, 1)
    assert rice.price_ceiling == Fraction(25, 1)
    assert silk.price_floor == Fraction(40, 1)
    assert silk.price_ceiling == Fraction(500, 1)
    assert spice_custom.price_floor == Fraction(45, 1)
    assert spice_custom.price_ceiling == Fraction(900, 1)


def test_five_bands_gentle_equilibrium_and_specialty_rightward_widening() -> None:
    model = FiveBandPriceModel({"rice": _make_profile()})
    daily = Fraction(10, 1)

    # 非特產：Band 0 (<3天), Band 1 ([3,10)), Band 2 ([10,20]), Band 3 ((20,27]), Band 4 (>27)
    assert model.band_at("rice", Quantity.from_whole(0, TEST_QTY_SCALE), daily, is_specialty=False) is PriceBand.BAND_0_CRITICAL
    assert model.band_at("rice", Quantity.from_whole(30, TEST_QTY_SCALE), daily, is_specialty=False) is PriceBand.BAND_1_SHORTAGE
    assert model.band_at("rice", Quantity.from_whole(100, TEST_QTY_SCALE), daily, is_specialty=False) is PriceBand.BAND_2_EQUILIBRIUM
    assert model.band_at("rice", Quantity.from_whole(150, TEST_QTY_SCALE), daily, is_specialty=False) is PriceBand.BAND_2_EQUILIBRIUM
    assert model.band_at("rice", Quantity.from_whole(200, TEST_QTY_SCALE), daily, is_specialty=False) is PriceBand.BAND_2_EQUILIBRIUM
    assert model.band_at("rice", Quantity.from_whole(250, TEST_QTY_SCALE), daily, is_specialty=False) is PriceBand.BAND_3_SURPLUS
    assert model.band_at("rice", Quantity.from_whole(280, TEST_QTY_SCALE), daily, is_specialty=False) is PriceBand.BAND_4_GLUT

    # 非特產 2 級中點（15天 = 150 庫存）恰好為基準價 100，兩端為 105 與 95（微幅滑動）
    assert model.price_at("rice", Quantity.from_whole(100, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(105, 1)
    assert model.price_at("rice", Quantity.from_whole(150, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(100, 1)
    assert model.price_at("rice", Quantity.from_whole(200, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(95, 1)

    # 特產城市：2 級往右加寬至 [10, 30] 天；原本 25 天在非特產是 3 級，在特產仍是 2 級！
    assert model.band_at("rice", Quantity.from_whole(250, TEST_QTY_SCALE), daily, is_specialty=True) is PriceBand.BAND_2_EQUILIBRIUM
    # 特產城市的缺貨線（Band 0 / Band 1 邊界）保持不變
    assert model.band_at("rice", Quantity.from_whole(29, TEST_QTY_SCALE), daily, is_specialty=True) is PriceBand.BAND_0_CRITICAL
    assert model.band_at("rice", Quantity.from_whole(99, TEST_QTY_SCALE), daily, is_specialty=True) is PriceBand.BAND_1_SHORTAGE
    # 特產 2 級中點（20 天 = 200 庫存）恰好為基準價 100
    assert model.price_at("rice", Quantity.from_whole(200, TEST_QTY_SCALE), daily, is_specialty=True) == Fraction(100, 1)


def test_symmetric_elasticity_and_low_elasticity_staple_depth() -> None:
    # 便宜必需品用低彈性 1/2，一般貨物用高彈性 1
    model = FiveBandPriceModel(
        {
            "rice_low_e": _make_profile(elasticity=Fraction(1, 2)),
            "silk_high_e": _make_profile(elasticity=Fraction(1, 1)),
        }
    )
    daily = Fraction(10, 1)

    # 對稱性驗證：從 2 級下緣往左 7 天（進 Band 1 到 d=3）的漲幅 == 從 2 級上緣往右 7 天（進 Band 3 到 d=27）的跌幅
    p_d1 = model.price_at("silk_high_e", Quantity.from_whole(30, TEST_QTY_SCALE), daily, is_specialty=False)
    p_d2_low = model.price_at("silk_high_e", Quantity.from_whole(100, TEST_QTY_SCALE), daily, is_specialty=False)
    p_d2_high = model.price_at("silk_high_e", Quantity.from_whole(200, TEST_QTY_SCALE), daily, is_specialty=False)
    p_d3 = model.price_at("silk_high_e", Quantity.from_whole(270, TEST_QTY_SCALE), daily, is_specialty=False)
    assert (p_d1 - p_d2_low) == (p_d2_high - p_d3) == Fraction(25, 1)

    # 低彈性米在相同天數偏移下，價格波動嚴格小於高彈性絲綢
    rice_d1 = model.price_at("rice_low_e", Quantity.from_whole(30, TEST_QTY_SCALE), daily, is_specialty=False)
    rice_d2_low = model.price_at("rice_low_e", Quantity.from_whole(100, TEST_QTY_SCALE), daily, is_specialty=False)
    assert (rice_d1 - rice_d2_low) < (p_d1 - p_d2_low)


def test_zero_consumption_returns_price_floor_and_band4() -> None:
    model = FiveBandPriceModel({"spice": _make_profile(price_floor=Fraction(20, 1))})
    zero_daily = Fraction(0, 1)

    assert model.band_at("spice", Quantity.from_whole(0, TEST_QTY_SCALE), zero_daily, is_specialty=False) is PriceBand.BAND_4_GLUT
    assert model.price_at("spice", Quantity.from_whole(0, TEST_QTY_SCALE), zero_daily, is_specialty=False) == Fraction(20, 1)
    assert model.price_at("spice", Quantity.from_whole(500, TEST_QTY_SCALE), zero_daily, is_specialty=False) == Fraction(20, 1)

    # 面積 = 地板價 * 數量
    val = model.trade_value(
        "spice",
        Quantity.from_whole(0, TEST_QTY_SCALE),
        Quantity.from_whole(50, TEST_QTY_SCALE),
        zero_daily,
        is_specialty=False,
    )
    assert val == Fraction(1000, 1)


def test_integral_area_additivity_roundtrip_cancellation_and_city_size_scaling() -> None:
    model = FiveBandPriceModel({"rice": _make_profile()})
    daily = Fraction(10, 1)

    q0 = Quantity.from_whole(20, TEST_QTY_SCALE)  # Band 0 (2 天)
    q1 = Quantity.from_whole(120, TEST_QTY_SCALE)  # Band 2 (12 天)
    q2 = Quantity.from_whole(320, TEST_QTY_SCALE)  # Band 4 (32 天，跨所有 5 段!)

    # 拆單積分 == 整單積分（精確相等，零浮點誤差）
    whole = model.trade_value("rice", q0, q2, daily, is_specialty=False)
    part1 = model.trade_value("rice", q0, q1, daily, is_specialty=False)
    part2 = model.trade_value("rice", q1, q2, daily, is_specialty=False)
    assert part1 + part2 == whole

    # 買入與賣回面積完全抵銷
    buy_area = model.trade_value("rice", q2, q0, daily, is_specialty=False)
    sell_area = model.trade_value("rice", q0, q2, daily, is_specialty=False)
    assert buy_area == sell_area == whole

    # 大城 vs 小城：同起始可支撐天數（15 天）拋售同樣 50 單位貨，大城價格跌幅嚴格小於小城
    small_daily = Fraction(10, 1)
    big_daily = Fraction(100, 1)
    small_p_before = model.price_at("rice", Quantity.from_whole(150, TEST_QTY_SCALE), small_daily, is_specialty=False)
    small_p_after = model.price_at("rice", Quantity.from_whole(200, TEST_QTY_SCALE), small_daily, is_specialty=False)
    big_p_before = model.price_at("rice", Quantity.from_whole(1500, TEST_QTY_SCALE), big_daily, is_specialty=False)
    big_p_after = model.price_at("rice", Quantity.from_whole(1550, TEST_QTY_SCALE), big_daily, is_specialty=False)

    assert small_p_before == big_p_before == Fraction(100, 1)
    assert (big_p_before - big_p_after) < (small_p_before - small_p_after)
