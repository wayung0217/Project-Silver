"""1 年（360 天，每月 30 天）單城 1000 人起步模擬腳本（僅供觀察，使用 config/ 佔位參數）。"""

from __future__ import annotations

from fractions import Fraction

from config.economy_params import (
    DAILY_UNEMPLOYED_DEMOTE_RATIO,
    DAILY_UPGRADE_RATE_CAP,
    INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT,
    LEAVE_SPEED_PER_POINT,
    MIGRATION_SPEED_PER_POINT,
    MONEY_MIN_UNIT_SCALE,
    POOR_FLOOR_VACANCY_RATIO,
    PRICE_BAND0_SWING_RATIO,
    PRICE_BAND0_WIDTH_DAYS,
    PRICE_BAND1_SWING_RATIO,
    PRICE_BAND1_WIDTH_DAYS,
    PRICE_BAND2_BASE_WIDTH_DAYS,
    PRICE_BAND2_HALF_SWING_RATIO,
    PRICE_CEILING_RATIO_OF_BASE,
    PRICE_FLOOR_RATIO_OF_BASE,
    PRICE_SPECIALTY_BAND2_MULTIPLIER,
    QTY_MIN_UNIT_SCALE,
    RENT_ELITE_PER_DAY,
    RENT_MIDDLE_PER_DAY,
    RENT_POOR_PER_DAY,
    RENT_RICH_PER_DAY,
    RICH_DEMOTE_SPEED_PER_POINT,
    SATISFACTION_BASE_CAP,
    SATISFACTION_FALL_STEP,
    SATISFACTION_LEAVE_THRESHOLD,
    SATISFACTION_MAX,
    SATISFACTION_MIGRATION_THRESHOLD,
    SATISFACTION_RICH_DEMOTE_THRESHOLD,
    SATISFACTION_RISE_STEP,
    SATISFACTION_SHORTAGE_MIN_SPEED_RATIO,
    TRADE_TAX_RATE,
    UNEMPLOYED_POOR_MIGRATION_THRESHOLD,
    WAGE_ELITE_PER_DAY,
    WAGE_MIDDLE_PER_DAY,
    WAGE_POOR_PER_DAY,
)
from silver_sim import (
    AccountId,
    AccountType,
    CitySimulationConfig,
    FiveBandPriceModel,
    GoodPriceProfile,
    HousingBuildingSpec,
    Ledger,
    Money,
    PopulationFlowConfig,
    Quantity,
    ResidentClass,
    SatisfactionConfig,
    SingleCitySimulation,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
    WorkshopState,
)


def main() -> None:
    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value

    ledger = Ledger(money_scale=m_scale)
    city_acct = AccountId(AccountType.CITY, "銀港城")
    gov_acct = AccountId(AccountType.GOV, "銀港政府")
    player_acct = AccountId(AccountType.PLAYER, "玩家甲")
    ledger.register_account(city_acct, Money.zero(m_scale))
    ledger.register_account(gov_acct, Money.zero(m_scale))
    ledger.register_account(player_acct, Money.zero(m_scale))

    wh_reg = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "銀港城", "銀港城")
    city_wh = wh_reg.create_warehouse(city_wid)

    base_prices = {
        "grain": Fraction(10, 1),
        "timber": Fraction(12, 1),
        "beer": Fraction(18, 1),
        "tools": Fraction(35, 1),
        "jewelry": Fraction(80, 1),
    }
    elasticities = {
        "grain": Fraction(1, 4),
        "timber": Fraction(1, 2),
        "beer": Fraction(1, 2),
        "tools": Fraction(3, 4),
        "jewelry": Fraction(1, 1),
    }
    initial_stocks = {
        "grain": 20000,
        "timber": 5000,
        "beer": 8000,
        "tools": 4500,
        "jewelry": 1000,
    }
    for gid, qty_whole in initial_stocks.items():
        city_wh.initialize_cold_start(
            gid,
            Quantity.from_whole(qty_whole, q_scale),
            Money.from_whole(int(base_prices[gid]), m_scale),
        )

    profiles = {
        gid: GoodPriceProfile.from_base_ratios(
            base_price=base_prices[gid],
            floor_ratio_of_base=PRICE_FLOOR_RATIO_OF_BASE.value,
            ceiling_ratio_of_base=PRICE_CEILING_RATIO_OF_BASE.value,
            elasticity=elasticities[gid],
            band0_width_days=PRICE_BAND0_WIDTH_DAYS.value,
            band1_width_days=PRICE_BAND1_WIDTH_DAYS.value,
            band2_base_width_days=PRICE_BAND2_BASE_WIDTH_DAYS.value,
            specialty_band2_multiplier=PRICE_SPECIALTY_BAND2_MULTIPLIER.value,
            band2_half_swing_ratio=PRICE_BAND2_HALF_SWING_RATIO.value,
            band1_swing_ratio=PRICE_BAND1_SWING_RATIO.value,
            band0_swing_ratio=PRICE_BAND0_SWING_RATIO.value,
        )
        for gid in base_prices
    }

    workshops = (
        WorkshopState(
            workshop_id="ws_grain",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.POOR,
            active_workers=300,
            max_workers=380,
            is_mothballed=False,
            output_good_id="grain",
            full_output_qty=Quantity.from_whole(1520, q_scale),
        ),
        WorkshopState(
            workshop_id="ws_timber",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.POOR,
            active_workers=150,
            max_workers=200,
            is_mothballed=False,
            output_good_id="timber",
            full_output_qty=Quantity.from_whole(400, q_scale),
        ),
        WorkshopState(
            workshop_id="ws_beer",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.POOR,
            active_workers=150,
            max_workers=200,
            is_mothballed=False,
            output_good_id="beer",
            full_output_qty=Quantity.from_whole(800, q_scale),
            full_input_demands=(("grain", Quantity.from_whole(400, q_scale)),),
        ),
        WorkshopState(
            workshop_id="ws_tools",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.MIDDLE,
            active_workers=250,
            max_workers=320,
            is_mothballed=False,
            output_good_id="tools",
            full_output_qty=Quantity.from_whole(320, q_scale),
            full_input_demands=(("timber", Quantity.from_whole(320, q_scale)),),
        ),
        WorkshopState(
            workshop_id="ws_jewelry",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.ELITE,
            active_workers=120,
            max_workers=160,
            is_mothballed=False,
            output_good_id="jewelry",
            full_output_qty=Quantity.from_whole(160, q_scale),
            full_input_demands=(("tools", Quantity.from_whole(160, q_scale)),),
        ),
    )

    per_capita = {
        ResidentClass.POOR: {"grain": Fraction(1, 1), "beer": Fraction(1, 2)},
        ResidentClass.MIDDLE: {
            "grain": Fraction(1, 1),
            "beer": Fraction(1, 2),
            "tools": Fraction(2, 5),
        },
        ResidentClass.ELITE: {
            "grain": Fraction(1, 1),
            "beer": Fraction(1, 2),
            "tools": Fraction(2, 5),
            "jewelry": Fraction(3, 10),
        },
        ResidentClass.RICH: {
            "grain": Fraction(3, 2),
            "beer": Fraction(1, 1),
            "tools": Fraction(4, 5),
            "jewelry": Fraction(4, 5),
        },
    }
    necessity_penalties = {
        ResidentClass.POOR: {"grain": Fraction(15, 1)},
        ResidentClass.MIDDLE: {"grain": Fraction(15, 1), "beer": Fraction(10, 1)},
        ResidentClass.ELITE: {
            "grain": Fraction(15, 1),
            "beer": Fraction(10, 1),
            "tools": Fraction(10, 1),
        },
        ResidentClass.RICH: {
            "grain": Fraction(15, 1),
            "beer": Fraction(10, 1),
            "tools": Fraction(10, 1),
            "jewelry": Fraction(10, 1),
        },
    }
    consumer_bonuses = {
        ResidentClass.POOR: {"beer": Fraction(20, 1)},
        ResidentClass.MIDDLE: {"tools": Fraction(20, 1)},
        ResidentClass.ELITE: {"jewelry": Fraction(20, 1)},
    }

    cfg = CitySimulationConfig(
        money_scale=m_scale,
        qty_scale=q_scale,
        trade_tax_rate=TRADE_TAX_RATE.value,
        inactive_city_workshop_weight=INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT.value,
        per_capita_consumption=per_capita,
        necessity_shortage_penalties=necessity_penalties,
        consumer_good_bonuses=consumer_bonuses,
        wages_by_class={
            ResidentClass.POOR: WAGE_POOR_PER_DAY.value,
            ResidentClass.MIDDLE: WAGE_MIDDLE_PER_DAY.value,
            ResidentClass.ELITE: WAGE_ELITE_PER_DAY.value,
        },
        rents_by_class={
            ResidentClass.POOR: RENT_POOR_PER_DAY.value,
            ResidentClass.MIDDLE: RENT_MIDDLE_PER_DAY.value,
            ResidentClass.ELITE: RENT_ELITE_PER_DAY.value,
            ResidentClass.RICH: RENT_RICH_PER_DAY.value,
        },
        satisfaction_config=SatisfactionConfig(
            sat_max=SATISFACTION_MAX.value,
            base_cap=SATISFACTION_BASE_CAP.value,
            migration_threshold=SATISFACTION_MIGRATION_THRESHOLD.value,
            rise_step=SATISFACTION_RISE_STEP.value,
            fall_step=SATISFACTION_FALL_STEP.value,
            shortage_min_speed_ratio=SATISFACTION_SHORTAGE_MIN_SPEED_RATIO.value,
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=SATISFACTION_MAX.value,
            migration_threshold=SATISFACTION_MIGRATION_THRESHOLD.value,
            leave_threshold=SATISFACTION_LEAVE_THRESHOLD.value,
            rich_demote_threshold=SATISFACTION_RICH_DEMOTE_THRESHOLD.value,
            daily_upgrade_rate_cap=DAILY_UPGRADE_RATE_CAP.value,
            daily_unemployed_demote_ratio=DAILY_UNEMPLOYED_DEMOTE_RATIO.value,
            migration_speed_per_point=MIGRATION_SPEED_PER_POINT.value,
            unemployed_poor_migration_threshold=UNEMPLOYED_POOR_MIGRATION_THRESHOLD.value,
            leave_speed_per_point=LEAVE_SPEED_PER_POINT.value,
            rich_demote_speed_per_point=RICH_DEMOTE_SPEED_PER_POINT.value,
            poor_floor_vacancy_ratio=POOR_FLOOR_VACANCY_RATIO.value,
        ),
    )

    sim = SingleCitySimulation(
        city_id="銀港城",
        config=cfg,
        price_model=FiveBandPriceModel(profiles),
        tracked_goods=tuple(sorted(base_prices.keys())),
        specialty_goods=frozenset({"grain", "beer"}),
        initial_populations={
            ResidentClass.POOR: 600,
            ResidentClass.MIDDLE: 250,
            ResidentClass.ELITE: 120,
            ResidentClass.RICH: 30,
        },
        initial_satisfactions={
            ResidentClass.POOR: Fraction(70, 1),
            ResidentClass.MIDDLE: Fraction(70, 1),
            ResidentClass.ELITE: Fraction(70, 1),
            ResidentClass.RICH: Fraction(70, 1),
        },
        housing_buildings=(
            HousingBuildingSpec("city_prime", city_acct, beds=500, location_score=100),
            HousingBuildingSpec("city_mid", city_acct, beds=500, location_score=50),
            HousingBuildingSpec("player_suburb", player_acct, beds=500, location_score=10),
        ),
        workshops=workshops,
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
    )

    def _print_snapshot(month: int, day: int, max_imb: int) -> None:
        pops = sim.populations
        total_pop = sum(pops.values())
        sats = sim.satisfactions
        g_qty = float(city_wh.quantity_of("grain").to_fraction())
        g_p = float(sim.market.current_price("grain"))
        g_b = int(sim.market.current_band("grain"))
        t_qty = float(city_wh.quantity_of("tools").to_fraction())
        t_p = float(sim.market.current_price("tools"))
        t_b = int(sim.market.current_band("tools"))
        j_qty = float(city_wh.quantity_of("jewelry").to_fraction())
        c_m = float(ledger.balance_of(city_acct).to_fraction())
        p_m = float(ledger.balance_of(player_acct).to_fraction())
        print(
            f"M{month:02d}(D{day:03d}) | "
            f"總口:{total_pop} [貧{pops[ResidentClass.POOR]}/中{pops[ResidentClass.MIDDLE]}/精{pops[ResidentClass.ELITE]}/富{pops[ResidentClass.RICH]}] | "
            f"滿意[貧{float(sats[ResidentClass.POOR]):.0f}/中{float(sats[ResidentClass.MIDDLE]):.0f}/精{float(sats[ResidentClass.ELITE]):.0f}/富{float(sats[ResidentClass.RICH]):.0f}] | "
            f"糧:{g_qty:.0f}({g_p:.2f}/B{g_b}) 工具:{t_qty:.0f}({t_p:.2f}/B{t_b}) 珠寶:{j_qty:.0f} | "
            f"城錢:{c_m:.0f} 玩租:{p_m:.0f} | 最大守恆差:{max_imb}"
        )

    _print_snapshot(0, 0, 0)
    max_imbalance = 0
    for day in range(1, 361):
        rep = sim.advance_day()
        imb = abs(rep.settlement.money_conservation.imbalance.raw)
        if imb > max_imbalance:
            max_imbalance = imb
        if day % 30 == 0:
            _print_snapshot(day // 30, day, max_imbalance)


if __name__ == "__main__":
    main()
