"""測試每日消耗量計算與五段式折線價格模型（0–4 燈號、特產加寬、對稱彈性、梯形積分）。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.fixed_point import Quantity
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
    PriceBand,
    WorkshopDemandSpec,
    WorkshopProductionCapacitySpec,
    compute_city_daily_consumption,
    compute_city_pricing_reference_rate,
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


def test_v8_low_elasticity_flat_middle_and_band0_ceiling_surge() -> None:
    # 糧食（低彈性 0.25）：1–3 級保持深市場平緩波動，0 級嚴重缺貨直衝天花板 25.00，4 級同斜率跌至地板 2.00
    grain_profile = GoodPriceProfile(
        base_price=Fraction(10, 1),
        price_floor=Fraction(2, 1),
        price_ceiling=Fraction(25, 1),
        elasticity=Fraction(1, 4),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )
    model = FiveBandPriceModel({"grain": grain_profile})
    daily = Fraction(10, 1)  # 1 天 = 10 單位

    # 1–3 級平緩範圍 [9.25, 10.75]
    assert model.price_at("grain", Quantity.from_whole(270, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(925, 100)
    assert model.price_at("grain", Quantity.from_whole(200, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(9875, 1000)
    assert model.price_at("grain", Quantity.from_whole(150, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(10, 1)
    assert model.price_at("grain", Quantity.from_whole(100, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(10125, 1000)
    assert model.price_at("grain", Quantity.from_whole(30, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(1075, 100)

    # 0 級線性急衝至天花板價 25.00（每少 1 天急漲 4.75）
    assert model.price_at("grain", Quantity.from_whole(20, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(1550, 100)
    assert model.price_at("grain", Quantity.from_whole(10, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(2025, 100)
    assert model.price_at("grain", Quantity.from_whole(0, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(25, 1)

    # 4 級維持與 0 級完全相同急斜率（4.75 / 天）下跌至地板價 2.00 後卡平
    p_d27 = model.price_at("grain", Quantity.from_whole(270, TEST_QTY_SCALE), daily, is_specialty=False)
    p_d28 = model.price_at("grain", Quantity.from_whole(280, TEST_QTY_SCALE), daily, is_specialty=False)
    p_d0 = model.price_at("grain", Quantity.from_whole(0, TEST_QTY_SCALE), daily, is_specialty=False)
    p_d1 = model.price_at("grain", Quantity.from_whole(10, TEST_QTY_SCALE), daily, is_specialty=False)
    assert (p_d0 - p_d1) == (p_d27 - p_d28) == Fraction(19, 4)
    assert p_d28 == Fraction(9, 2)
    assert model.price_at("grain", Quantity.from_whole(285, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(17, 8)
    assert model.price_at("grain", Quantity.from_whole(290, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(2, 1)
    assert model.price_at("grain", Quantity.from_whole(400, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(2, 1)

    # 跨全部五段之積分面積可加性與買賣抵銷
    splits = [Quantity.from_whole(x, TEST_QTY_SCALE) for x in (0, 30, 100, 200, 270, 290, 400)]
    whole_val = model.trade_value("grain", splits[0], splits[-1], daily, is_specialty=False)
    parts_sum = sum(
        (
            model.trade_value("grain", splits[i], splits[i + 1], daily, is_specialty=False)
            for i in range(len(splits) - 1)
        ),
        Fraction(0),
    )
    assert parts_sum == whole_val
    assert model.trade_value("grain", splits[-1], splits[0], daily, is_specialty=False) == whole_val


def test_v8_extreme_elasticity_band1_ceiling_clamping_fallback() -> None:
    # u1 = 100 * (1 + 2 * 0.30) = 160 > ceiling(120)，4 級安全退回降至 floor(20)
    high_e = GoodPriceProfile(
        base_price=Fraction(100, 1),
        price_floor=Fraction(20, 1),
        price_ceiling=Fraction(120, 1),
        elasticity=Fraction(2, 1),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )
    # 雙端同時夾制（u1=160 > 120 且 u3=40 < 80），不可發生除以零錯誤
    both_clamped = GoodPriceProfile(
        base_price=Fraction(100, 1),
        price_floor=Fraction(80, 1),
        price_ceiling=Fraction(120, 1),
        elasticity=Fraction(2, 1),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )
    model = FiveBandPriceModel({"high_e": high_e, "both_clamped": both_clamped})
    daily = Fraction(10, 1)

    assert model.price_at("high_e", Quantity.from_whole(0, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(120, 1)
    assert model.price_at("high_e", Quantity.from_whole(30, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(120, 1)
    assert model.price_at("high_e", Quantity.from_whole(100, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(110, 1)
    assert model.price_at("high_e", Quantity.from_whole(270, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(40, 1)
    assert model.price_at("high_e", Quantity.from_whole(300, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(20, 1)
    assert model.price_at("high_e", Quantity.from_whole(350, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(20, 1)

    assert model.price_at("both_clamped", Quantity.from_whole(0, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(120, 1)
    assert model.price_at("both_clamped", Quantity.from_whole(150, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(100, 1)
    assert model.price_at("both_clamped", Quantity.from_whole(300, TEST_QTY_SCALE), daily, is_specialty=False) == Fraction(80, 1)


def test_v8_clamped_days_knots_matches_price_at() -> None:
    profile = _make_profile(elasticity=Fraction(1, 4))
    model = FiveBandPriceModel({"rice": profile})
    assert model.profile_of("rice") == profile

    daily = Fraction(10, 1)
    for is_spec in (False, True):
        knots = model.clamped_days_knots("rice", is_specialty=is_spec)
        assert len(knots) >= 2
        for idx in range(len(knots) - 1):
            assert knots[idx][0] < knots[idx + 1][0]
        for d_days, k_price in knots:
            stock_raw = int(d_days * daily * TEST_QTY_SCALE)
            if Fraction(stock_raw, TEST_QTY_SCALE) / daily == d_days:
                assert (
                    model.price_at(
                        "rice",
                        Quantity(raw=stock_raw, scale=TEST_QTY_SCALE),
                        daily,
                        is_specialty=is_spec,
                    )
                    == k_price
                )


def test_compute_city_pricing_reference_rate_rules_and_exclusions() -> None:
    cons = DailyConsumptionSnapshot.from_mapping(
        {"grain": Fraction(10, 1), "salt": Fraction(4, 1)}
    )
    workshops = (
        # 城市擁有、未封存、半數在職 -> 產能貢獻 = 40 * (15/30) = 20
        WorkshopProductionCapacitySpec(
            workshop_id="ws_grain_active",
            is_city_owned=True,
            is_mothballed=False,
            active_workers=15,
            max_workers=30,
            output_good_id="grain",
            full_output_qty=Quantity.from_whole(40, TEST_QTY_SCALE),
        ),
        # 封存工坊 -> 忽略
        WorkshopProductionCapacitySpec(
            workshop_id="ws_grain_mothballed",
            is_city_owned=True,
            is_mothballed=True,
            active_workers=30,
            max_workers=30,
            output_good_id="grain",
            full_output_qty=Quantity.from_whole(100, TEST_QTY_SCALE),
        ),
        # 零人停產 -> 忽略
        WorkshopProductionCapacitySpec(
            workshop_id="ws_grain_idle",
            is_city_owned=True,
            is_mothballed=False,
            active_workers=0,
            max_workers=30,
            output_good_id="grain",
            full_output_qty=Quantity.from_whole(100, TEST_QTY_SCALE),
        ),
        # 玩家工坊 -> 忽略
        WorkshopProductionCapacitySpec(
            workshop_id="ws_grain_player",
            is_city_owned=False,
            is_mothballed=False,
            active_workers=30,
            max_workers=30,
            output_good_id="grain",
            full_output_qty=Quantity.from_whole(100, TEST_QTY_SCALE),
        ),
        # 未消費但有本地產能的出口加工品 -> 納入參考規模 12 * 1 = 12
        WorkshopProductionCapacitySpec(
            workshop_id="ws_cloth_export",
            is_city_owned=True,
            is_mothballed=False,
            active_workers=10,
            max_workers=15,
            output_good_id="cloth",
            full_output_qty=Quantity.from_whole(18, TEST_QTY_SCALE),
        ),
    )

    # weight = 1.0：grain 取 max(10, 20*1)=20，salt 取消耗 4，cloth 取產能 12
    ref1 = compute_city_pricing_reference_rate(
        daily_consumption=cons,
        workshops=workshops,
        local_production_reference_weight=Fraction(1, 1),
    )
    assert ref1.consumption_of("grain") == Fraction(20, 1)
    assert ref1.consumption_of("salt") == Fraction(4, 1)
    assert ref1.consumption_of("cloth") == Fraction(12, 1)

    # weight = 1/4：grain 取 max(10, 20*1/4)=10（不低於消耗量），cloth 取 12*1/4=3
    ref_small_w = compute_city_pricing_reference_rate(
        daily_consumption=cons,
        workshops=workshops,
        local_production_reference_weight=Fraction(1, 4),
    )
    assert ref_small_w.consumption_of("grain") == Fraction(10, 1)
    assert ref_small_w.consumption_of("cloth") == Fraction(3, 1)

    # extra_reference_rates 預留轉口港介面：salt 額外 50 > 4 -> 50
    ref_with_extra = compute_city_pricing_reference_rate(
        daily_consumption=cons,
        workshops=workshops,
        local_production_reference_weight=Fraction(1, 1),
        extra_reference_rates={"salt": Fraction(50, 1)},
    )
    assert ref_with_extra.consumption_of("salt") == Fraction(50, 1)
    assert ref_with_extra.consumption_of("grain") == Fraction(20, 1)

    # weight = 0 完全退回 daily_consumption
    ref_zero_w = compute_city_pricing_reference_rate(
        daily_consumption=cons,
        workshops=workshops,
        local_production_reference_weight=Fraction(0, 1),
    )
    assert ref_zero_w.consumption_of("grain") == Fraction(10, 1)
    assert ref_zero_w.consumption_of("salt") == Fraction(4, 1)
    assert ref_zero_w.consumption_of("cloth") == Fraction(0, 1)

    # 無消耗且無在產產能 -> 維持 0，B2 鎖地板價不變
    ref_zero_all = compute_city_pricing_reference_rate(
        daily_consumption=DailyConsumptionSnapshot.from_mapping({}),
        workshops=workshops[1:4],
        local_production_reference_weight=Fraction(1, 1),
    )
    assert ref_zero_all.consumption_of("grain") == Fraction(0, 1)
    floor_profile = _make_profile()
    model = FiveBandPriceModel({"grain": floor_profile})
    assert (
        model.price_at(
            "grain",
            Quantity.from_whole(10, TEST_QTY_SCALE),
            ref_zero_all.consumption_of("grain"),
            is_specialty=False,
        )
        == floor_profile.price_floor
    )

    with pytest.raises(ValueError, match="local_production_reference_weight"):
        compute_city_pricing_reference_rate(
            daily_consumption=cons,
            workshops=workshops,
            local_production_reference_weight=Fraction(-1, 10),
        )
    with pytest.raises(ValueError, match="extra_reference_rates"):
        compute_city_pricing_reference_rate(
            daily_consumption=cons,
            workshops=workshops,
            local_production_reference_weight=Fraction(1, 1),
            extra_reference_rates={"salt": Fraction(-1, 1)},
        )


def test_compute_city_pricing_reference_rate_symmetric_inactive_and_ramp_floor() -> None:
    """驗證封存／0人空廠保留 0.25 產能基礎參考、在職>0 享 0.50 爬坡保底，且玩家工坊持續排除。"""
    cons = DailyConsumptionSnapshot.from_mapping({"porcelain": Fraction(1, 10)})
    workshops = (
        WorkshopProductionCapacitySpec(
            workshop_id="ws_mothballed",
            is_city_owned=True,
            is_mothballed=True,
            active_workers=0,
            max_workers=10,
            output_good_id="raw_silk",
            full_output_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        ),
        WorkshopProductionCapacitySpec(
            workshop_id="ws_zero_worker_ramp",
            is_city_owned=True,
            is_mothballed=False,
            active_workers=0,
            max_workers=10,
            output_good_id="raw_silk",
            full_output_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        ),
        WorkshopProductionCapacitySpec(
            workshop_id="ws_one_worker_ramp",
            is_city_owned=True,
            is_mothballed=False,
            active_workers=1,
            max_workers=10,
            output_good_id="porcelain",
            full_output_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        ),
        WorkshopProductionCapacitySpec(
            workshop_id="ws_player_porcelain",
            is_city_owned=False,
            is_mothballed=False,
            active_workers=10,
            max_workers=10,
            output_good_id="porcelain",
            full_output_qty=Quantity.from_whole(100, TEST_QTY_SCALE),
        ),
    )

    ref = compute_city_pricing_reference_rate(
        daily_consumption=cons,
        workshops=workshops,
        local_production_reference_weight=Fraction(1, 2),
        inactive_city_workshop_production_weight=Fraction(1, 4),
        active_city_workshop_min_reference_ratio=Fraction(1, 2),
    )
    # raw_silk：2 座封存／0人廠各計 20*0.25 = 5，合計 10 再乘 0.50 = 5（絕不歸零死鎖）
    assert ref.consumption_of("raw_silk") == Fraction(5, 1)
    # porcelain：1 人在職（1/10 < 0.50 保底）計 20*0.50 = 10 再乘 0.50 = 5，玩家廠排除
    assert ref.consumption_of("porcelain") == Fraction(5, 1)

    with pytest.raises(ValueError, match="inactive_city_workshop_production_weight"):
        compute_city_pricing_reference_rate(
            daily_consumption=cons,
            workshops=workshops,
            local_production_reference_weight=Fraction(1, 2),
            inactive_city_workshop_production_weight=Fraction(-1, 10),
        )
    with pytest.raises(ValueError, match="active_city_workshop_min_reference_ratio"):
        compute_city_pricing_reference_rate(
            daily_consumption=cons,
            workshops=workshops,
            local_production_reference_weight=Fraction(1, 2),
            active_city_workshop_min_reference_ratio=Fraction(11, 10),
        )


def test_daily_consumption_snapshot_o1_lookup_and_hashability() -> None:
    """驗證 DailyConsumptionSnapshot 使用 slots 且維持 O(1) 查表、等價比較與可雜湊鍵行為。"""
    snap_a = DailyConsumptionSnapshot.from_mapping(
        {"salt": Fraction(3, 2), "rice": Fraction(12, 1)}
    )
    snap_b = DailyConsumptionSnapshot.from_mapping(
        {"rice": Fraction(12, 1), "salt": Fraction(3, 2)}
    )
    assert not hasattr(snap_a, "__dict__")
    assert snap_a.consumption_of("rice") == Fraction(12, 1)
    assert snap_a.consumption_of("salt") == Fraction(3, 2)
    assert snap_a.consumption_of("silk") == Fraction(0)
    assert snap_a.list_goods() == ("rice", "salt")
    assert snap_a.as_dict() == {"rice": Fraction(12, 1), "salt": Fraction(3, 2)}
    assert snap_a == snap_b
    assert hash(snap_a) == hash(snap_b)
    assert {snap_a: 1}[snap_b] == 1


def test_five_band_exact_integer_fast_paths_match_reference_segments() -> None:
    """驗證 Wave 2 FiveBandPriceModel 純整數價格與積分快路徑與參考 Fraction 分段公式完全 0 誤差。"""
    from silver_sim.pricing import (
        _eval_piecewise_linear_segments,
        _integrate_piecewise_linear_segments,
    )

    profiles = {
        "standard": _make_profile(),
        "clamped": _make_profile(
            base_price=Fraction(100, 1),
            price_floor=Fraction(92, 1),
            price_ceiling=Fraction(106, 1),
            elasticity=Fraction(3, 2),
        ),
    }
    model = FiveBandPriceModel(profiles)
    daily_cases = (Fraction(0), Fraction(10, 1), Fraction(7, 3))

    for gid in ("standard", "clamped"):
        for is_spec in (False, True):
            segs, knots = model._clamped_segments(gid, is_specialty=is_spec)  # noqa: SLF001
            floor_px = profiles[gid].price_floor
            profile = profiles[gid]
            b2_w = (
                profile.band2_base_width_days * profile.specialty_band2_multiplier
                if is_spec
                else profile.band2_base_width_days
            )
            d1 = profile.band0_width_days
            d2l = d1 + profile.band1_width_days
            d2h = d2l + b2_w
            d3 = d2h + profile.band1_width_days

            for daily in daily_cases:
                sample_days: tuple[Fraction, ...]
                if daily == 0:
                    sample_days = (Fraction(0), Fraction(5, 1))
                else:
                    sample_days = (
                        Fraction(0),
                        Fraction(3, 2),
                        d1,
                        d1 + Fraction(1, 100),
                        (d1 + d2l) / 2,
                        d2l,
                        d2h,
                        d3,
                        knots[-1][0],
                        knots[-1][0] + Fraction(15, 1),
                    )
                for d_val in sample_days:
                    stock_f = d_val * daily
                    stock_q = Quantity(
                        raw=round(stock_f * TEST_QTY_SCALE), scale=TEST_QTY_SCALE
                    )
                    exact_d = stock_q.to_fraction() / daily if daily > 0 else Fraction(0)

                    # 1) band_at 參考比對
                    if daily == 0:
                        ref_band = PriceBand.BAND_4_GLUT
                    elif exact_d < d1:
                        ref_band = PriceBand.BAND_0_CRITICAL
                    elif exact_d < d2l:
                        ref_band = PriceBand.BAND_1_SHORTAGE
                    elif exact_d <= d2h:
                        ref_band = PriceBand.BAND_2_EQUILIBRIUM
                    elif exact_d <= d3:
                        ref_band = PriceBand.BAND_3_SURPLUS
                    else:
                        ref_band = PriceBand.BAND_4_GLUT
                    assert model.band_at(gid, stock_q, daily, is_specialty=is_spec) is ref_band

                    # 2) price_at 參考比對
                    ref_price = (
                        floor_px
                        if daily == 0
                        else _eval_piecewise_linear_segments(segs, knots, floor_px, exact_d)
                    )
                    assert model.price_at(gid, stock_q, daily, is_specialty=is_spec) == ref_price

                    # 3) eval_continuous_price_at_stock 任意有理數庫存比對
                    frac_stock = (d_val + Fraction(1, 7)) * daily
                    ref_cont = (
                        floor_px
                        if daily == 0
                        else _eval_piecewise_linear_segments(
                            segs, knots, floor_px, frac_stock / daily
                        )
                    )
                    assert (
                        model.eval_continuous_price_at_stock(
                            gid, frac_stock, daily, is_specialty=is_spec
                        )
                        == ref_cont
                    )

                # 4) trade_value 跨區段買賣對稱比對
                q_lo = Quantity.from_whole(12, TEST_QTY_SCALE)
                q_hi = Quantity.from_whole(275, TEST_QTY_SCALE)
                if daily == 0:
                    ref_val = floor_px * (q_hi.to_fraction() - q_lo.to_fraction())
                else:
                    ref_val = (
                        _integrate_piecewise_linear_segments(
                            segs,
                            knots,
                            floor_px,
                            q_lo.to_fraction() / daily,
                            q_hi.to_fraction() / daily,
                        )
                        * daily
                    )
                assert (
                    model.trade_value(gid, q_lo, q_hi, daily, is_specialty=is_spec)
                    == ref_val
                )
                assert (
                    model.trade_value(gid, q_hi, q_lo, daily, is_specialty=is_spec)
                    == ref_val
                )

