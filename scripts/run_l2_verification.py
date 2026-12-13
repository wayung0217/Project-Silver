"""L2 多城市海圖與跨城船運四大標準情境驗證暨 B1／B2／B3／B4 壓測腳本。

依據 `docs/design/economy_v8.md` §9 與 §10：
- 情境一（B1 專項）：雙城互補＋低彈性必需品補給與 0 級衝天花板（含透支開關診斷最低谷紀錄）
- 情境二：三城三角海圖含純消費城與海上要衝（最短路徑、7B 空船調度、混裝與 7A 斬倉）
- 情境三：玩家自動循環航線（跨城自倉免稅自運原料＋與散商同場限價競爭）
- 情境四（B2 ＋ B3 ＋ B4）：0 消耗地板價防傾銷驗證 ＋ 遷入先佔職缺觀察 ＋ 大海圖極限效能壓測

本腳本以 `config/economy_params.py` 內之集中待定佔位參數為主軸，
搭配明確命名的測試地圖／貨物設定執行模擬，不得視同正式歷史平衡數值。
"""

from __future__ import annotations

import argparse
import json
import resource
import time
from dataclasses import asdict, dataclass
from fractions import Fraction
from pathlib import Path
from typing import Any

from config.economy_params import (
    DAILY_UNEMPLOYED_DEMOTE_RATIO,
    DAILY_UPGRADE_RATE_CAP,
    DEFAULT_GOOD_CARGO_SPACE,
    DEFAULT_ROUTE_SEGMENT_CELLS,
    DEFAULT_SHIP_CARGO_CAPACITY,
    DEFAULT_SHIP_CREW_WAGE_PER_DAY,
    DEFAULT_SHIP_SPEED_CELLS_PER_TICK,
    INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT,
    LEAVE_SPEED_PER_POINT,
    MIGRATION_SPEED_PER_POINT,
    MIN_VOYAGE_TICKS,
    MONEY_MIN_UNIT_SCALE,
    POOR_FLOOR_VACANCY_RATIO,
    PORT_MIN_STAY_TICKS,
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
    TICKS_PER_DAY,
    TRADE_TAX_RATE,
    TRADER_HOP_DISCOUNT_STEP,
    TRADER_IDLE_RECHECK_TICKS,
    TRADER_INITIAL_STAGGER_MAX_TICKS,
    TRADER_INITIAL_STAGGER_SEED,
    TRADER_MAX_CARGO_HOLD_TICKS,
    TRADER_MAX_CARGO_HOPS,
    TRADER_MIN_DISCOUNT_FLOOR_RATIO,
    TRADER_MIN_DISPATCH_PROFIT,
    TRADER_MIN_DISPATCH_ROI,
    TRADER_STARTUP_CAPITAL_MIN_WHOLE,
    TRADER_STARTUP_CAPITAL_ROUND_STEP_WHOLE,
    TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER,
    UNEMPLOYED_POOR_MIGRATION_THRESHOLD,
    WAGE_ELITE_PER_DAY,
    WAGE_MIDDLE_PER_DAY,
    WAGE_POOR_PER_DAY,
)
from silver_sim import (
    AccountId,
    AccountType,
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    CitySimulationConfig,
    FiveBandPriceModel,
    FleetRegistry,
    GoodPriceProfile,
    HousingBuildingSpec,
    Ledger,
    Money,
    MoneyFlowCategory,
    MoneyRounding,
    MultiCityWorld,
    PlayerAutoRoute,
    PopulationFlowConfig,
    PriceBand,
    Quantity,
    ResidentClass,
    SatisfactionConfig,
    SeaChart,
    SeaLane,
    SeaNode,
    SeaNodeType,
    Ship,
    ShipTypeSpec,
    SingleCitySimulation,
    TraderAIConfig,
    TraderAITelemetry,
    TrampTraderAI,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
    WorkshopState,
    WorldSimulationConfig,
)

# === 共用測試貨物代表設定（L2 規則驗證用虛擬測試貨種，非正式平衡數值） ===

ALL_TEST_GOODS: tuple[str, ...] = ("grain", "timber", "beer", "tools", "jewelry")

GOOD_BASE_PRICES: dict[str, Fraction] = {
    "grain": Fraction(10, 1),
    "timber": Fraction(12, 1),
    "beer": Fraction(18, 1),
    "tools": Fraction(35, 1),
    "jewelry": Fraction(80, 1),
}

GOOD_ELASTICITIES: dict[str, Fraction] = {
    "grain": Fraction(1, 4),
    "timber": Fraction(1, 2),
    "beer": Fraction(1, 2),
    "tools": Fraction(3, 4),
    "jewelry": Fraction(3, 2),
}

# 每名全勤工人每日產量與對應單件原料配方，使所有貨品在現行佔位日薪 (1/2/4) 下
# 維持 price_floor < 最低取得成本 < base_price（同時保留合理生產毛利）
UNIT_OUTPUT_PER_WORKER: dict[str, Fraction] = {
    "grain": Fraction(2, 5),  # 1/0.4 = 2.50 > 地板價 2.00
    "timber": Fraction(1, 3),  # 1/(1/3) = 3.00 > 地板價 2.40
    "beer": Fraction(1, 2),  # (1 + 0.5*2.5)/0.5 = 4.50 > 地板價 3.60
    "tools": Fraction(1, 2),  # (2 + 1*3.0)/0.5 = 10.00 > 地板價 7.00
    "jewelry": Fraction(1, 2),  # (4 + 1*10.0)/0.5 = 28.00 > 地板價 16.00
}

BEER_GRAIN_PER_WORKER = Fraction(1, 2)
TOOLS_TIMBER_PER_WORKER = Fraction(1, 1)
JEWELRY_TOOLS_PER_WORKER = Fraction(1, 1)

# 情境共用每人每日消費量與權重
BASE_PER_CAPITA: dict[ResidentClass, dict[str, Fraction]] = {
    ResidentClass.POOR: {
        "grain": Fraction(1, 4),
        "beer": Fraction(1, 20),
    },
    ResidentClass.MIDDLE: {
        "grain": Fraction(1, 4),
        "beer": Fraction(1, 20),
        "tools": Fraction(1, 25),
    },
    ResidentClass.ELITE: {
        "grain": Fraction(1, 4),
        "beer": Fraction(1, 20),
        "tools": Fraction(1, 25),
        "jewelry": Fraction(1, 50),
    },
    ResidentClass.RICH: {
        "grain": Fraction(3, 8),
        "beer": Fraction(1, 10),
        "tools": Fraction(1, 15),
        "jewelry": Fraction(1, 25),
    },
}

BASE_SHORTAGE_PENALTIES: dict[ResidentClass, dict[str, Fraction]] = {
    ResidentClass.POOR: {"grain": Fraction(15, 1)},
    ResidentClass.MIDDLE: {"grain": Fraction(15, 1), "beer": Fraction(8, 1)},
    ResidentClass.ELITE: {
        "grain": Fraction(15, 1),
        "beer": Fraction(8, 1),
        "tools": Fraction(8, 1),
    },
    ResidentClass.RICH: {
        "grain": Fraction(15, 1),
        "beer": Fraction(8, 1),
        "tools": Fraction(8, 1),
        "jewelry": Fraction(8, 1),
    },
}

BASE_CONSUMER_BONUSES: dict[ResidentClass, dict[str, Fraction]] = {
    ResidentClass.POOR: {"beer": Fraction(20, 1)},
    ResidentClass.MIDDLE: {"tools": Fraction(20, 1)},
    ResidentClass.ELITE: {"jewelry": Fraction(20, 1)},
}


def _build_price_model() -> FiveBandPriceModel:
    profiles = {
        gid: GoodPriceProfile.from_base_ratios(
            base_price=GOOD_BASE_PRICES[gid],
            floor_ratio_of_base=PRICE_FLOOR_RATIO_OF_BASE.value,
            ceiling_ratio_of_base=PRICE_CEILING_RATIO_OF_BASE.value,
            elasticity=GOOD_ELASTICITIES[gid],
            band0_width_days=PRICE_BAND0_WIDTH_DAYS.value,
            band1_width_days=PRICE_BAND1_WIDTH_DAYS.value,
            band2_base_width_days=PRICE_BAND2_BASE_WIDTH_DAYS.value,
            specialty_band2_multiplier=PRICE_SPECIALTY_BAND2_MULTIPLIER.value,
            band2_half_swing_ratio=PRICE_BAND2_HALF_SWING_RATIO.value,
            band1_swing_ratio=PRICE_BAND1_SWING_RATIO.value,
        )
        for gid in ALL_TEST_GOODS
    }
    return FiveBandPriceModel(profiles)


def _build_city_config(*, stable_population: bool = False) -> CitySimulationConfig:
    return CitySimulationConfig(
        money_scale=MONEY_MIN_UNIT_SCALE.value,
        qty_scale=QTY_MIN_UNIT_SCALE.value,
        trade_tax_rate=TRADE_TAX_RATE.value,
        inactive_city_workshop_weight=INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT.value,
        per_capita_consumption=BASE_PER_CAPITA,
        necessity_shortage_penalties=BASE_SHORTAGE_PENALTIES,
        consumer_good_bonuses=BASE_CONSUMER_BONUSES,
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
            migration_speed_per_point=(
                Fraction(0, 1)
                if stable_population
                else MIGRATION_SPEED_PER_POINT.value
            ),
            unemployed_poor_migration_threshold=UNEMPLOYED_POOR_MIGRATION_THRESHOLD.value,
            leave_speed_per_point=LEAVE_SPEED_PER_POINT.value,
            rich_demote_speed_per_point=RICH_DEMOTE_SPEED_PER_POINT.value,
            poor_floor_vacancy_ratio=POOR_FLOOR_VACANCY_RATIO.value,
        ),
    )


def _build_world_config() -> WorldSimulationConfig:
    return WorldSimulationConfig(
        money_scale=MONEY_MIN_UNIT_SCALE.value,
        qty_scale=QTY_MIN_UNIT_SCALE.value,
        ticks_per_day=TICKS_PER_DAY.value,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS.value,
        min_voyage_ticks=MIN_VOYAGE_TICKS.value,
        default_good_cargo_space=DEFAULT_GOOD_CARGO_SPACE.value,
    )


def _build_trader_ai_config() -> TraderAIConfig:
    return TraderAIConfig(
        min_dispatch_profit=TRADER_MIN_DISPATCH_PROFIT.value,
        min_dispatch_roi=TRADER_MIN_DISPATCH_ROI.value,
        idle_recheck_ticks=TRADER_IDLE_RECHECK_TICKS.value,
        hop_discount_step=TRADER_HOP_DISCOUNT_STEP.value,
        min_discount_floor_ratio=TRADER_MIN_DISCOUNT_FLOOR_RATIO.value,
        max_cargo_hops=TRADER_MAX_CARGO_HOPS.value,
        max_cargo_hold_ticks=TRADER_MAX_CARGO_HOLD_TICKS.value,
        initial_stagger_max_ticks=TRADER_INITIAL_STAGGER_MAX_TICKS.value,
        initial_stagger_seed=TRADER_INITIAL_STAGGER_SEED.value,
    )


def _total_pop(pops: dict[ResidentClass, int]) -> int:
    return sum(pops.values())


def _count_zombie_fleets(
    reg: FleetRegistry, ai_cfg: TraderAIConfig, current_tick: int
) -> int:
    count = 0
    for fl in reg.list_fleets():
        if fl.owner_account.account_type is not AccountType.TRADER:
            continue
        for gid in fl.cargo_hold.list_active_goods():
            age = fl.cargo_hold.lot_age_of(gid)
            if age is not None and (
                age.hops_held > ai_cfg.max_cargo_hops
                or (current_tick - age.first_loaded_tick)
                >= (ai_cfg.max_cargo_hold_ticks + TICKS_PER_DAY.value)
            ):
                count += 1
                break
    return count


def _make_workshop(
    *,
    ws_id: str,
    owner_account: AccountId,
    warehouse_id: WarehouseId,
    worker_class: ResidentClass,
    workers: int,
    max_workers: int,
    good_id: str,
    qty_scale: int,
) -> WorkshopState:
    out_qty = Quantity.from_fraction_floor(
        UNIT_OUTPUT_PER_WORKER[good_id] * Fraction(max_workers, 1), qty_scale
    )
    inputs: list[tuple[str, Quantity]] = []
    if good_id == "beer":
        inputs.append(
            (
                "grain",
                Quantity.from_fraction_floor(
                    BEER_GRAIN_PER_WORKER * Fraction(max_workers, 1), qty_scale
                ),
            )
        )
    elif good_id == "tools":
        inputs.append(
            (
                "timber",
                Quantity.from_fraction_floor(
                    TOOLS_TIMBER_PER_WORKER * Fraction(max_workers, 1), qty_scale
                ),
            )
        )
    elif good_id == "jewelry":
        inputs.append(
            (
                "tools",
                Quantity.from_fraction_floor(
                    JEWELRY_TOOLS_PER_WORKER * Fraction(max_workers, 1), qty_scale
                ),
            )
        )
    return WorkshopState(
        workshop_id=ws_id,
        owner_account=owner_account,
        warehouse_id=warehouse_id,
        worker_class=worker_class,
        active_workers=workers,
        max_workers=max_workers,
        is_mothballed=False,
        output_good_id=good_id,
        full_output_qty=out_qty,
        full_input_demands=tuple(inputs),
    )


def _create_city(
    *,
    city_id: str,
    ledger: Ledger,
    gov_acct: AccountId,
    sim_cfg: CitySimulationConfig,
    price_model: FiveBandPriceModel,
    initial_stocks_whole: dict[str, int],
    pops: dict[ResidentClass, int],
    beds: int,
    specialty_goods: frozenset[str],
    workshop_specs: tuple[tuple[str, ResidentClass, int, int, str], ...],
) -> SingleCitySimulation:
    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value
    c_acct = AccountId(AccountType.CITY, city_id)
    ledger.register_account(c_acct, Money.zero(m_scale))
    wh_reg = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    wid = WarehouseId(WarehouseOwnerType.CITY, city_id, city_id)
    wh = wh_reg.create_warehouse(wid)
    for gid in ALL_TEST_GOODS:
        amt = initial_stocks_whole.get(gid, 0)
        if amt > 0:
            wh.initialize_cold_start(
                gid,
                Quantity.from_whole(amt, q_scale),
                Money.from_fraction(
                    GOOD_BASE_PRICES[gid], m_scale, rounding=MoneyRounding.CITY_PAYS
                ),
            )
    workshops = tuple(
        _make_workshop(
            ws_id=ws_id,
            owner_account=c_acct,
            warehouse_id=wid,
            worker_class=w_cls,
            workers=active_w,
            max_workers=max_w,
            good_id=gid,
            qty_scale=q_scale,
        )
        for ws_id, w_cls, active_w, max_w, gid in workshop_specs
    )
    return SingleCitySimulation(
        city_id=city_id,
        config=sim_cfg,
        price_model=price_model,
        tracked_goods=ALL_TEST_GOODS,
        specialty_goods=specialty_goods,
        initial_populations=pops,
        initial_satisfactions={
            cls: SATISFACTION_MIGRATION_THRESHOLD.value
            + (SATISFACTION_BASE_CAP.value - SATISFACTION_MIGRATION_THRESHOLD.value)
            / Fraction(2, 1)
            for cls in ResidentClass
        },
        housing_buildings=(
            HousingBuildingSpec(
                f"h_{city_id}_core", c_acct, beds=beds, location_score=100
            ),
        ),
        workshops=workshops,
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov_acct,
        city_warehouse=wh,
    )


# === 情境資料回傳結構 ===


@dataclass(frozen=True)
class B1SubRunReport:
    mode_label: str
    trader_allow_negative_buy: bool
    initial_trader_cash_whole: int
    days: int
    industry_shortage_days: int
    industry_band_counts: dict[int, int]
    industry_min_grain_price: float
    industry_max_grain_price: float
    industry_final_grain_price: float
    agro_pop_start: int
    agro_pop_end: int
    industry_pop_start: int
    industry_pop_end: int
    trader_final_balances_raw: dict[str, int]
    trader_min_balances_raw: dict[str, int]
    worst_trough_raw: int
    recommended_startup_capital_whole: int
    telemetry: TraderAITelemetry
    max_money_imbalance_raw: int
    max_goods_imbalance_raw: int
    full_replay_money_imbalance_raw: int


@dataclass(frozen=True)
class Scenario1Report:
    days: int
    diagnostic_subrun: B1SubRunReport
    funded_subrun: B1SubRunReport


@dataclass(frozen=True)
class Scenario2Report:
    days: int
    total_ticks: int
    city_pops_start: dict[str, int]
    city_pops_end: dict[str, int]
    consumer_final_stocks_whole: dict[str, float]
    trader_final_balances_raw: dict[str, int]
    trader_min_balances_raw: dict[str, int]
    telemetry: TraderAITelemetry
    zombie_fleet_count: int
    max_money_imbalance_raw: int
    max_goods_imbalance_raw: int
    full_replay_money_imbalance_raw: int


@dataclass(frozen=True)
class Scenario3Report:
    days: int
    total_ticks: int
    timber_loaded_tax_free_raw: int
    timber_unloaded_tax_free_raw: int
    player_mill_tools_produced_raw: int
    player_market_buy_count: int
    player_market_sell_count: int
    player_final_balance_raw: int
    gov_final_balance_raw: int
    trader_final_balances_raw: dict[str, int]
    trader_telemetry: TraderAITelemetry
    max_money_imbalance_raw: int
    max_goods_imbalance_raw: int
    full_replay_money_imbalance_raw: int


@dataclass(frozen=True)
class B2GoodCheck:
    good_id: str
    price_floor: float
    min_acquisition_cost: float
    floor_strictly_below_cost: bool


@dataclass(frozen=True)
class Scenario4Report:
    b2_checks: tuple[B2GoodCheck, ...]
    b2_manual_dump_profit_raw: int
    b2_trader_deliveries_to_zero_port: int
    b4_cities: int
    b4_waypoints: int
    b4_fleets: int
    b4_days: int
    b4_total_ticks: int
    b4_elapsed_seconds: float
    b4_ms_per_tick: float
    b4_peak_memory_mb: float
    b4_total_ledger_entries: int
    b4_zombie_fleet_count: int
    b4_min_trader_balance_raw: int
    b4_max_trader_balance_raw: int
    b4_telemetry: TraderAITelemetry
    b4_b3_total_poor_migrated: int
    b4_b3_total_unemployed_demoted: int
    b4_max_money_imbalance_raw: int
    b4_max_goods_imbalance_raw: int
    b4_full_replay_money_imbalance_raw: int


@dataclass(frozen=True)
class FullL2VerificationReport:
    scenario_1: Scenario1Report
    scenario_2: Scenario2Report
    scenario_3: Scenario3Report
    scenario_4: Scenario4Report


# === 情境一（雙城互補 ＋ B1 糧食補給與散商錢包最低谷追蹤） ===


def _run_b1_subrun(
    *,
    days: int,
    trader_allow_negative_buy: bool,
    initial_trader_cash_whole: int,
) -> B1SubRunReport:
    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value
    chart = SeaChart(
        nodes=(
            SeaNode("port_agro", SeaNodeType.PORT),
            SeaNode("port_industry", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane(
            "port_agro", "port_industry", DEFAULT_ROUTE_SEGMENT_CELLS.value
        ),
    )
    ledger = Ledger(
        money_scale=m_scale,
        trader_allow_negative_buy=trader_allow_negative_buy,
    )
    gov = AccountId(AccountType.GOV, "gov_world")
    ledger.register_account(gov, Money.zero(m_scale))
    traders = tuple(
        AccountId(AccountType.TRADER, f"trader_b1_{idx}") for idx in range(1, 5)
    )
    for tr in traders:
        ledger.register_account(tr, Money.from_whole(initial_trader_cash_whole, m_scale))

    model = _build_price_model()
    sim_cfg = _build_city_config()

    # 農業產糧城（糧田產能足以在床位上限滿員時仍長期支撐兩城並留盈餘）
    agro = _create_city(
        city_id="port_agro",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={
            "grain": 12000,
            "timber": 2000,
            "beer": 800,
            "tools": 300,
            "jewelry": 120,
        },
        pops={
            ResidentClass.POOR: 1700,
            ResidentClass.MIDDLE: 60,
            ResidentClass.ELITE: 20,
            ResidentClass.RICH: 5,
        },
        beds=2100,
        specialty_goods=frozenset({"grain", "timber"}),
        workshop_specs=(
            ("ws_agro_grain", ResidentClass.POOR, 1500, 1800, "grain"),
            ("ws_agro_timber", ResidentClass.POOR, 200, 260, "timber"),
            ("ws_agro_tools", ResidentClass.MIDDLE, 60, 80, "tools"),
        ),
    )
    # 工業產具珠寶城（無糧田；開局不足 1 天存糧＝0 級危機區間）
    ind = _create_city(
        city_id="port_industry",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={
            "grain": 140,
            "timber": 400,
            "beer": 400,
            "tools": 800,
            "jewelry": 400,
        },
        pops={
            ResidentClass.POOR: 120,
            ResidentClass.MIDDLE: 120,
            ResidentClass.ELITE: 40,
            ResidentClass.RICH: 10,
        },
        beds=420,
        specialty_goods=frozenset({"tools", "jewelry"}),
        workshop_specs=(
            ("ws_ind_beer", ResidentClass.POOR, 120, 140, "beer"),
            ("ws_ind_tools", ResidentClass.MIDDLE, 120, 140, "tools"),
            ("ws_ind_jewel", ResidentClass.ELITE, 40, 50, "jewelry"),
        ),
    )

    cities = {"port_agro": agro, "port_industry": ind}
    agro_pop_start = _total_pop(agro.populations)
    ind_pop_start = _total_pop(ind.populations)

    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value,
        cargo_capacity=DEFAULT_SHIP_CARGO_CAPACITY.value,
        crew_wage_per_day=DEFAULT_SHIP_CREW_WAGE_PER_DAY.value,
    )
    fleets = FleetRegistry(qty_scale=q_scale, money_scale=m_scale)
    for idx, port_id in enumerate(
        ("port_agro", "port_agro", "port_industry", "port_industry"), start=1
    ):
        fleets.create_fleet(
            f"f_b1_{idx}",
            owner_account=traders[idx - 1],
            port_id=port_id,
            ships=(Ship(f"s_b1_{idx}", ship_spec),),
            sea_chart=chart,
        )

    ai = TrampTraderAI(config=_build_trader_ai_config())
    world = MultiCityWorld(
        config=_build_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    shortage_days = 0
    band_counts = {int(b.value): 0 for b in PriceBand}
    min_grain_price = float("inf")
    max_grain_price = 0.0
    max_money_imb = 0
    max_goods_imb = 0

    for _ in range(days):
        day_rep = world.advance_day()
        max_money_imb = max(
            max_money_imb, abs(day_rep.settlement.money_conservation.imbalance.raw)
        )
        for grec in day_rep.settlement.global_goods_conservation.records:
            max_goods_imb = max(max_goods_imb, abs(grec.imbalance.raw))

        ind_report = dict(day_rep.settlement.city_reports)["port_industry"]
        for rrec in ind_report.settlement.resident_records:
            if rrec.good_id == "grain" and not rrec.satisfied:
                shortage_days += 1
                break

        band = int(ind_report.post_settlement_bands["grain"].value)
        band_counts[band] += 1
        gp = float(ind_report.post_settlement_prices["grain"])
        min_grain_price = min(min_grain_price, gp)
        max_grain_price = max(max_grain_price, gp)

    full_replay = ledger.verify_conservation(full_replay=True)
    trader_accts = traders
    mins_raw = {a.entity_id: ledger.min_balance_of(a).raw for a in trader_accts}
    worst_trough_raw = min(mins_raw.values())
    needed_frac = (
        Fraction(max(0, -worst_trough_raw), m_scale)
        * TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER.value
    )
    needed_whole = (
        (needed_frac.numerator + needed_frac.denominator - 1)
        // needed_frac.denominator
    )
    step = TRADER_STARTUP_CAPITAL_ROUND_STEP_WHOLE.value
    recommended_whole = max(
        TRADER_STARTUP_CAPITAL_MIN_WHOLE.value,
        ((needed_whole + step - 1) // step) * step,
    )

    return B1SubRunReport(
        mode_label=(
            "診斷模式（開啟主動買貨透支）"
            if trader_allow_negative_buy
            else "實盤模式（關閉透支＋依推薦本金起步）"
        ),
        trader_allow_negative_buy=trader_allow_negative_buy,
        initial_trader_cash_whole=initial_trader_cash_whole,
        days=days,
        industry_shortage_days=shortage_days,
        industry_band_counts=band_counts,
        industry_min_grain_price=round(min_grain_price, 4),
        industry_max_grain_price=round(max_grain_price, 4),
        industry_final_grain_price=round(float(ind.market.current_price("grain")), 4),
        agro_pop_start=agro_pop_start,
        agro_pop_end=_total_pop(agro.populations),
        industry_pop_start=ind_pop_start,
        industry_pop_end=_total_pop(ind.populations),
        trader_final_balances_raw={
            a.entity_id: ledger.balance_of(a).raw for a in trader_accts
        },
        trader_min_balances_raw=mins_raw,
        worst_trough_raw=worst_trough_raw,
        recommended_startup_capital_whole=recommended_whole,
        telemetry=ai.telemetry,
        max_money_imbalance_raw=max_money_imb,
        max_goods_imbalance_raw=max_goods_imb,
        full_replay_money_imbalance_raw=full_replay.imbalance.raw,
    )


def run_scenario_1_b1_two_city_grain(*, days: int = 180) -> Scenario1Report:
    """執行情境一（B1 糧食跨海救援與散商本金最低谷診斷）。"""
    diag = _run_b1_subrun(
        days=days,
        trader_allow_negative_buy=True,
        initial_trader_cash_whole=0,
    )
    funded = _run_b1_subrun(
        days=days,
        trader_allow_negative_buy=False,
        initial_trader_cash_whole=diag.recommended_startup_capital_whole,
    )
    return Scenario1Report(days=days, diagnostic_subrun=diag, funded_subrun=funded)


# === 情境二（三城三角海圖含純消費城與海上要衝） ===


def run_scenario_2_three_city_triangle(*, days: int = 90) -> Scenario2Report:
    """執行情境二：三城＋海上要衝最短路經、純消費城 7B 空船調度、混裝與 7A 轉運斬倉。"""
    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value
    half_seg = DEFAULT_ROUTE_SEGMENT_CELLS.value / Fraction(2, 1)

    chart = SeaChart(
        nodes=(
            SeaNode("port_origin", SeaNodeType.PORT),
            SeaNode("port_craft", SeaNodeType.PORT),
            SeaNode("port_consumer", SeaNodeType.PORT),
            SeaNode("wp_strait", SeaNodeType.WAYPOINT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_origin", "wp_strait", half_seg),
            *SeaChart.bidirectional_lane("wp_strait", "port_craft", half_seg),
            *SeaChart.bidirectional_lane("wp_strait", "port_consumer", half_seg),
        ),
    )

    ledger = Ledger(money_scale=m_scale, trader_allow_negative_buy=False)
    gov = AccountId(AccountType.GOV, "gov_world")
    ledger.register_account(gov, Money.zero(m_scale))
    traders = [
        AccountId(AccountType.TRADER, f"trader_tri_{idx}") for idx in range(1, 7)
    ]
    for tr in traders:
        ledger.register_account(tr, Money.from_whole(15000, m_scale))

    model = _build_price_model()
    sim_cfg = _build_city_config()

    # 產糧出口城：糧田產能足以在床位上限滿員時仍長期保有糧食盈餘
    origin = _create_city(
        city_id="port_origin",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={
            "grain": 12000,
            "timber": 2400,
            "beer": 1200,
            "tools": 400,
            "jewelry": 200,
        },
        pops={
            ResidentClass.POOR: 1900,
            ResidentClass.MIDDLE: 60,
            ResidentClass.ELITE: 30,
            ResidentClass.RICH: 5,
        },
        beds=2100,
        specialty_goods=frozenset({"grain", "timber", "beer"}),
        workshop_specs=(
            ("ws_orig_grain", ResidentClass.POOR, 1600, 1800, "grain"),
            ("ws_orig_timber", ResidentClass.POOR, 240, 260, "timber"),
            ("ws_orig_beer", ResidentClass.POOR, 60, 80, "beer"),
            ("ws_orig_jewel", ResidentClass.ELITE, 25, 35, "jewelry"),
        ),
    )
    # 工具出口城：附小型糧田，避免反向搶走純消費港的糧食
    craft = _create_city(
        city_id="port_craft",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={
            "grain": 1500,
            "timber": 500,
            "beer": 400,
            "tools": 1200,
            "jewelry": 120,
        },
        pops={
            ResidentClass.POOR: 260,
            ResidentClass.MIDDLE: 100,
            ResidentClass.ELITE: 25,
            ResidentClass.RICH: 5,
        },
        beds=440,
        specialty_goods=frozenset({"tools"}),
        workshop_specs=(
            ("ws_craft_grain", ResidentClass.POOR, 200, 240, "grain"),
            ("ws_craft_beer", ResidentClass.POOR, 60, 80, "beer"),
            ("ws_craft_tools", ResidentClass.MIDDLE, 90, 110, "tools"),
        ),
    )
    # 純消費港：完全沒有出口工坊（只有消費需求）
    consumer = _create_city(
        city_id="port_consumer",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={
            "grain": 180,
            "timber": 0,
            "beer": 50,
            "tools": 30,
            "jewelry": 15,
        },
        pops={
            ResidentClass.POOR: 100,
            ResidentClass.MIDDLE: 50,
            ResidentClass.ELITE: 20,
            ResidentClass.RICH: 5,
        },
        beds=250,
        specialty_goods=frozenset(),
        workshop_specs=(),
    )
    cities = {
        "port_origin": origin,
        "port_craft": craft,
        "port_consumer": consumer,
    }
    pops_start = {cid: _total_pop(c.populations) for cid, c in cities.items()}

    fast_sloop = ShipTypeSpec(
        ship_type_id="sloop",
        speed_cells_per_tick=DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value * Fraction(3, 2),
        cargo_capacity=DEFAULT_SHIP_CARGO_CAPACITY.value * Fraction(3, 5),
        crew_wage_per_day=DEFAULT_SHIP_CREW_WAGE_PER_DAY.value * Fraction(3, 4),
    )
    std_cog = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value,
        cargo_capacity=DEFAULT_SHIP_CARGO_CAPACITY.value,
        crew_wage_per_day=DEFAULT_SHIP_CREW_WAGE_PER_DAY.value,
    )

    fleets = FleetRegistry(qty_scale=q_scale, money_scale=m_scale)
    fleets.create_fleet(
        "f_tri_1",
        owner_account=traders[0],
        port_id="port_origin",
        ships=(Ship("s_tri_1", fast_sloop),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "f_tri_2",
        owner_account=traders[1],
        port_id="port_craft",
        ships=(Ship("s_tri_2", fast_sloop),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "f_tri_3",
        owner_account=traders[2],
        port_id="port_origin",
        ships=(Ship("s_tri_3", std_cog),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "f_tri_4",
        owner_account=traders[3],
        port_id="port_origin",
        ships=(Ship("s_tri_4", std_cog),),
        sea_chart=chart,
    )
    # 第 5、6 支空船出發即駐泊於純消費城，必須靠 7B 空船調度出來跑商
    fleets.create_fleet(
        "f_tri_5",
        owner_account=traders[4],
        port_id="port_consumer",
        ships=(Ship("s_tri_5", std_cog),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "f_tri_6",
        owner_account=traders[5],
        port_id="port_consumer",
        ships=(Ship("s_tri_6", std_cog),),
        sea_chart=chart,
    )

    ai_cfg = _build_trader_ai_config()
    ai = TrampTraderAI(config=ai_cfg)
    world = MultiCityWorld(
        config=_build_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    max_money_imb = 0
    max_goods_imb = 0
    for _ in range(days):
        day_rep = world.advance_day()
        max_money_imb = max(
            max_money_imb, abs(day_rep.settlement.money_conservation.imbalance.raw)
        )
        for grec in day_rep.settlement.global_goods_conservation.records:
            max_goods_imb = max(max_goods_imb, abs(grec.imbalance.raw))

    full_replay = ledger.verify_conservation(full_replay=True)
    return Scenario2Report(
        days=days,
        total_ticks=world.current_tick,
        city_pops_start=pops_start,
        city_pops_end={cid: _total_pop(c.populations) for cid, c in cities.items()},
        consumer_final_stocks_whole={
            gid: round(float(consumer.city_warehouse.quantity_of(gid).to_fraction()), 3)
            for gid in ALL_TEST_GOODS
        },
        trader_final_balances_raw={
            tr.entity_id: ledger.balance_of(tr).raw for tr in traders
        },
        trader_min_balances_raw={
            tr.entity_id: ledger.min_balance_of(tr).raw for tr in traders
        },
        telemetry=ai.telemetry,
        zombie_fleet_count=_count_zombie_fleets(fleets, ai_cfg, world.current_tick),
        max_money_imbalance_raw=max_money_imb,
        max_goods_imbalance_raw=max_goods_imb,
        full_replay_money_imbalance_raw=full_replay.imbalance.raw,
    )


# === 情境三（玩家自動循環航線 ＋ 跨城免稅自運原料 ＋ 散商同場競爭） ===


def run_scenario_3_player_auto_and_competition(
    *, days: int = 90
) -> Scenario3Report:
    """執行情境三：玩家自運自家工坊木材免稅入倉產工具 ＋ 第二船限價買賣與散商排隊同場競爭。"""
    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value
    leg = DEFAULT_ROUTE_SEGMENT_CELLS.value / Fraction(3, 1)  # 8 格

    chart = SeaChart(
        nodes=(
            SeaNode("port_forest", SeaNodeType.PORT),
            SeaNode("port_mill", SeaNodeType.PORT),
            SeaNode("wp_channel", SeaNodeType.WAYPOINT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_forest", "wp_channel", leg),
            *SeaChart.bidirectional_lane("wp_channel", "port_mill", leg),
        ),
    )

    ledger = Ledger(money_scale=m_scale, trader_allow_negative_buy=False)
    gov = AccountId(AccountType.GOV, "gov_world")
    player = AccountId(AccountType.PLAYER, "player_captain")
    t1 = AccountId(AccountType.TRADER, "trader_comp_1")
    t2 = AccountId(AccountType.TRADER, "trader_comp_2")
    ledger.register_account(gov, Money.zero(m_scale))
    ledger.register_account(player, Money.from_whole(25000, m_scale))
    ledger.register_account(t1, Money.from_whole(15000, m_scale))
    ledger.register_account(t2, Money.from_whole(15000, m_scale))

    model = _build_price_model()
    sim_cfg = _build_city_config()

    # 建 port_forest（包含城營林場 ＋ 玩家專屬木材工坊與玩家邏輯倉庫）
    c_forest = AccountId(AccountType.CITY, "port_forest")
    ledger.register_account(c_forest, Money.zero(m_scale))
    reg_forest = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    wid_c_forest = WarehouseId(WarehouseOwnerType.CITY, "port_forest", "port_forest")
    wh_c_forest = reg_forest.create_warehouse(wid_c_forest)
    wid_p_forest = WarehouseId(WarehouseOwnerType.PLAYER, "port_forest", "player_captain")
    reg_forest.create_warehouse(wid_p_forest)
    for gid, amt in (
        ("grain", 5000),
        ("timber", 1500),
        ("beer", 400),
        ("tools", 100),
        ("jewelry", 80),
    ):
        wh_c_forest.initialize_cold_start(
            gid,
            Quantity.from_whole(amt, q_scale),
            Money.from_fraction(
                GOOD_BASE_PRICES[gid], m_scale, rounding=MoneyRounding.CITY_PAYS
            ),
        )
    forest = SingleCitySimulation(
        city_id="port_forest",
        config=sim_cfg,
        price_model=model,
        tracked_goods=ALL_TEST_GOODS,
        specialty_goods=frozenset({"timber", "grain"}),
        initial_populations={
            ResidentClass.POOR: 750,
            ResidentClass.MIDDLE: 40,
            ResidentClass.ELITE: 10,
            ResidentClass.RICH: 2,
        },
        initial_satisfactions={
            cls: SATISFACTION_BASE_CAP.value for cls in ResidentClass
        },
        housing_buildings=(
            HousingBuildingSpec("h_forest", c_forest, beds=1200, location_score=100),
        ),
        workshops=(
            _make_workshop(
                ws_id="ws_forest_grain",
                owner_account=c_forest,
                warehouse_id=wid_c_forest,
                worker_class=ResidentClass.POOR,
                workers=550,
                max_workers=800,
                good_id="grain",
                qty_scale=q_scale,
            ),
            _make_workshop(
                ws_id="ws_forest_timber_city",
                owner_account=c_forest,
                warehouse_id=wid_c_forest,
                worker_class=ResidentClass.POOR,
                workers=100,
                max_workers=120,
                good_id="timber",
                qty_scale=q_scale,
            ),
            # 玩家自有木材工坊，產出直接進玩家本地倉庫
            _make_workshop(
                ws_id="ws_forest_timber_player",
                owner_account=player,
                warehouse_id=wid_p_forest,
                worker_class=ResidentClass.POOR,
                workers=100,
                max_workers=120,
                good_id="timber",
                qty_scale=q_scale,
            ),
        ),
        ledger=ledger,
        warehouse_registry=reg_forest,
        city_account=c_forest,
        gov_account=gov,
        city_warehouse=wh_c_forest,
    )

    # 建 port_mill（需糧、需木；包含玩家工具工坊與玩家倉庫）
    c_mill = AccountId(AccountType.CITY, "port_mill")
    ledger.register_account(c_mill, Money.zero(m_scale))
    reg_mill = WarehouseRegistry(qty_scale=q_scale, money_scale=m_scale)
    wid_c_mill = WarehouseId(WarehouseOwnerType.CITY, "port_mill", "port_mill")
    wh_c_mill = reg_mill.create_warehouse(wid_c_mill)
    wid_p_mill = WarehouseId(WarehouseOwnerType.PLAYER, "port_mill", "player_captain")
    wh_p_mill = reg_mill.create_warehouse(wid_p_mill)
    for gid, amt in (
        ("grain", 200),
        ("timber", 120),
        ("beer", 300),
        ("tools", 20),
        ("jewelry", 20),
    ):
        wh_c_mill.initialize_cold_start(
            gid,
            Quantity.from_whole(amt, q_scale),
            Money.from_fraction(
                GOOD_BASE_PRICES[gid], m_scale, rounding=MoneyRounding.CITY_PAYS
            ),
        )
    mill = SingleCitySimulation(
        city_id="port_mill",
        config=sim_cfg,
        price_model=model,
        tracked_goods=ALL_TEST_GOODS,
        specialty_goods=frozenset({"tools"}),
        initial_populations={
            ResidentClass.POOR: 180,
            ResidentClass.MIDDLE: 100,
            ResidentClass.ELITE: 30,
            ResidentClass.RICH: 5,
        },
        initial_satisfactions={
            cls: SATISFACTION_BASE_CAP.value for cls in ResidentClass
        },
        housing_buildings=(
            HousingBuildingSpec("h_mill", c_mill, beds=600, location_score=100),
        ),
        workshops=(
            _make_workshop(
                ws_id="ws_mill_beer",
                owner_account=c_mill,
                warehouse_id=wid_c_mill,
                worker_class=ResidentClass.POOR,
                workers=120,
                max_workers=150,
                good_id="beer",
                qty_scale=q_scale,
            ),
            # 玩家自有二級工具工坊（需從 port_forest 自運木材進自家 port_mill 倉庫才能開工）
            _make_workshop(
                ws_id="ws_mill_tools_player",
                owner_account=player,
                warehouse_id=wid_p_mill,
                worker_class=ResidentClass.MIDDLE,
                workers=80,
                max_workers=100,
                good_id="tools",
                qty_scale=q_scale,
            ),
        ),
        ledger=ledger,
        warehouse_registry=reg_mill,
        city_account=c_mill,
        gov_account=gov,
        city_warehouse=wh_c_mill,
    )

    cities = {"port_forest": forest, "port_mill": mill}
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value,
        cargo_capacity=DEFAULT_SHIP_CARGO_CAPACITY.value,
        crew_wage_per_day=DEFAULT_SHIP_CREW_WAGE_PER_DAY.value,
    )
    fleets = FleetRegistry(qty_scale=q_scale, money_scale=m_scale)
    fleets.create_fleet(
        "p_supply_line",
        owner_account=player,
        port_id="port_forest",
        ships=(Ship("sp_1", ship_spec),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "p_market_line",
        owner_account=player,
        port_id="port_forest",
        ships=(Ship("sp_2", ship_spec),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "t_comp_1",
        owner_account=t1,
        port_id="port_forest",
        ships=(Ship("st_1", ship_spec),),
        sea_chart=chart,
    )
    fleets.create_fleet(
        "t_comp_2",
        owner_account=t2,
        port_id="port_mill",
        ships=(Ship("st_2", ship_spec),),
        sea_chart=chart,
    )

    ai = TrampTraderAI(config=_build_trader_ai_config())
    world = MultiCityWorld(
        config=_build_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    # 玩家一號船：跨城免稅搬運自家工坊木材供應 port_mill 工具廠，並將自產工具拉回港賣給市場
    supply_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="port_forest",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                        good_id="timber",
                        quantity=Quantity.from_whole(120, q_scale),
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="port_mill",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                        good_id="timber",
                        quantity=None,
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                        good_id="tools",
                        quantity=Quantity.from_whole(80, q_scale),
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="tools",
                        quantity=None,
                        price_limit=Fraction(20, 1),
                    ),
                ),
            ),
        ),
        sea_chart=chart,
    )
    # 玩家二號船：與散商同港排隊限價套利（林城限價買糧，磨坊城限價賣糧）
    market_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="port_forest",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="grain",
                        quantity=Quantity.from_whole(120, q_scale),
                        price_limit=Fraction(11, 1),
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="port_mill",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="grain",
                        quantity=None,
                        price_limit=Fraction(10, 1),
                    ),
                ),
            ),
        ),
        sea_chart=chart,
    )
    world.set_player_auto_route("p_supply_line", supply_route)
    world.set_player_auto_route("p_market_line", market_route)

    loaded_timber_raw = 0
    unloaded_timber_raw = 0
    tools_produced_raw = 0
    p_mkt_buy_cnt = 0
    p_mkt_sell_cnt = 0
    max_money_imb = 0
    max_goods_imb = 0

    total_ticks = days * TICKS_PER_DAY.value
    for _ in range(total_ticks):
        t_rep = world.advance_tick()
        for fl_id, recs in t_rep.auto_route_records:
            for rec in recs:
                if fl_id == "p_supply_line" and rec.good_id == "timber":
                    if rec.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE:
                        loaded_timber_raw += rec.executed_qty.raw
                    elif rec.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE:
                        unloaded_timber_raw += rec.executed_qty.raw
                elif fl_id == "p_market_line" and rec.executed_qty.raw > 0:
                    if rec.action_type is AutoRouteActionType.BUY_FROM_MARKET:
                        p_mkt_buy_cnt += 1
                    elif rec.action_type is AutoRouteActionType.SELL_TO_MARKET:
                        p_mkt_sell_cnt += 1

        if t_rep.daily_settlement is not None:
            ds = t_rep.daily_settlement
            max_money_imb = max(
                max_money_imb, abs(ds.money_conservation.imbalance.raw)
            )
            for grec in ds.global_goods_conservation.records:
                max_goods_imb = max(max_goods_imb, abs(grec.imbalance.raw))
            mill_rep = dict(ds.city_reports)["port_mill"]
            for wrec in mill_rep.settlement.workshop_records:
                if wrec.workshop_id == "ws_mill_tools_player":
                    tools_produced_raw += wrec.output_quantity.raw

    # 確認倉儲剩餘不遺漏（確保玩家倉庫仍存在且雙重守恆）
    assert wh_p_mill.warehouse_id == wid_p_mill
    full_replay = ledger.verify_conservation(full_replay=True)

    return Scenario3Report(
        days=days,
        total_ticks=world.current_tick,
        timber_loaded_tax_free_raw=loaded_timber_raw,
        timber_unloaded_tax_free_raw=unloaded_timber_raw,
        player_mill_tools_produced_raw=tools_produced_raw,
        player_market_buy_count=p_mkt_buy_cnt,
        player_market_sell_count=p_mkt_sell_cnt,
        player_final_balance_raw=ledger.balance_of(player).raw,
        gov_final_balance_raw=ledger.balance_of(gov).raw,
        trader_final_balances_raw={
            t1.entity_id: ledger.balance_of(t1).raw,
            t2.entity_id: ledger.balance_of(t2).raw,
        },
        trader_telemetry=ai.telemetry,
        max_money_imbalance_raw=max_money_imb,
        max_goods_imbalance_raw=max_goods_imb,
        full_replay_money_imbalance_raw=full_replay.imbalance.raw,
    )


# === 情境四（B2 地板價防傾銷驗證 ＋ B3 觀察項 ＋ B4 大規模海圖壓測） ===


def _verify_b2_anti_arbitrage() -> tuple[tuple[B2GoodCheck, ...], int, int]:
    """驗證所有貨物價格下限低於全世界最低取得成本，且往 0 消耗城傾銷絕無利潤。"""
    w_poor = WAGE_POOR_PER_DAY.value
    w_mid = WAGE_MIDDLE_PER_DAY.value
    w_elite = WAGE_ELITE_PER_DAY.value
    floor_ratio = PRICE_FLOOR_RATIO_OF_BASE.value

    grain_cost = w_poor / UNIT_OUTPUT_PER_WORKER["grain"]
    timber_cost = w_poor / UNIT_OUTPUT_PER_WORKER["timber"]
    beer_cost = (
        w_poor + BEER_GRAIN_PER_WORKER * grain_cost
    ) / UNIT_OUTPUT_PER_WORKER["beer"]
    tools_cost = (
        w_mid + TOOLS_TIMBER_PER_WORKER * timber_cost
    ) / UNIT_OUTPUT_PER_WORKER["tools"]
    jewelry_cost = (
        w_elite + JEWELRY_TOOLS_PER_WORKER * tools_cost
    ) / UNIT_OUTPUT_PER_WORKER["jewelry"]
    min_costs = {
        "grain": grain_cost,
        "timber": timber_cost,
        "beer": beer_cost,
        "tools": tools_cost,
        "jewelry": jewelry_cost,
    }
    checks = tuple(
        B2GoodCheck(
            good_id=gid,
            price_floor=float(GOOD_BASE_PRICES[gid] * floor_ratio),
            min_acquisition_cost=float(min_costs[gid]),
            floor_strictly_below_cost=(
                GOOD_BASE_PRICES[gid] * floor_ratio < min_costs[gid]
            ),
        )
        for gid in ALL_TEST_GOODS
    )

    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value
    chart = SeaChart(
        nodes=(
            SeaNode("port_source", SeaNodeType.PORT),
            SeaNode("port_need", SeaNodeType.PORT),
            SeaNode("port_ghost", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane(
                "port_source", "port_need", DEFAULT_ROUTE_SEGMENT_CELLS.value
            ),
            *SeaChart.bidirectional_lane(
                "port_source", "port_ghost", DEFAULT_ROUTE_SEGMENT_CELLS.value
            ),
            *SeaChart.bidirectional_lane(
                "port_need", "port_ghost", DEFAULT_ROUTE_SEGMENT_CELLS.value
            ),
        ),
    )
    ledger = Ledger(money_scale=m_scale, trader_allow_negative_buy=False)
    gov = AccountId(AccountType.GOV, "gov_b2")
    tr = AccountId(AccountType.TRADER, "trader_b2")
    ledger.register_account(gov, Money.zero(m_scale))
    ledger.register_account(tr, Money.from_whole(10000, m_scale))

    model = _build_price_model()
    sim_cfg = _build_city_config(stable_population=True)
    source = _create_city(
        city_id="port_source",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={gid: 2000 for gid in ALL_TEST_GOODS},
        pops={ResidentClass.POOR: 100},
        beds=200,
        specialty_goods=frozenset(ALL_TEST_GOODS),
        workshop_specs=(
            ("ws_src_grain", ResidentClass.POOR, 100, 120, "grain"),
        ),
    )
    need = _create_city(
        city_id="port_need",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={"grain": 10},
        pops={ResidentClass.POOR: 60},
        beds=200,
        specialty_goods=frozenset(),
        workshop_specs=(),
    )
    # 0 人口、0 工坊（全品項每日消耗量皆為 0 -> 永遠地板價）
    ghost = _create_city(
        city_id="port_ghost",
        ledger=ledger,
        gov_acct=gov,
        sim_cfg=sim_cfg,
        price_model=model,
        initial_stocks_whole={gid: 50 for gid in ALL_TEST_GOODS},
        pops={},
        beds=50,
        specialty_goods=frozenset(),
        workshop_specs=(),
    )

    # 測試 1：強制自產地最低市價買進後傾銷至 0 消耗鬼城，計算帳面損益必為負
    test_qty = Quantity.from_whole(50, q_scale)
    buy_quote = source.market.quote_buy("grain", test_qty)
    dump_quote = ghost.market.quote_sell("grain", test_qty)
    # buy counterparty_net_cash_delta < 0, dump counterparty_net_cash_delta > 0
    manual_dump_profit_raw = (
        dump_quote.counterparty_net_cash_delta.raw
        + buy_quote.counterparty_net_cash_delta.raw
    )

    # 測試 2：散商在線跑 30 天，檢驗完全不會向 0 消耗城套利賣貨
    fleets = FleetRegistry(qty_scale=q_scale, money_scale=m_scale)
    ship_spec = ShipTypeSpec(
        ship_type_id="cog",
        speed_cells_per_tick=DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value * Fraction(2, 1),
        cargo_capacity=DEFAULT_SHIP_CARGO_CAPACITY.value,
        crew_wage_per_day=DEFAULT_SHIP_CREW_WAGE_PER_DAY.value,
    )
    fleets.create_fleet(
        "f_b2",
        owner_account=tr,
        port_id="port_source",
        ships=(Ship("sb2", ship_spec),),
        sea_chart=chart,
    )
    ai = TrampTraderAI(config=_build_trader_ai_config())
    world = MultiCityWorld(
        config=_build_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities={"port_source": source, "port_need": need, "port_ghost": ghost},
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    for _ in range(30):
        world.advance_day()

    ghost_acct = AccountId(AccountType.CITY, "port_ghost")
    deliveries_to_ghost = sum(
        1
        for entry in ledger.entries
        if entry.category is MoneyFlowCategory.MARKET_TRADE
        and entry.from_account == ghost_acct
        and entry.to_account == tr
    )
    return (checks, manual_dump_profit_raw, deliveries_to_ghost)


def run_scenario_4_b2_and_b4_stress(
    *,
    b4_cities: int = 15,
    b4_waypoints: int = 5,
    b4_fleets: int = 36,
    b4_days: int = 180,
) -> Scenario4Report:
    """執行情境四：B2 價格下限防傾銷驗證 ＋ B3 人口觀察 ＋ B4 大海圖多船長跑極限壓測。"""
    if b4_cities < 4:
        raise ValueError(f"b4_cities must be >= 4, got {b4_cities}")
    if b4_waypoints < 1:
        raise ValueError(f"b4_waypoints must be >= 1, got {b4_waypoints}")
    if b4_fleets < 1:
        raise ValueError(f"b4_fleets must be >= 1, got {b4_fleets}")
    if b4_days < 1:
        raise ValueError(f"b4_days must be >= 1, got {b4_days}")

    b2_checks, manual_dump_raw, ghost_deliveries = _verify_b2_anti_arbitrage()

    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value

    # 建構多環狀樞紐海圖（b4_cities 座城市港口 ＋ b4_waypoints 個海上要衝）
    city_ids = tuple(f"c_{idx:02d}" for idx in range(b4_cities))
    wp_ids = tuple(f"wp_{idx:02d}" for idx in range(b4_waypoints))
    nodes = tuple(
        [SeaNode(cid, SeaNodeType.PORT) for cid in city_ids]
        + [SeaNode(wid, SeaNodeType.WAYPOINT) for wid in wp_ids]
    )

    lanes_list: list[SeaLane] = []
    seg_dist = DEFAULT_ROUTE_SEGMENT_CELLS.value / Fraction(2, 1)  # 12 格
    hub_dist = DEFAULT_ROUTE_SEGMENT_CELLS.value  # 24 格
    # 1. 要衝之間形成連通骨幹環路（若只有 1 個要衝則直接作為中心樞紐）
    if b4_waypoints > 1:
        for idx in range(b4_waypoints):
            nxt = (idx + 1) % b4_waypoints
            if nxt == idx:
                continue
            if idx < nxt or b4_waypoints > 2:
                if b4_waypoints == 2 and idx == 1:
                    continue
                lanes_list.extend(
                    SeaChart.bidirectional_lane(wp_ids[idx], wp_ids[nxt], hub_dist)
                )
    # 2. 每座港口連往所屬分區要衝，並額外與下一鄰近港口直連形成網狀航道
    for idx, cid in enumerate(city_ids):
        wp = wp_ids[idx % b4_waypoints]
        lanes_list.extend(SeaChart.bidirectional_lane(cid, wp, seg_dist))
        nxt_city = city_ids[(idx + 1) % b4_cities]
        if nxt_city != cid:
            # 防止重複建立無向同邊（特別是 b4_cities == 2 時不適用，因上面已限定 >= 4）
            lanes_list.extend(SeaChart.bidirectional_lane(cid, nxt_city, seg_dist))

    chart = SeaChart(nodes=nodes, lanes=tuple(lanes_list))

    ledger = Ledger(money_scale=m_scale, trader_allow_negative_buy=False)
    gov = AccountId(AccountType.GOV, "gov_b4")
    ledger.register_account(gov, Money.zero(m_scale))

    model = _build_price_model()
    sim_cfg = _build_city_config()
    cities: dict[str, SingleCitySimulation] = {}

    # 循環指派四類互補城市分工：農糧城 / 林業酒城 / 工具珠寶工業城 / 純消費貿易港
    for idx, cid in enumerate(city_ids):
        role = idx % 4
        if role == 0:  # 產糧為主
            stocks = {"grain": 4500, "timber": 500, "beer": 250, "tools": 150, "jewelry": 40}
            pops = {ResidentClass.POOR: 800, ResidentClass.MIDDLE: 40, ResidentClass.ELITE: 15, ResidentClass.RICH: 5}
            spec = frozenset({"grain"})
            workshops: tuple[tuple[str, ResidentClass, int, int, str], ...] = (
                (f"ws_{cid}_g", ResidentClass.POOR, 700, 1000, "grain"),
                (f"ws_{cid}_t", ResidentClass.POOR, 70, 100, "timber"),
            )
            beds = 1300
        elif role == 1:  # 林木與啤酒產地
            stocks = {"grain": 400, "timber": 2200, "beer": 1500, "tools": 200, "jewelry": 50}
            pops = {ResidentClass.POOR: 400, ResidentClass.MIDDLE: 60, ResidentClass.ELITE: 20, ResidentClass.RICH: 5}
            spec = frozenset({"timber", "beer"})
            workshops = (
                (f"ws_{cid}_t", ResidentClass.POOR, 240, 300, "timber"),
                (f"ws_{cid}_b", ResidentClass.POOR, 160, 200, "beer"),
            )
            beds = 850
        elif role == 2:  # 二／三級工具與珠寶工業港（無糧無木）
            stocks = {"grain": 180, "timber": 300, "beer": 200, "tools": 1200, "jewelry": 400}
            pops = {ResidentClass.POOR: 150, ResidentClass.MIDDLE: 160, ResidentClass.ELITE: 60, ResidentClass.RICH: 15}
            spec = frozenset({"tools", "jewelry"})
            workshops = (
                (f"ws_{cid}_tl", ResidentClass.MIDDLE, 160, 200, "tools"),
                (f"ws_{cid}_jw", ResidentClass.ELITE, 60, 80, "jewelry"),
            )
            beds = 750
        else:  # 純消費貿易城
            stocks = {"grain": 120, "timber": 60, "beer": 60, "tools": 40, "jewelry": 20}
            pops = {ResidentClass.POOR: 180, ResidentClass.MIDDLE: 80, ResidentClass.ELITE: 30, ResidentClass.RICH: 10}
            spec = frozenset()
            workshops = ()
            beds = 550

        cities[cid] = _create_city(
            city_id=cid,
            ledger=ledger,
            gov_acct=gov,
            sim_cfg=sim_cfg,
            price_model=model,
            initial_stocks_whole=stocks,
            pops=pops,
            beds=beds,
            specialty_goods=spec,
            workshop_specs=workshops,
        )

    ship_types = (
        ShipTypeSpec(
            "sloop",
            DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value * Fraction(3, 2),
            DEFAULT_SHIP_CARGO_CAPACITY.value * Fraction(3, 5),
            DEFAULT_SHIP_CREW_WAGE_PER_DAY.value * Fraction(3, 4),
        ),
        ShipTypeSpec(
            "cog",
            DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value,
            DEFAULT_SHIP_CARGO_CAPACITY.value,
            DEFAULT_SHIP_CREW_WAGE_PER_DAY.value,
        ),
        ShipTypeSpec(
            "galleon",
            DEFAULT_SHIP_SPEED_CELLS_PER_TICK.value * Fraction(4, 5),
            DEFAULT_SHIP_CARGO_CAPACITY.value * Fraction(7, 4),
            DEFAULT_SHIP_CREW_WAGE_PER_DAY.value * Fraction(3, 2),
        ),
    )

    fleets = FleetRegistry(qty_scale=q_scale, money_scale=m_scale)
    trader_accounts: list[AccountId] = []
    for idx in range(b4_fleets):
        tr = AccountId(AccountType.TRADER, f"trader_b4_{idx:02d}")
        ledger.register_account(tr, Money.from_whole(30000, m_scale))
        trader_accounts.append(tr)
        st = ship_types[idx % len(ship_types)]
        fleets.create_fleet(
            f"f_b4_{idx:02d}",
            owner_account=tr,
            port_id=city_ids[idx % b4_cities],
            ships=(Ship(f"s_b4_{idx:02d}", st),),
            sea_chart=chart,
        )

    ai_cfg = _build_trader_ai_config()
    ai = TrampTraderAI(config=ai_cfg)
    world = MultiCityWorld(
        config=_build_world_config(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )

    max_money_imb = 0
    max_goods_imb = 0
    total_poor_migrated = 0
    total_unemp_demoted = 0

    t_start = time.perf_counter()
    for _ in range(b4_days):
        day_rep = world.advance_day()
        ds = day_rep.settlement
        max_money_imb = max(max_money_imb, abs(ds.money_conservation.imbalance.raw))
        for grec in ds.global_goods_conservation.records:
            max_goods_imb = max(max_goods_imb, abs(grec.imbalance.raw))
        for _, crep in ds.city_reports:
            pf = crep.population_flow
            total_poor_migrated += (
                pf.migrated_poor_to_jobs + pf.migrated_poor_unemployed
            )
            total_unemp_demoted += (
                pf.demoted_elite_to_middle + pf.demoted_middle_to_poor
            )
        ledger.archive_entries(prune_rounds_up_to=ds.day_index)

    elapsed = time.perf_counter() - t_start
    peak_mb = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024.0

    full_replay = ledger.verify_conservation(full_replay=True)
    balances = [ledger.balance_of(tr).raw for tr in trader_accounts]

    return Scenario4Report(
        b2_checks=b2_checks,
        b2_manual_dump_profit_raw=manual_dump_raw,
        b2_trader_deliveries_to_zero_port=ghost_deliveries,
        b4_cities=b4_cities,
        b4_waypoints=b4_waypoints,
        b4_fleets=b4_fleets,
        b4_days=b4_days,
        b4_total_ticks=world.current_tick,
        b4_elapsed_seconds=round(elapsed, 3),
        b4_ms_per_tick=round((elapsed * 1000.0) / world.current_tick, 3),
        b4_peak_memory_mb=round(peak_mb, 2),
        b4_total_ledger_entries=ledger.total_entry_count,
        b4_zombie_fleet_count=_count_zombie_fleets(fleets, ai_cfg, world.current_tick),
        b4_min_trader_balance_raw=min(balances),
        b4_max_trader_balance_raw=max(balances),
        b4_telemetry=ai.telemetry,
        b4_b3_total_poor_migrated=total_poor_migrated,
        b4_b3_total_unemployed_demoted=total_unemp_demoted,
        b4_max_money_imbalance_raw=max_money_imb,
        b4_max_goods_imbalance_raw=max_goods_imb,
        b4_full_replay_money_imbalance_raw=full_replay.imbalance.raw,
    )


def run_all_l2_verification(
    *,
    b4_cities: int = 20,
    b4_waypoints: int = 6,
    b4_fleets: int = 40,
    b4_days: int = 360,
) -> FullL2VerificationReport:
    return FullL2VerificationReport(
        scenario_1=run_scenario_1_b1_two_city_grain(days=180),
        scenario_2=run_scenario_2_three_city_triangle(days=90),
        scenario_3=run_scenario_3_player_auto_and_competition(days=90),
        scenario_4=run_scenario_4_b2_and_b4_stress(
            b4_cities=b4_cities,
            b4_waypoints=b4_waypoints,
            b4_fleets=b4_fleets,
            b4_days=b4_days,
        ),
    )


def format_markdown_report(
    report: FullL2VerificationReport, *, actions_run_url: str | None = None
) -> str:
    m_scale = MONEY_MIN_UNIT_SCALE.value
    q_scale = QTY_MIN_UNIT_SCALE.value
    s1 = report.scenario_1
    s2 = report.scenario_2
    s3 = report.scenario_3
    s4 = report.scenario_4

    lines: list[str] = [
        "# 《白銀世紀》L2 多城市海圖與跨城船運四大標準情境驗證報告",
        "",
        "- **驗證腳本**：[run_l2_verification.py](../../scripts/run_l2_verification.py)",
        "- **規格基準**：[economy_v8.md](../design/economy_v8.md)（L2 多城 24 時段、散商 AI、玩家手動／自動航線與雙重守恆）",
        "- **參數狀態**：採用 `config/economy_params.py` 集中管理之**待定佔位參數**與測試地圖／貨種設定（僅供系統規則與效能驗證，不代表正式歷史平衡數值）",
    ]
    if actions_run_url:
        lines.append(f"- **GitHub 雲端自動化執行紀錄**：{actions_run_url}")
    lines.extend(["", "---", ""])

    # 情境一
    lines.append("## 一、情境一：雙城互補 ＋ B1 低彈性必需品補給與散商本金最低谷專項")
    lines.append("")
    for sub in (s1.diagnostic_subrun, s1.funded_subrun):
        capital_line = (
            f"- **散商資金最低谷／期末餘額**：最低谷 `{sub.worst_trough_raw / m_scale:,.2f}` 元（依 `{float(TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER.value):g}` 倍安全邊際推算推薦啟動本金 `>= {sub.recommended_startup_capital_whole:,}` 元）；期末各商 `{ {k: round(v / m_scale, 2) for k, v in sub.trader_final_balances_raw.items()} }`"
            if sub.trader_allow_negative_buy
            else f"- **散商全程最低餘額／期末餘額**：全程最低餘額 `{sub.worst_trough_raw / m_scale:,.2f}` 元（開局採用推薦本金 `{sub.initial_trader_cash_whole:,}` 元，全程無透支）；期末各商 `{ {k: round(v / m_scale, 2) for k, v in sub.trader_final_balances_raw.items()} }`"
        )
        lines.extend(
            [
                f"### {sub.mode_label}（實跑 {sub.days} 天＝{sub.days * TICKS_PER_DAY.value} 小時）",
                f"- **散商開局資金／透支開關**：開局 `{sub.initial_trader_cash_whole:,}` 元，`trader_allow_negative_buy={sub.trader_allow_negative_buy}`",
                f"- **工業缺糧城實況**：缺糧天數 `{sub.industry_shortage_days}` 天；糧價區間 `{sub.industry_min_grain_price} ~ {sub.industry_max_grain_price}`（終盤 `{sub.industry_final_grain_price}`）",
                f"- **日終糧價燈號分布**：0級 `{sub.industry_band_counts[0]}` 天 / 1級 `{sub.industry_band_counts[1]}` 天 / 2級 `{sub.industry_band_counts[2]}` 天 / 3級 `{sub.industry_band_counts[3]}` 天 / 4級 `{sub.industry_band_counts[4]}` 天",
                f"- **人口變化**：農業城 `{sub.agro_pop_start} → {sub.agro_pop_end}` 人；工業缺糧城 `{sub.industry_pop_start} → {sub.industry_pop_end}` 人",
                capital_line,
                f"- **雙重守恆最大誤差（含全帳重播核對）**：金錢 `{sub.max_money_imbalance_raw}`（重播 `{sub.full_replay_money_imbalance_raw}`）／全世界貨物 `{sub.max_goods_imbalance_raw}`",
                "",
            ]
        )

    # 情境二
    lines.extend(
        [
            "---",
            "",
            f"## 二、情境二：三城三角海圖含純消費城與海上要衝（{s2.days} 天＝{s2.total_ticks} 小時）",
            "",
            f"- **各城人口**：期初 `{s2.city_pops_start}` → 期末 `{s2.city_pops_end}`",
            f"- **純消費城期末存貨（主單位）**：`{s2.consumer_final_stocks_whole}`",
            f"- **散商遙測**：出航 `{s2.telemetry.trade_dispatches}` 次、7B 空船調度 `{s2.telemetry.reposition_dispatches}` 次、7A 就地斬倉 `{s2.telemetry.stop_loss_local_liquidations}` 次、7A 跨城轉赴斬倉 `{s2.telemetry.stop_loss_relocation_dispatches}` 次、快篩跳過 `{s2.telemetry.quick_reject_skips}` 次、冷卻跳過 `{s2.telemetry.idle_cooldown_skips}` 次",
            f"- **僵屍卡死船數**：`{s2.zombie_fleet_count}` 支",
            f"- **雙重守恆誤差（含重播）**：金錢 `{s2.max_money_imbalance_raw}`（重播 `{s2.full_replay_money_imbalance_raw}`）／貨物 `{s2.max_goods_imbalance_raw}`",
            "",
            "---",
            "",
            f"## 三、情境三：玩家自動循環航線 ＋ 跨城自運原料 ＋ 散商競爭（{s3.days} 天＝{s3.total_ticks} 小時）",
            "",
            f"- **玩家自倉跨城免稅運木**：自林城裝船 `{s3.timber_loaded_tax_free_raw / q_scale:,.3f}` 單位／卸入磨坊廠倉 `{s3.timber_unloaded_tax_free_raw / q_scale:,.3f}` 單位（0 稅）",
            f"- **玩家磨坊工坊自產工具累計**：`{s3.player_mill_tools_produced_raw / q_scale:,.3f}` 單位",
            f"- **玩家市場限價航線成交**：買入 `{s3.player_market_buy_count}` 筆、賣出 `{s3.player_market_sell_count}` 筆",
            f"- **期末錢包**：玩家 `{s3.player_final_balance_raw / m_scale:,.2f}` 元、政府稅收 `{s3.gov_final_balance_raw / m_scale:,.2f}` 元、同場散商 `{ {k: round(v / m_scale, 2) for k, v in s3.trader_final_balances_raw.items()} }`",
            f"- **雙重守恆誤差（含重播）**：金錢 `{s3.max_money_imbalance_raw}`（重播 `{s3.full_replay_money_imbalance_raw}`）／貨物 `{s3.max_goods_imbalance_raw}`",
            "",
            "---",
            "",
            "## 四、情境四：B2 防傾銷驗證 ＋ B3 觀察 ＋ B4 大海圖極限壓力測試",
            "",
            "### B2. 全貨種價格下限 vs 最低取得成本防刷錢",
            "| 貨物 | 價格下限（20% 基準） | 世界最低取得成本 | 下限 < 成本 |",
            "|---|---:|---:|:---:|",
        ]
    )
    for chk in s4.b2_checks:
        flag = "通過" if chk.floor_strictly_below_cost else "不通過"
        lines.append(
            f"| {chk.good_id} | {chk.price_floor:.2f} | {chk.min_acquisition_cost:.2f} | {flag} |"
        )
    lines.extend(
        [
            "",
            f"- **0 消耗港手工傾銷淨利**：`{s4.b2_manual_dump_profit_raw / m_scale:,.2f}` 元（必為負值）",
            f"- **散商 AI 30 天對 0 消耗鬼城出貨次數**：`{s4.b2_trader_deliveries_to_zero_port}` 次",
            "",
            f"### B4 ＋ B3. 極限壓測實績（`{s4.b4_cities}` 城、`{s4.b4_waypoints}` 要衝、`{s4.b4_fleets}` 船隊、連跑 `{s4.b4_days}` 天＝`{s4.b4_total_ticks:,}` tick）",
            f"- **總執行耗時／單 tick 均耗／實體尖峰記憶體（OS RSS）**：`{s4.b4_elapsed_seconds:.3f}` 秒（平均 `{s4.b4_ms_per_tick:.3f}` ms/tick）、尖峰配置 `{s4.b4_peak_memory_mb:.2f}` MB",
            f"- **帳本條目數與雙重守恆**：分類帳共 `{s4.b4_total_ledger_entries:,}` 筆，逐日金錢誤差 `{s4.b4_max_money_imbalance_raw}`、全期從頭重播誤差 `{s4.b4_full_replay_money_imbalance_raw}`、全世界貨物誤差 `{s4.b4_max_goods_imbalance_raw}`",
            f"- **僵屍卡死船數**：`{s4.b4_zombie_fleet_count}` 支",
            f"- **散商船隊總運作**：評估 `{s4.b4_telemetry.decision_evaluations:,}` 次、出航 `{s4.b4_telemetry.trade_dispatches:,}` 次、7B 空船調度 `{s4.b4_telemetry.reposition_dispatches:,}` 次、7A 就地斬倉 `{s4.b4_telemetry.stop_loss_local_liquidations:,}` 次、7A 跨港轉赴斬倉 `{s4.b4_telemetry.stop_loss_relocation_dispatches:,}` 次、2 次乘法快篩 `{s4.b4_telemetry.quick_reject_skips:,}` 次、空船冷卻跳過 `{s4.b4_telemetry.idle_cooldown_skips:,}` 次",
            f"- **散商餘額範圍**：最低 `{s4.b4_min_trader_balance_raw / m_scale:,.2f}` 元 ～ 最高 `{s4.b4_max_trader_balance_raw / m_scale:,.2f}` 元",
            f"- **B3 觀察（全圖累計貧民遷入 vs 失業降級）**：累計遷入 `{s4.b4_b3_total_poor_migrated:,}` 人、累計失業降級 `{s4.b4_b3_total_unemployed_demoted:,}` 人（供未來調校長期人口結構參考）",
            "",
            "---",
            "",
            "## 五、關鍵平衡觀察與後續調參參考（B1／B3）",
            "",
            f"- **B1 單倉毛利排序與船隊運力觀察**：在目前統一設定單件占倉 `{float(DEFAULT_GOOD_CARGO_SPACE.value):g}`（`DEFAULT_GOOD_CARGO_SPACE`）下，糧食即使衝至 0 級天花板，其每單位毛利仍遠低於工具與珠寶等高價貨種（高單價貨每單位價差約為糧食數倍）；因此當散商船隊在多港間能自由選貨且總運力偏緊時，會依「整趟總淨利最大」原則優先裝滿高價工坊品，待其接近目標天數飽和後才回頭補運糧食（本驗證情境一配置 4 支船隊提供足額緊急運糧運力，方將重缺糧壓在 `{s1.funded_subrun.industry_shortage_days}` 天；情境二則配置 6 支船隊並確保農城長期產糧盈餘與純消費港適度開局緩衝，以兼顧 7B 空船調度與基礎供糧）。後續進入數值平衡階段時，可依此實測決定是否為大宗必需品與高價品導入差異化單體倉容或優先保底權重。",
            f"- **開局種子錯開與防原港虧本倒貨護欄**：透過 `TRADER_INITIAL_STAGGER_MAX_TICKS`（`{TRADER_INITIAL_STAGGER_MAX_TICKS.value}` tick）與 `TRADER_INITIAL_STAGGER_SEED`（`{TRADER_INITIAL_STAGGER_SEED.value}`）將同港散商開局首次交易錯開於第 1 天內不同時段，並禁止在仍具跨港正價差的便宜產地以折價虧本清倉，避免多船連體嬰同刻搶單後於原港虧稅又立即買回的空轉損耗。",
            f"- **散商資金最低谷與實盤啟動本金**：模式 A（開啟主動買貨透支）測得單商最大資金缺口最低谷為 `{s1.diagnostic_subrun.worst_trough_raw / m_scale:,.2f}` 元；模式 B（關閉透支）依 `{float(TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER.value):g}` 倍安全邊際配置 `{s1.funded_subrun.initial_trader_cash_whole:,}` 元起手後，散商全程最低餘額為 `{s1.funded_subrun.worst_trough_raw / m_scale:,.2f}` 元，並完成相同糧食救援任務。",
            "- **正式平衡待檢項目（價格坡度與貿易稅）**：目前雙向貿易稅（買 2% ＋ 賣 2%）與糧食低彈性（`0.25`）交互作用下，進口城糧食常態均衡停在 1 級中段（尚無法跨過雙向稅負推至 2 級）；後續正式調校數值時須一併檢討各貨種基準價、1～3 級彈性坡度與貿易稅率。",
            f"- **B3 人口遷入／失業降級動態觀察**：於 `{s4.b4_days}` 天壓測期間全海圖累計錄得貧民遷入 `{s4.b4_b3_total_poor_migrated:,}` 人、失業降級 `{s4.b4_b3_total_unemployed_demoted:,}` 人，後續調整城鄉貧民湧入與工坊轉型節奏時，可對應檢視 `MIGRATION_SPEED_PER_POINT`（目前待定 `{MIGRATION_SPEED_PER_POINT.value}`）與 `DAILY_UNEMPLOYED_DEMOTE_RATIO`（目前待定 `{DAILY_UNEMPLOYED_DEMOTE_RATIO.value}`）。",
            "",
        ]
    )
    return "\n".join(lines)


def _to_json_dict(report: FullL2VerificationReport) -> dict[str, Any]:
    return asdict(report)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="執行《白銀世紀》L2 四大標準情境與 B1/B2/B3/B4 壓測。"
    )
    parser.add_argument("--b4-cities", type=int, default=20)
    parser.add_argument("--b4-waypoints", type=int, default=6)
    parser.add_argument("--b4-fleets", type=int, default=40)
    parser.add_argument("--b4-days", type=int, default=360)
    parser.add_argument("--output-json", type=Path, default=None)
    parser.add_argument("--output-md", type=Path, default=None)
    parser.add_argument("--actions-run-url", type=str, default=None)
    args = parser.parse_args()

    report = run_all_l2_verification(
        b4_cities=args.b4_cities,
        b4_waypoints=args.b4_waypoints,
        b4_fleets=args.b4_fleets,
        b4_days=args.b4_days,
    )
    md = format_markdown_report(report, actions_run_url=args.actions_run_url)
    print(md)

    if args.output_json is not None:
        args.output_json.parent.mkdir(parents=True, exist_ok=True)
        args.output_json.write_text(
            json.dumps(_to_json_dict(report), ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
    if args.output_md is not None:
        args.output_md.parent.mkdir(parents=True, exist_ok=True)
        args.output_md.write_text(md, encoding="utf-8")


if __name__ == "__main__":
    main()
