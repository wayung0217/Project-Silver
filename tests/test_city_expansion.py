"""測試 L3B D1 城市動態擴建、三圈住宅選址、雙軌早鳥工坊、工坊封存與免費重啟系統。"""

from __future__ import annotations

from dataclasses import replace
from fractions import Fraction
from pathlib import Path
from types import MappingProxyType

from silver_sim import (
    AccountId,
    AccountType,
    CityExpansionConfig,
    CityExpansionEngine,
    CityMarketIntel,
    CitySimulationConfig,
    ConstructionKind,
    ConstructionRulesConfig,
    ConstructionStatus,
    FiveBandPriceModel,
    FleetRegistry,
    GoodPriceProfile,
    HousingBuildingSpec,
    HousingZoneQuota,
    HousingZoneRing,
    Ledger,
    MarketIntelProvider,
    Money,
    MultiCityWorld,
    PopulationFlowConfig,
    PriceBand,
    Quantity,
    ResidentClass,
    SatisfactionConfig,
    SeaChart,
    SeaLane,
    SeaNode,
    SeaNodeType,
    SingleCitySimulation,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
    WorkshopRecipeBlueprint,
    WorkshopState,
    WorldSimulationConfig,
    build_world_from_data,
    load_world_data,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

QTY_SCALE = 1000
MONEY_SCALE = 100


def _advance_days(world: MultiCityWorld, days: int) -> None:
    for _ in range(days):
        world.advance_day()


def _quota(
    *,
    inner_cap: int = 200,
    outer_cap: int = 200,
    inner_used: int = 100,
    outer_used: int = 0,
    suburb_used: int = 0,
) -> HousingZoneQuota:
    return HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=inner_cap,
        city_outer_bed_capacity=outer_cap,
        initial_inner_used_beds=inner_used,
        initial_outer_used_beds=outer_used,
        initial_suburb_used_beds=suburb_used,
    )


def _profile(base: int, elasticity: Fraction = Fraction(1, 2)) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 5),
        price_ceiling=Fraction(base * 5, 2),
        elasticity=elasticity,
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _base_expansion_config(
    *,
    enabled: bool = True,
    decision_interval_days: int = 7,
    city_wallet_gate_enabled: bool = False,
    city_wallet_safety_reserve: Fraction = Fraction(0, 1),
    housing_min_actual_occupancy_ratio: Fraction = Fraction(75, 100),
    housing_lookahead_days: int = 7,
    housing_max_new_per_review: int = 1,
    workshop_expansion_cooldown_days: int = 28,
    workshop_hot_expansion_cooldown_days: int = 14,
    workshop_post_start_grace_days: int = 28,
    workshop_severe_post_start_grace_days: int = 14,
    workshop_mothball_cooldown_days: int = 21,
    workshop_reopen_cooldown_days: int = 28,
    workshop_t1_emergency_reopen_cooldown_days: int = 7,
    loss_window_days: int = 14,
    loss_days_trigger: int = 10,
    severe_loss_days_trigger: int = 10,
    reopen_local_max_stock_days: Fraction = Fraction(15, 1),
    reopen_export_max_stock_days: Fraction = Fraction(22, 1),
    mothball_extreme_glut_stock_days: Fraction = Fraction(90, 1),
    workshop_capacity_band_step: Fraction = Fraction(1, 5),
    hot_shortage_price_ratio_of_base: Fraction = Fraction(115, 100),
    startup_zero_to_one_warmup_days: int = 0,
    intel_max_age_days: int = 30,
    external_producer_glut_port_ratio: Fraction = Fraction(50, 100),
    external_priority_bonus_weight: Fraction = Fraction(15, 100),
) -> CityExpansionConfig:
    return CityExpansionConfig(
        enabled=enabled,
        decision_interval_days=decision_interval_days,
        city_wallet_gate_enabled=city_wallet_gate_enabled,
        city_wallet_safety_reserve=city_wallet_safety_reserve,
        housing_standard_beds=40,
        housing_zone_scores={"inner_core": 100, "city_outer": 60, "suburb": 40},
        housing_zone_vacant_ratios={
            "inner_core": Fraction(1, 1),
            "city_outer": Fraction(2, 1),
        },
        housing_occupancy_trigger_ratio=Fraction(85, 100),
        housing_min_actual_occupancy_ratio=housing_min_actual_occupancy_ratio,
        housing_lookahead_days=housing_lookahead_days,
        housing_max_new_per_review=housing_max_new_per_review,
        city_safety_reserve_days=Fraction(5, 1),
        player_safety_reserve_days=Fraction(0, 1),
        buy_order_price_multiplier=Fraction(115, 100),
        housing_buy_order_priority_rank=0,
        workshop_buy_order_priority_rank=1,
        housing_build_days=10,
        workshop_build_days=14,
        construction_cash_cost_ratio_of_materials=Fraction(2, 1),
        housing_build_materials={"timber": Fraction(8, 1), "bricks": Fraction(6, 1)},
        workshop_build_materials_by_tier={
            1: {"timber": Fraction(12, 1), "bricks": Fraction(8, 1)},
            2: {"timber": Fraction(14, 1), "bricks": Fraction(10, 1), "tools": Fraction(4, 1)},
            3: {"timber": Fraction(16, 1), "bricks": Fraction(12, 1), "tools": Fraction(6, 1)},
        },
        workshop_capacity_band_step=workshop_capacity_band_step,
        workshop_expansion_cooldown_days=workshop_expansion_cooldown_days,
        workshop_hot_expansion_cooldown_days=workshop_hot_expansion_cooldown_days,
        existing_workshop_min_occupancy_ratio=Fraction(80, 100),
        signal_window_days=14,
        high_price_ratio_of_base=Fraction(105, 100),
        hot_shortage_price_ratio_of_base=hot_shortage_price_ratio_of_base,
        local_shortage_band_day_ratio=Fraction(50, 100),
        local_tight_stock_days=Fraction(15, 1),
        export_local_max_stock_days=Fraction(22, 1),
        startup_zero_to_one_warmup_days=startup_zero_to_one_warmup_days,
        intel_max_age_days=intel_max_age_days,
        external_shortage_port_ratio=Fraction(25, 100),
        external_producer_glut_port_ratio=external_producer_glut_port_ratio,
        external_priority_bonus_weight=external_priority_bonus_weight,
        min_expansion_margin_ratio=Fraction(15, 100),
        upgrade_base_lookahead_days=30,
        upgrade_base_min_people=2,
        workshop_post_start_grace_days=workshop_post_start_grace_days,
        workshop_severe_post_start_grace_days=workshop_severe_post_start_grace_days,
        workshop_mothball_cooldown_days=workshop_mothball_cooldown_days,
        loss_window_days=loss_window_days,
        loss_days_trigger=loss_days_trigger,
        severe_loss_margin_threshold=Fraction(-30, 100),
        severe_loss_days_trigger=severe_loss_days_trigger,
        mothball_extreme_glut_stock_days=mothball_extreme_glut_stock_days,
        workshop_reopen_cooldown_days=workshop_reopen_cooldown_days,
        workshop_t1_emergency_reopen_cooldown_days=workshop_t1_emergency_reopen_cooldown_days,
        reopen_min_input_buffer_days=Fraction(2, 1),
        reopen_local_max_stock_days=reopen_local_max_stock_days,
        reopen_export_max_stock_days=reopen_export_max_stock_days,
        ping_pong_window_days=60,
    )


def _construction_rules(ce: CityExpansionConfig) -> ConstructionRulesConfig:
    return ConstructionRulesConfig(
        city_safety_reserve_days=ce.city_safety_reserve_days,
        buy_order_price_multiplier=ce.buy_order_price_multiplier,
        player_safety_reserve_days=ce.player_safety_reserve_days,
        city_wallet_gate_enabled=ce.city_wallet_gate_enabled,
        city_wallet_safety_reserve=ce.city_wallet_safety_reserve,
        housing_buy_order_priority_rank=ce.housing_buy_order_priority_rank,
        workshop_buy_order_priority_rank=ce.workshop_buy_order_priority_rank,
    )


def _sim_cfg(
    *,
    per_capita_poor: dict[str, Fraction] | None = None,
    wages_by_class: dict[ResidentClass, Fraction] | None = None,
    migration_speed: Fraction = Fraction(1, 5),
    upgrade_rate: Fraction = Fraction(5, 100),
    inactive_weight: Fraction = Fraction(25, 100),
    local_prod_ref_weight: Fraction = Fraction(50, 100),
    inactive_prod_ref_weight: Fraction = Fraction(25, 100),
    active_min_ref_ratio: Fraction = Fraction(50, 100),
) -> CitySimulationConfig:
    poor_pc = per_capita_poor if per_capita_poor is not None else {"rice": Fraction(1, 2)}
    wages = (
        wages_by_class
        if wages_by_class is not None
        else {
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(2, 1),
            ResidentClass.ELITE: Fraction(4, 1),
        }
    )
    return CitySimulationConfig(
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        trade_tax_rate=Fraction(2, 100),
        inactive_city_workshop_weight=inactive_weight,
        local_production_reference_weight=local_prod_ref_weight,
        inactive_city_workshop_production_weight=inactive_prod_ref_weight,
        active_city_workshop_min_reference_ratio=active_min_ref_ratio,
        per_capita_consumption={
            ResidentClass.POOR: poor_pc,
            ResidentClass.MIDDLE: poor_pc,
            ResidentClass.ELITE: poor_pc,
            ResidentClass.RICH: poor_pc,
        },
        necessity_shortage_penalties={
            ResidentClass.POOR: {"rice": Fraction(15, 1)} if "rice" in poor_pc else {},
            ResidentClass.MIDDLE: {},
            ResidentClass.ELITE: {},
            ResidentClass.RICH: {},
        },
        consumer_good_bonuses={},
        wages_by_class=wages,
        rents_by_class={
            ResidentClass.POOR: Fraction(1, 2),
            ResidentClass.MIDDLE: Fraction(1, 1),
            ResidentClass.ELITE: Fraction(2, 1),
            ResidentClass.RICH: Fraction(4, 1),
        },
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction(100, 1),
            base_cap=Fraction(100, 1),
            migration_threshold=Fraction(60, 1),
            rise_step=Fraction(5, 1),
            fall_step=Fraction(2, 1),
            shortage_min_speed_ratio=Fraction(10, 100),
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=Fraction(100, 1),
            migration_threshold=Fraction(60, 1),
            leave_threshold=Fraction(30, 1),
            rich_demote_threshold=Fraction(40, 1),
            daily_upgrade_rate_cap=upgrade_rate,
            daily_unemployed_demote_ratio=Fraction(1, 1),
            migration_speed_per_point=migration_speed,
            unemployed_poor_migration_threshold=20,
            leave_speed_per_point=Fraction(1, 100),
            rich_demote_speed_per_point=Fraction(1, 100),
            poor_floor_vacancy_ratio=Fraction(0, 1),
        ),
    )


def _dummy_world(
    *,
    cities: dict[str, SingleCitySimulation],
    ledger: Ledger,
    engine: CityExpansionEngine | None = None,
) -> MultiCityWorld:
    port_ids = sorted(cities.keys())
    nodes = tuple(SeaNode(cid, SeaNodeType.PORT) for cid in port_ids)
    lanes: list[SeaLane] = []
    for idx in range(len(port_ids) - 1):
        lanes.extend(
            SeaChart.bidirectional_lane(port_ids[idx], port_ids[idx + 1], Fraction(4, 1))
        )
    chart = SeaChart(nodes=nodes, lanes=tuple(lanes))
    fleets = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    world_cfg = WorldSimulationConfig(
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        ticks_per_day=24,
        port_min_stay_ticks=4,
        min_voyage_ticks=1,
        default_good_cargo_space=Fraction(1, 1),
    )
    return MultiCityWorld(
        config=world_cfg,
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        city_expansion_handler=engine,
    )


def test_deterministic_weekly_stagger_shared_seed_and_uniform_spread() -> None:
    """16 城週檢相位日由共用隨機種子確定性決定，換種子有異、同種子重現、且均勻分布一週 7 天。"""
    ce = _base_expansion_config(decision_interval_days=7)
    city_ids = tuple(f"city_{i:02d}" for i in range(16))

    eng_42_a = CityExpansionEngine(
        config=ce,
        base_prices={"rice": Fraction(10, 1)},
        recipes_by_output={},
        good_tiers={"rice": 1},
        stagger_seed=42,
    )
    eng_42_b = CityExpansionEngine(
        config=ce,
        base_prices={"rice": Fraction(10, 1)},
        recipes_by_output={},
        good_tiers={"rice": 1},
        stagger_seed=42,
    )
    eng_101 = CityExpansionEngine(
        config=ce,
        base_prices={"rice": Fraction(10, 1)},
        recipes_by_output={},
        good_tiers={"rice": 1},
        stagger_seed=101,
    )

    ph_42_a = eng_42_a.initialize_phases(city_ids)
    ph_42_b = eng_42_b.initialize_phases(city_ids)
    ph_101 = eng_101.initialize_phases(city_ids)

    assert ph_42_a == ph_42_b
    assert ph_42_a != ph_101
    counts = {d: sum(1 for v in ph_42_a.values() if v == d) for d in range(7)}
    assert all(c in (2, 3) for c in counts.values())


def test_housing_lookahead_burst_three_ring_order_and_player_visibility() -> None:
    """爆發期同週可連開多棟 40 床住宅並依 100→60→40 填滿；玩家籌料中不計、已料齊 BUILDING 才計入。"""
    ce = _base_expansion_config(decision_interval_days=7)
    base_prices = {"rice": Fraction(10, 1), "timber": Fraction(20, 1), "bricks": Fraction(14, 1)}
    model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base_prices.items()})
    cfg = _sim_cfg(migration_speed=Fraction(1, 1))

    ledger = Ledger(money_scale=MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    c_acct = AccountId(AccountType.CITY, "boom_port")
    p_acct = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(gov, Money.zero(MONEY_SCALE))
    ledger.register_account(c_acct, Money.zero(MONEY_SCALE))
    ledger.register_account(p_acct, Money.from_whole(100000, MONEY_SCALE))

    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    c_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "boom_port", "boom_port"))
    p_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "boom_port", "player_1"))
    for gid in ("rice", "timber", "bricks"):
        c_wh.initialize_cold_start(
            gid,
            Quantity.from_whole(1000, QTY_SCALE),
            Money.from_whole(int(base_prices[gid]), MONEY_SCALE),
        )
    # 只放剛好足夠 1 棟而不夠 2 棟的玩家倉庫：確保玩家 1 棟能進 BUILDING，另一棟停在 GATHERING_MATERIALS
    p_wh.initialize_cold_start(
        "timber", Quantity.from_whole(8, QTY_SCALE), Money.from_whole(20, MONEY_SCALE)
    )
    p_wh.initialize_cold_start(
        "bricks", Quantity.from_whole(6, QTY_SCALE), Money.from_whole(14, MONEY_SCALE)
    )

    # 內圈剩 40 床額度、外圍剩 40 床額度，其餘須進郊區
    quota = _quota(
        inner_cap=140,
        outer_cap=140,
        inner_used=100,
        outer_used=100,
        suburb_used=0,
    )
    # 初始 180 人、200 床；poor_sat=100 -> 14 天可遷入 560，工坊尚有 120 職缺
    # projected_pop = 180 + min(120, 560) = 300; 門檻 0.85 -> 須至少 353 床 (200 + 4*40 = 360)
    city = SingleCitySimulation(
        city_id="boom_port",
        config=cfg,
        price_model=model,
        tracked_goods=("rice", "timber", "bricks"),
        specialty_goods=frozenset(),
        initial_populations={ResidentClass.POOR: 180},
        initial_satisfactions={ResidentClass.POOR: Fraction(100, 1)},
        housing_buildings=(
            HousingBuildingSpec("h_inner", c_acct, beds=100, location_score=100),
            HousingBuildingSpec("h_outer", c_acct, beds=100, location_score=60),
        ),
        workshops=(
            WorkshopState(
                workshop_id="ws_rice_1",
                owner_account=c_acct,
                warehouse_id=c_wh.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=180,
                max_workers=300,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(100, QTY_SCALE),
            ),
        ),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=c_wh,
        housing_zone_quota=quota,
        construction_rules=_construction_rules(ce),
    )

    engine = CityExpansionEngine(
        config=ce,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers={"rice": 1, "timber": 1, "bricks": 1},
        stagger_seed=42,
    )
    world = _dummy_world(cities={"boom_port": city}, ledger=ledger, engine=engine)

    # 先由玩家立 1 棟料齊進 BUILDING（耗盡內圈最後 40 床額度），再立 1 棟缺料空殼留於 GATHERING_MATERIALS（耗盡外圍 40 床）
    p_ready = city.start_housing_construction(
        owner_account=p_acct,
        owner_warehouse=p_wh,
        beds=40,
        required_materials={
            "timber": Quantity.from_whole(8, QTY_SCALE),
            "bricks": Quantity.from_whole(6, QTY_SCALE),
        },
        base_prices=base_prices,
        total_build_days=10,
        cash_cost=Money.zero(MONEY_SCALE),
        round_index=0,
    )
    assert p_ready.status is ConstructionStatus.BUILDING
    assert p_ready.housing_spec is not None and p_ready.housing_spec.zone_ring is HousingZoneRing.INNER_CORE

    p_shell = city.start_housing_construction(
        owner_account=p_acct,
        owner_warehouse=p_wh,
        beds=40,
        required_materials={
            "timber": Quantity.from_whole(8, QTY_SCALE),
            "bricks": Quantity.from_whole(6, QTY_SCALE),
        },
        base_prices=base_prices,
        total_build_days=10,
        cash_cost=Money.zero(MONEY_SCALE),
        round_index=0,
    )
    assert p_shell.status is ConstructionStatus.GATHERING_MATERIALS
    assert p_shell.housing_spec is not None and p_shell.housing_spec.zone_ring is HousingZoneRing.CITY_OUTER

    cm = city.construction_manager
    assert cm is not None
    # 玩家 BUILDING 的 40 床納入計算，空殼 GATHERING_MATERIALS 的 40 床不計入
    assert cm.counted_in_progress_housing_beds() == 40

    # Day 1 即是單城唯一相位日（實際佔床 180/240 = 75% >= 75%，7 天預期 300/240 >= 85%）：
    # 受每週最多立項 1 棟住宅限制，Day 1 先立 1 棟於郊區，不會一次暴衝連開多棟；
    # 待玩家與第 1 棟住宅完工並逐漸住滿後，於後續週檢（30 天內）穩健續開至足夠床位。
    _advance_days(world, 1)
    assert engine.telemetry_snapshot().housing_started_total == 1

    _advance_days(world, 28)
    tel = engine.telemetry_snapshot()
    assert tel.housing_started_total >= 3
    city_projects = [
        p
        for p in cm.list_projects()
        if p.owner_account == c_acct and p.kind is ConstructionKind.HOUSING
    ]
    assert len(city_projects) == tel.housing_started_total
    assert all(
        p.housing_spec is not None
        and p.housing_spec.zone_ring is HousingZoneRing.SUBURB
        and p.housing_spec.location_score == 40
        for p in city_projects
    )
    assert ledger.verify_conservation().imbalance.raw == 0


def test_housing_not_built_when_poor_satisfaction_at_or_below_threshold() -> None:
    """貧民滿意度 <= 遷入門檻時（缺糧停滯或衰退城），絕不核准加蓋新住宅。"""
    ce = _base_expansion_config(decision_interval_days=7)
    base_prices = {"rice": Fraction(10, 1), "timber": Fraction(20, 1), "bricks": Fraction(14, 1)}
    model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base_prices.items()})
    cfg = _sim_cfg()
    ledger = Ledger(money_scale=MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    c_acct = AccountId(AccountType.CITY, "sad_city")
    ledger.register_account(gov, Money.zero(MONEY_SCALE))
    ledger.register_account(c_acct, Money.zero(MONEY_SCALE))
    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    c_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "sad_city", "sad_city"))
    # 不放米使貧民滿意度停在或跌破遷入門檻 60
    c_wh.initialize_cold_start("timber", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
    c_wh.initialize_cold_start("bricks", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))

    city = SingleCitySimulation(
        city_id="sad_city",
        config=cfg,
        price_model=model,
        tracked_goods=("rice", "timber", "bricks"),
        specialty_goods=frozenset(),
        initial_populations={ResidentClass.POOR: 100},
        initial_satisfactions={ResidentClass.POOR: Fraction(60, 1)},
        housing_buildings=(HousingBuildingSpec("h1", c_acct, beds=100, location_score=100),),
        workshops=(),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=c_wh,
        housing_zone_quota=_quota(),
        construction_rules=_construction_rules(ce),
    )
    engine = CityExpansionEngine(
        config=ce,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers={"rice": 1, "timber": 1, "bricks": 1},
        stagger_seed=42,
    )
    world = _dummy_world(cities={"sad_city": city}, ledger=ledger, engine=engine)
    _advance_days(world, 7)
    assert engine.telemetry_snapshot().housing_started_total == 0


class _CustomExternalIntelProvider(MarketIntelProvider):
    """測試用外港情報提供者：可自訂外港供需窗口（如模擬未來 F2 孤立港無外部情報）。"""

    def __init__(self, *, expose_external: bool, ext_rice_stock: int = 20) -> None:
        self._expose = expose_external
        self._ext_rice_stock = ext_rice_stock

    def get_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,  # noqa: ARG002
        current_tick: int,
    ) -> CityMarketIntel:
        city = world.get_city(city_id)
        market = city.market
        stocks = {g: city.city_warehouse.quantity_of(g) for g in city.tracked_goods}
        if city_id == "ext_port":
            stocks["rice"] = Quantity.from_whole(self._ext_rice_stock, QTY_SCALE)
        return CityMarketIntel(
            city_id=city_id,
            qty_scale=world.config.qty_scale,
            money_scale=world.config.money_scale,
            trade_tax_rate=market.trade_tax_rate,
            price_model=market._price_model,  # noqa: SLF001
            daily_consumption=market.pricing_reference_rate,
            specialty_goods=frozenset(g for g in city.tracked_goods if market.is_specialty(g)),
            stocks_by_good=stocks,
            observed_tick=current_tick,
            true_daily_consumption=market.daily_consumption,
        )

    def get_all_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        cids = world.list_city_ids() if self._expose else [observer_port_id]
        return {
            cid: self.get_city_intel(
                world, cid, observer_port_id=observer_port_id, current_tick=current_tick
            )
            for cid in cids
        }


def test_dual_track_workshop_expansion_external_early_warning_and_cooldowns() -> None:
    """驗證 B-1 大商賈擴建：0→1 暖機與外部開荒、既有廠拒跟風爆倉、滾燙急缺 14 天快步冷卻與對手工地禮讓/照搶。"""
    base_prices = {
        "rice": Fraction(10, 1),
        "timber": Fraction(20, 1),
        "bricks": Fraction(14, 1),
    }
    model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base_prices.items()})
    cfg = _sim_cfg(
        per_capita_poor={"rice": Fraction(1, 5)},
        wages_by_class={ResidentClass.POOR: Fraction(1, 1)},
        migration_speed=Fraction(0, 1),
        local_prod_ref_weight=Fraction(50, 100),
    )

    def _run_scenario(
        *,
        expose_external: bool,
        rice_stock: int,
        ws_workers: int,
        days: int,
        warmup_days: int = 35,
        cooldown_days: int = 28,
        hot_cooldown_days: int = 14,
        glut_prod_stock: int | None = None,
        rival_status: ConstructionStatus | None = None,
    ) -> tuple[int, int]:
        ce = _base_expansion_config(
            decision_interval_days=1,
            workshop_expansion_cooldown_days=cooldown_days,
            workshop_hot_expansion_cooldown_days=hot_cooldown_days,
            startup_zero_to_one_warmup_days=warmup_days,
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))

        def _make_city(
            cid: str,
            r_stock: int,
            spec: frozenset[str],
            pop: int,
            workers: int,
            prepare_rival_materials: bool = False,
        ) -> SingleCitySimulation:
            c_acct = AccountId(AccountType.CITY, cid)
            p_acct = AccountId(AccountType.PLAYER, f"pl_{cid}")
            ledger.register_account(c_acct, Money.zero(MONEY_SCALE))
            ledger.register_account(p_acct, Money.from_whole(100000, MONEY_SCALE))
            wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
            wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, cid, cid))
            wh.initialize_cold_start("rice", Quantity.from_whole(r_stock, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
            wh.initialize_cold_start("timber", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
            wh.initialize_cold_start("bricks", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
            p_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, cid, f"pl_{cid}"))
            if prepare_rival_materials:
                p_wh.initialize_cold_start("timber", Quantity.from_whole(12, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
                p_wh.initialize_cold_start("bricks", Quantity.from_whole(8, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
            workshops = (
                (
                    WorkshopState(
                        workshop_id=f"ws_{cid}_rice",
                        owner_account=c_acct,
                        warehouse_id=wh.warehouse_id,
                        worker_class=ResidentClass.POOR,
                        active_workers=workers,
                        max_workers=30,
                        is_mothballed=False,
                        output_good_id="rice",
                        full_output_qty=Quantity.from_whole(30, QTY_SCALE),
                        completed_day=0,
                    ),
                )
                if workers > 0
                else ()
            )
            return SingleCitySimulation(
                city_id=cid,
                config=cfg,
                price_model=model,
                tracked_goods=("rice", "timber", "bricks"),
                specialty_goods=spec,
                initial_populations={ResidentClass.POOR: pop},
                initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
                housing_buildings=(HousingBuildingSpec(f"h_{cid}", c_acct, beds=500, location_score=100),),
                workshops=workshops,
                ledger=ledger,
                warehouse_registry=wh_reg,
                city_account=c_acct,
                gov_account=gov,
                city_warehouse=wh,
                housing_zone_quota=_quota(inner_cap=1000, outer_cap=1000, inner_used=500),
                construction_rules=_construction_rules(ce),
            )

        prod_city = _make_city(
            "prod_port",
            rice_stock,
            frozenset({"rice"}),
            pop=150,
            workers=ws_workers,
            prepare_rival_materials=(rival_status is ConstructionStatus.BUILDING),
        )
        cities_map = {
            "prod_port": prod_city,
            "ext_port": _make_city("ext_port", 700, frozenset(), pop=100, workers=0),
        }
        if glut_prod_stock is not None:
            cities_map["other_prod"] = _make_city(
                "other_prod", glut_prod_stock, frozenset({"rice"}), pop=100, workers=30
            )
        bp = WorkshopRecipeBlueprint(
            output_good_id="rice",
            tier=1,
            worker_class=ResidentClass.POOR,
            max_workers=30,
            full_output_qty=Quantity.from_whole(30, QTY_SCALE),
            full_input_demands=(),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={"rice": bp},
            good_tiers={"rice": 1, "timber": 1, "bricks": 1},
            stagger_seed=42,
            intel_provider=_CustomExternalIntelProvider(
                expose_external=expose_external, ext_rice_stock=10
            ),
        )
        world = _dummy_world(cities=cities_map, ledger=ledger, engine=engine)
        if rival_status is not None:
            p_acct = AccountId(AccountType.PLAYER, "pl_prod_port")
            p_wh = prod_city.warehouse_registry.get_warehouse(
                WarehouseId(WarehouseOwnerType.PLAYER, "prod_port", "pl_prod_port")
            )
            proj = prod_city.start_workshop_construction(
                owner_account=p_acct,
                owner_warehouse=p_wh,
                worker_class=ResidentClass.POOR,
                max_workers=30,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(30, QTY_SCALE),
                full_input_demands=(),
                required_materials={
                    "timber": Quantity.from_whole(12, QTY_SCALE),
                    "bricks": Quantity.from_whole(8, QTY_SCALE),
                },
                base_prices=base_prices,
                total_build_days=50,
                cash_cost=Money.zero(MONEY_SCALE),
                round_index=0,
            )
            assert proj.status is rival_status
        _advance_days(world, days)
        tel = engine.telemetry_snapshot()
        return (
            tel.by_city["prod_port"].workshop_started_total,
            tel.by_city["ext_port"].workshop_started_total,
        )

    # 1. 既有有廠城市且本地平穩（19d, 現價==基準價）：即使外港缺貨亦不盲目跟風擴建
    assert _run_scenario(expose_external=True, rice_stock=570, ws_workers=30, days=30, warmup_days=0) == (0, 0)

    # 2. 0→1 開荒：35 天暖機期內本地不 0/1 級缺貨時暫緩；過 35 天暖機後外港缺貨（且無產地爆倉）准予開荒立項
    p_warm, _ = _run_scenario(expose_external=True, rice_stock=1600, ws_workers=0, days=20, warmup_days=35)
    assert p_warm == 0
    p_yes, e_yes = _run_scenario(expose_external=True, rice_stock=1600, ws_workers=0, days=36, warmup_days=35)
    assert p_yes == 1
    assert e_yes == 0

    # 3. 孤立港（無外港情報）且本地不缺時安全跳過
    p_no, _ = _run_scenario(expose_external=False, rice_stock=2000, ws_workers=0, days=40, warmup_days=35)
    assert p_no == 0

    # 4. 滾燙急缺（0/1 級且現價 >= 1.15x）使用 14 天快步冷卻：第 14 天立即立項
    p_hot, _ = _run_scenario(
        expose_external=False, rice_stock=50, ws_workers=30, days=14, cooldown_days=28, hot_cooldown_days=14
    )
    assert p_hot == 1

    # 5. 對手行為禮讓邊界：有對手已料齊 BUILDING 且本地非 0/1 級急缺時禮讓不搶；對手只是 GATHERING 空殼時照蓋
    p_yield, _ = _run_scenario(
        expose_external=True, rice_stock=1600, ws_workers=0, days=36, warmup_days=35,
        rival_status=ConstructionStatus.BUILDING,
    )
    assert p_yield == 0
    p_shell, _ = _run_scenario(
        expose_external=True, rice_stock=1600, ws_workers=0, days=36, warmup_days=35,
        rival_status=ConstructionStatus.GATHERING_MATERIALS,
    )
    assert p_shell == 1
    # 公開碼頭已亮 0/1 級紅燈時，即使對手在 BUILDING 仍照搶蓋
    p_rush, _ = _run_scenario(
        expose_external=False, rice_stock=50, ws_workers=30, days=14,
        rival_status=ConstructionStatus.BUILDING,
    )
    assert p_rush == 1
    # 外港顯示其他同貨產地普遍爆倉 (Band 4, 2000 份)，判為缺船而非缺產能，開荒踩煞車
    p_bn, _ = _run_scenario(
        expose_external=True, rice_stock=1600, ws_workers=0, days=36, warmup_days=35,
        glut_prod_stock=2000,
    )
    assert p_bn == 0


def test_workshop_expansion_conservative_margin_band0_input_and_t2_upgrade_base() -> None:
    """驗證二級加工廠擴建：加工料 0 級斷供封鎖、保守原料毛利門檻、以及中產勞力 30 天低階升級基數檢核。"""
    ce = _base_expansion_config(
        decision_interval_days=1,
        workshop_expansion_cooldown_days=0,
    )
    base_prices = {
        "rice": Fraction(10, 1),
        "hemp": Fraction(12, 1),
        "cloth": Fraction(20, 1),
        "timber": Fraction(20, 1),
        "bricks": Fraction(14, 1),
        "tools": Fraction(30, 1),
    }
    bp_cloth = WorkshopRecipeBlueprint(
        output_good_id="cloth",
        tier=2,
        worker_class=ResidentClass.MIDDLE,
        max_workers=15,
        full_output_qty=Quantity.from_whole(30, QTY_SCALE),
        full_input_demands=(("hemp", Quantity.from_whole(15, QTY_SCALE)),),
    )

    def _run_cloth_check(
        *,
        hemp_stock: int,
        poor_pop: int,
        poor_sat: Fraction,
        cloth_base: Fraction,
        cloth_stock: int = 10,
    ) -> int:
        prices = dict(base_prices)
        prices["cloth"] = cloth_base
        local_model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in prices.items()})
        cfg = _sim_cfg(
            per_capita_poor={"rice": Fraction(1, 2), "hemp": Fraction(1, 2), "cloth": Fraction(1, 4)},
            upgrade_rate=Fraction(5, 100),
            migration_speed=Fraction(0, 1),
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        c_acct = AccountId(AccountType.CITY, "mill_city")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))
        ledger.register_account(c_acct, Money.zero(MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "mill_city", "mill_city"))
        wh.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
        wh.initialize_cold_start("hemp", Quantity.from_whole(hemp_stock, QTY_SCALE), Money.from_whole(12, MONEY_SCALE))
        wh.initialize_cold_start("cloth", Quantity.from_whole(cloth_stock, QTY_SCALE), Money.from_whole(int(cloth_base), MONEY_SCALE))
        wh.initialize_cold_start("timber", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
        wh.initialize_cold_start("bricks", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
        wh.initialize_cold_start("tools", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(30, MONEY_SCALE))

        city = SingleCitySimulation(
            city_id="mill_city",
            config=cfg,
            price_model=local_model,
            tracked_goods=tuple(prices.keys()),
            specialty_goods=frozenset({"cloth"}),
            initial_populations={ResidentClass.POOR: poor_pop, ResidentClass.MIDDLE: 0},
            initial_satisfactions={
                ResidentClass.POOR: poor_sat,
                ResidentClass.MIDDLE: Fraction(80, 1),
            },
            housing_buildings=(HousingBuildingSpec("h1", c_acct, beds=500, location_score=100),),
            workshops=(),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
            housing_zone_quota=_quota(inner_cap=1000, outer_cap=1000, inner_used=500),
            construction_rules=_construction_rules(ce),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=prices,
            recipes_by_output={"cloth": bp_cloth},
            good_tiers={g: (2 if g in ("cloth", "tools") else 1) for g in prices},
            stagger_seed=42,
        )
        world = _dummy_world(cities={"mill_city": city}, ledger=ledger, engine=engine)
        _advance_days(world, 1)
        return engine.telemetry_snapshot().workshop_started_total

    # 1. 滿足條件：hemp 足夠非 0 級、poor=100 且 poor_sat=100（30 天升出 floor(100*0.05*30)=150>=2）、布基價 20 夠毛利
    assert _run_cloth_check(hemp_stock=1000, poor_pop=100, poor_sat=Fraction(100, 1), cloth_base=Fraction(20, 1)) == 1
    # 2. 原料麻 0 級斷供 -> 禁止蓋新布坊
    assert _run_cloth_check(hemp_stock=10, poor_pop=100, poor_sat=Fraction(100, 1), cloth_base=Fraction(20, 1)) == 0
    # 3. 貧民基數過小（poor=1 -> 30 天只升 1 人 < min_people=2） -> 中產勞力接班不足，禁止擴廠
    assert _run_cloth_check(hemp_stock=1000, poor_pop=1, poor_sat=Fraction(100, 1), cloth_base=Fraction(20, 1)) == 0
    # 4. 麻在庫過剩壓至 4 級地板價（2.4）、布處 1 級緊缺（stock=150 約 6 天，售價≈1.096*base）：
    #    當布基價僅 7 時，若錯用本地麻價算毛利會高達 +249%，但保守原料口徑 max(2.4, 12)=12 下毛利率僅 +9.6% < +15% -> 禁止蓋新布坊
    assert (
        _run_cloth_check(
            hemp_stock=3000,
            cloth_stock=150,
            poor_pop=100,
            poor_sat=Fraction(100, 1),
            cloth_base=Fraction(7, 1),
        )
        == 0
    )
    #    對照：相同 Band 1 庫存條件下把布基價調回 20，保守毛利率 +213% >= +15% -> 放行蓋廠
    assert (
        _run_cloth_check(
            hemp_stock=3000,
            cloth_stock=150,
            poor_pop=100,
            poor_sat=Fraction(100, 1),
            cloth_base=Fraction(20, 1),
        )
        == 1
    )


def test_mothball_zero_worker_exemption_tiered_rules_and_free_reopen_deadlock_escape() -> None:
    """驗證 0 人空廠免虧損、嚴重／輕微虧損分級封存＋即時遣散＋0.25 權重，及純工業貨 0 日消費免費重啟解套。"""
    ce = _base_expansion_config(
        decision_interval_days=1,
        workshop_post_start_grace_days=5,
        workshop_severe_post_start_grace_days=5,
        workshop_mothball_cooldown_days=5,
        workshop_reopen_cooldown_days=5,
        workshop_expansion_cooldown_days=28,
        loss_window_days=14,
        loss_days_trigger=10,
    )
    base_prices = {
        "rice": Fraction(10, 1),
        "timber": Fraction(20, 1),
        "bricks": Fraction(14, 1),
        "tools": Fraction(30, 1),
    }
    model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base_prices.items()})
    cfg = _sim_cfg(
        per_capita_poor={"rice": Fraction(1, 2)},
        wages_by_class={ResidentClass.POOR: Fraction(5, 1), ResidentClass.MIDDLE: Fraction(5, 1)},
        migration_speed=Fraction(0, 1),
        upgrade_rate=Fraction(0, 1),
        inactive_weight=Fraction(25, 100),
        local_prod_ref_weight=Fraction(50, 100),
    )

    ledger = Ledger(money_scale=MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    c_acct = AccountId(AccountType.CITY, "sakai")
    ledger.register_account(gov, Money.zero(MONEY_SCALE))
    ledger.register_account(c_acct, Money.zero(MONEY_SCALE))
    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "sakai", "sakai"))
    wh.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
    # 缺料 timber=0：讓 active 磚窯停產白付工資（100% 嚴重虧損），同時 0 人空窯 ws_bricks_idle 絕不計虧損
    wh.initialize_cold_start("bricks", Quantity.from_whole(10, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))

    ws_active = WorkshopState(
        workshop_id="ws_bricks_active",
        owner_account=c_acct,
        warehouse_id=wh.warehouse_id,
        worker_class=ResidentClass.POOR,
        active_workers=10,
        max_workers=15,
        is_mothballed=False,
        output_good_id="bricks",
        full_output_qty=Quantity.from_whole(15, QTY_SCALE),
        full_input_demands=(("timber", Quantity.from_whole(10, QTY_SCALE)),),
        completed_day=0,
    )
    ws_idle = WorkshopState(
        workshop_id="ws_tools_idle",
        owner_account=c_acct,
        warehouse_id=wh.warehouse_id,
        worker_class=ResidentClass.MIDDLE,
        active_workers=0,
        max_workers=15,
        is_mothballed=False,
        output_good_id="tools",
        full_output_qty=Quantity.from_whole(15, QTY_SCALE),
        full_input_demands=(("timber", Quantity.from_whole(10, QTY_SCALE)),),
        completed_day=0,
    )

    city = SingleCitySimulation(
        city_id="sakai",
        config=cfg,
        price_model=model,
        tracked_goods=tuple(base_prices.keys()),
        specialty_goods=frozenset({"bricks"}),
        initial_populations={ResidentClass.POOR: 10, ResidentClass.MIDDLE: 0},
        initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        housing_buildings=(HousingBuildingSpec("h1", c_acct, beds=100, location_score=100),),
        workshops=(ws_active, ws_idle),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=wh,
        housing_zone_quota=_quota(inner_cap=200, outer_cap=200, inner_used=100),
        construction_rules=_construction_rules(ce),
    )
    bp_bricks = WorkshopRecipeBlueprint(
        output_good_id="bricks",
        tier=1,
        worker_class=ResidentClass.POOR,
        max_workers=15,
        full_output_qty=Quantity.from_whole(15, QTY_SCALE),
        full_input_demands=(("timber", Quantity.from_whole(10, QTY_SCALE)),),
    )
    engine = CityExpansionEngine(
        config=ce,
        base_prices=base_prices,
        recipes_by_output={"bricks": bp_bricks},
        good_tiers={"rice": 1, "timber": 1, "bricks": 1, "tools": 2},
        stagger_seed=42,
    )
    world = _dummy_world(cities={"sakai": city}, ledger=ledger, engine=engine)

    # 跑 12 天（> 5d 保護期＋10 天虧損）：應把 bricks 群組直降至 0%，且 0 人空廠群組 ws_tools_idle 絕不誤封
    _advance_days(world, 12)
    tel_mid = engine.telemetry_snapshot()
    assert tel_mid.workshop_mothballed_total == 1
    assert tel_mid.workshop_stopped_zero_total == 1
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map["ws_bricks_active"].is_mothballed is True
    assert ws_map["ws_bricks_active"].effective_capacity_ratio == Fraction(0)
    assert ws_map["ws_bricks_active"].active_workers == 0
    assert ws_map["ws_tools_idle"].is_mothballed is False
    assert ws_map["ws_tools_idle"].effective_capacity_ratio == Fraction(1)
    # 統一勞動力池：ws_tools_idle 未封存且無員工，本城失業貧民會於當日補入部分人員；
    # 確認 bricks 已封存且兩者合計原料需求 >= 5（依實際在職＋0.25 權重）
    assert city.market.daily_consumption.consumption_of("timber") >= Fraction(5, 1)

    # 原料仍缺時即使續跑 6 天仍保持封存，絕不無原料盲目重啟
    _advance_days(world, 6)
    assert engine.telemetry_snapshot().workshop_reopened_total == 0

    # (B) 純工業品（daily_consumption["bricks"] == 0）採對稱 0.25 產能參考分母：4 級爆倉時即使備齊原料也不重啟，去化至 2 級後立即免費重啟（0 元 0 材料 0 工期）
    from silver_sim import Ship, ShipTypeSpec, fleet_buy_from_market

    ledger2 = Ledger(money_scale=MONEY_SCALE)
    gov2 = AccountId(AccountType.GOV, "gov")
    c2 = AccountId(AccountType.CITY, "reopen_port")
    p2 = AccountId(AccountType.PLAYER, "timber_supplier")
    ledger2.register_account(gov2, Money.zero(MONEY_SCALE))
    ledger2.register_account(c2, Money.from_whole(10000, MONEY_SCALE))
    ledger2.register_account(p2, Money.from_whole(10000, MONEY_SCALE))
    wh_reg2 = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh2 = wh_reg2.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "reopen_port", "reopen_port"))
    wh2.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
    wh2.initialize_cold_start("bricks", Quantity.from_whole(100, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))

    base2 = {"rice": Fraction(10, 1), "timber": Fraction(20, 1), "bricks": Fraction(30, 1)}
    model2 = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base2.items()})
    cfg2 = replace(
        cfg,
        wages_by_class={ResidentClass.POOR: Fraction(1, 1)},
    )
    city2 = SingleCitySimulation(
        city_id="reopen_port",
        config=cfg2,
        price_model=model2,
        tracked_goods=tuple(base2.keys()),
        specialty_goods=frozenset({"bricks"}),
        initial_populations={ResidentClass.POOR: 15},
        initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        housing_buildings=(HousingBuildingSpec("h2", c2, beds=100, location_score=100),),
        workshops=(
            WorkshopState(
                workshop_id="ws_reopen",
                owner_account=c2,
                warehouse_id=wh2.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=0,
                max_workers=15,
                is_mothballed=True,
                output_good_id="bricks",
                full_output_qty=Quantity.from_whole(15, QTY_SCALE),
                full_input_demands=(("timber", Quantity.from_whole(10, QTY_SCALE)),),
                last_mothballed_day=0,
            ),
        ),
        ledger=ledger2,
        warehouse_registry=wh_reg2,
        city_account=c2,
        gov_account=gov2,
        city_warehouse=wh2,
        housing_zone_quota=_quota(inner_cap=200, outer_cap=200, inner_used=100),
        construction_rules=_construction_rules(ce),
    )
    assert city2.market.daily_consumption.consumption_of("bricks") == Fraction(0)
    assert city2.market.current_band("bricks") is PriceBand.BAND_4_GLUT
    assert city2.market.current_price("bricks") == Fraction(6, 1)

    engine2 = CityExpansionEngine(
        config=ce,
        base_prices=base2,
        recipes_by_output={},
        good_tiers={"rice": 1, "timber": 1, "bricks": 1},
        stagger_seed=42,
    )
    # 建一艘載著 30 timber 的玩家補給船停泊（起初先把 30 timber 裝進船艙再把市庫維持 0）
    wh2.initialize_cold_start("timber", Quantity.from_whole(30, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
    nodes2 = (SeaNode("reopen_port", SeaNodeType.PORT),)
    chart2 = SeaChart(nodes=nodes2, lanes=())
    fleets2 = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    sup_spec = ShipTypeSpec(
        ship_type_id="barge",
        speed_cells_per_tick=Fraction(2, 1),
        cargo_capacity=Fraction(100, 1),
        crew_wage_per_day=Fraction(0, 1),
    )
    sup_fleet = fleets2.create_fleet(
        "sup_fleet",
        owner_account=p2,
        port_id="reopen_port",
        ships=(Ship("sup_ship", sup_spec),),
        sea_chart=chart2,
    )
    fleet_buy_from_market(
        fleet=sup_fleet,
        market=city2.market,
        round_index=0,
        current_tick=0,
        good_id="timber",
        quantity=Quantity.from_whole(30, QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1, 1),
    )
    assert city2.city_warehouse.quantity_of("timber").raw == 0
    world2 = MultiCityWorld(
        config=WorldSimulationConfig(
            money_scale=MONEY_SCALE,
            qty_scale=QTY_SCALE,
            ticks_per_day=24,
            port_min_stay_ticks=4,
            min_voyage_ticks=1,
            default_good_cargo_space=Fraction(1, 1),
        ),
        sea_chart=chart2,
        ledger=ledger2,
        cities={"reopen_port": city2},
        fleet_registry=fleets2,
        city_expansion_handler=engine2,
    )

    # 先過 6 天冷卻，因 timber=0（< 2 天滿編備料 20）且磚瓦在 4 級爆倉，保持封存；
    _advance_days(world2, 6)
    assert engine2.telemetry_snapshot().workshop_reopened_total == 0

    # 第 7 天雖由玩家船賣進 30 timber 備齊原料，但真實磚瓦仍在 4 級爆倉（100 / 1.875 = 53.3 天），依 v2 禁止盲目重啟防乒乓！
    world2.player_sell_from_fleet(
        fleet_id="sup_fleet",
        good_id="timber",
        quantity=Quantity.from_whole(30, QTY_SCALE),
    )
    _advance_days(world2, 1)
    assert engine2.telemetry_snapshot().workshop_reopened_total == 0

    # 第 8 天前玩家船採購清出 75 磚瓦，庫存降至 25（13.33 天 <= 15 天，回落 2 級平穩且真實毛利達標），第 8 天立即免費重啟！
    world2.player_buy_for_fleet(
        fleet_id="sup_fleet",
        good_id="bricks",
        quantity=Quantity.from_whole(75, QTY_SCALE),
    )
    _advance_days(world2, 1)
    tel_re = engine2.telemetry_snapshot()
    assert tel_re.workshop_reopened_total == 1
    assert tel_re.construction_cash_cost_raw == 0
    reopened_ws = city2.workshops[0]
    assert reopened_ws.is_mothballed is False
    assert reopened_ws.last_reopened_day == 8
    assert tel_re.ping_pong_events == 0


def test_real_world_20day_d1_dual_conservation_smoke() -> None:
    """真實世界 16 城套用 L3B D1 啟用跑 20 天：每日金錢誤差=0、重播誤差=0、含施工消耗全球貨物誤差=0、水手零流失。"""
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, trader_allow_negative_buy_override=False)
    world = built.world
    ledger = built.ledger

    initial_crews = world.fleet_registry.snapshot_ship_crews()
    total_crew_start = sum(initial_crews.values())
    assert total_crew_start == 414  # G36B: 21官船(21沙船)+12宿敵(12鳥船)

    ticks_per_day = bundle.rules.ticks_per_day
    for _ in range(20 * ticks_per_day):
        rep = world.advance_tick()
        if rep.daily_settlement is not None:
            ds = rep.daily_settlement
            assert ds.money_conservation.imbalance.raw == 0
            assert all(
                rec.imbalance.raw == 0
                for rec in ds.global_goods_conservation.records
            )

    replay = ledger.verify_conservation(full_replay=True)
    assert replay.imbalance.raw == 0
    cur_crews = world.fleet_registry.snapshot_ship_crews()
    tavern_recruited = world.tavern_manager.total_crew_recruited if world.tavern_manager is not None else 0
    combat_captured = world.naval_combat.total_crew_captured_joined if world.naval_combat is not None else 0
    combat_lost = world.naval_combat.total_crew_combat_lost if world.naval_combat is not None else 0
    assert sum(cur_crews.values()) == total_crew_start + tavern_recruited + combat_captured - combat_lost
    for fl in world.fleet_registry.list_fleets():
        for sh in fl.ships:
            cap = sh.ship_type.max_crew if sh.ship_type.max_crew > 0 else sh.ship_type.standard_crew
            assert 0 <= sh.effective_crew_count <= cap
    assert built.city_expansion_engine.telemetry_snapshot().enabled is True


def test_mothball_t1_exempt_from_severe_track_grace_isolation_and_extreme_glut_override() -> None:
    """驗證一級無原料工坊免疫嚴重軌、28 天保護期內不累積輕微虧損、外港缺貨護航及 >90 天極端爆倉強行止損。"""

    def _run_t1_glut(*, expose_shortage: bool) -> CityExpansionEngine:
        ce = _base_expansion_config(
            decision_interval_days=1,
            workshop_severe_post_start_grace_days=3,
            workshop_post_start_grace_days=28,
            loss_window_days=14,
            loss_days_trigger=10,
            severe_loss_days_trigger=10,
            mothball_extreme_glut_stock_days=Fraction(90, 1),
        )
        base_prices = {
            "rice": Fraction(10, 1),
            "timber": Fraction(20, 1),
            "bricks": Fraction(14, 1),
        }
        model = FiveBandPriceModel(
            {gid: _profile(int(px)) for gid, px in base_prices.items()}
        )
        cfg = _sim_cfg(
            per_capita_poor={"rice": Fraction(1, 2)},
            wages_by_class={ResidentClass.POOR: Fraction(5, 1)},
            migration_speed=Fraction(0, 1),
            upgrade_rate=Fraction(0, 1),
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))

        c_farm = AccountId(AccountType.CITY, "farm_port")
        c_ext = AccountId(AccountType.CITY, "ext_port")
        ledger.register_account(c_farm, Money.from_whole(100000, MONEY_SCALE))
        ledger.register_account(c_ext, Money.from_whole(100000, MONEY_SCALE))

        wh_reg_farm = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh_farm = wh_reg_farm.create_warehouse(
            WarehouseId(WarehouseOwnerType.CITY, "farm_port", "farm_port")
        )
        # cur_ref = max(15, 30 * 1.0 * 0.50) = 15/天；650 份 = 43.33 天（4 級地板價 2 元 -> 營收 60 vs 薪資 150 = -60% 虧損）
        wh_farm.initialize_cold_start(
            "rice", Quantity.from_whole(650, QTY_SCALE), Money.from_whole(10, MONEY_SCALE)
        )
        wh_reg_ext = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh_ext = wh_reg_ext.create_warehouse(
            WarehouseId(WarehouseOwnerType.CITY, "ext_port", "ext_port")
        )
        wh_ext.initialize_cold_start(
            "rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE)
        )

        ws_farm = WorkshopState(
            workshop_id="ws_farm_rice",
            owner_account=c_farm,
            warehouse_id=wh_farm.warehouse_id,
            worker_class=ResidentClass.POOR,
            active_workers=30,
            max_workers=30,
            is_mothballed=False,
            output_good_id="rice",
            full_output_qty=Quantity.from_whole(30, QTY_SCALE),
            full_input_demands=(),
            completed_day=0,
        )
        farm_city = SingleCitySimulation(
            city_id="farm_port",
            config=cfg,
            price_model=model,
            tracked_goods=("rice", "timber", "bricks"),
            specialty_goods=frozenset({"rice"}),
            initial_populations={ResidentClass.POOR: 30},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("h_f", c_farm, beds=100, location_score=100),),
            workshops=(ws_farm,),
            ledger=ledger,
            warehouse_registry=wh_reg_farm,
            city_account=c_farm,
            gov_account=gov,
            city_warehouse=wh_farm,
            housing_zone_quota=_quota(inner_cap=200, outer_cap=200, inner_used=100),
            construction_rules=_construction_rules(ce),
        )
        ext_city = SingleCitySimulation(
            city_id="ext_port",
            config=cfg,
            price_model=model,
            tracked_goods=("rice", "timber", "bricks"),
            specialty_goods=frozenset(),
            initial_populations={ResidentClass.POOR: 100},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("h_e", c_ext, beds=500, location_score=100),),
            workshops=(),
            ledger=ledger,
            warehouse_registry=wh_reg_ext,
            city_account=c_ext,
            gov_account=gov,
            city_warehouse=wh_ext,
            housing_zone_quota=_quota(inner_cap=500, outer_cap=500, inner_used=500),
            construction_rules=_construction_rules(ce),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={},
            good_tiers={"rice": 1, "timber": 1, "bricks": 1},
            stagger_seed=42,
            intel_provider=_CustomExternalIntelProvider(
                expose_external=expose_shortage, ext_rice_stock=10
            ),
        )
        world = _dummy_world(
            cities={"farm_port": farm_city, "ext_port": ext_city},
            ledger=ledger,
            engine=engine,
        )

        # 第 28 天雖已達 -60% 嚴重幅度且嚴重保護期只有 3 天，一級基礎工坊絕不走嚴重軌提前誤殺；
        # 且第 1..28 天保護期不累積輕微虧損，到第 37 天（僅 9 天輕微虧損 < 10）仍未封存
        _advance_days(world, 28)
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 0
        _advance_days(world, 9)
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 0
        _advance_days(world, 1)  # 第 38 天：滿 10 天輕微虧損＋14 天全 4 級 -> 溫和降 1 檔至 80%（上限與在職齊降為 24 人，6 人立即釋出）
        if not expose_shortage:
            assert (
                engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total
                == 1
            )
            assert engine.telemetry_snapshot().workshop_stopped_zero_total == 0
            ws_now = farm_city.workshops[0]
            assert ws_now.effective_capacity_ratio == Fraction(4, 5)
            assert ws_now.effective_max_workers == 24
            assert ws_now.active_workers == 24
            assert ws_now.last_throttled_day == 38
            assert ws_now.is_mothballed is False
            return engine

        # 有外港缺貨情報時，庫存 <= 90 天（第 38..46 天 81.3..89.3 天）仍獲外銷保護；
        # 第 47 天庫存達 1355（90.33 天 > 90 天極端爆倉閥）強制先降 1 檔（100% -> 80%）止血！
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 0
        _advance_days(world, 8)  # 第 46 天
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 0
        _advance_days(world, 1)  # 第 47 天
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 1
        ws_now2 = farm_city.workshops[0]
        assert ws_now2.effective_capacity_ratio == Fraction(4, 5)
        assert ws_now2.effective_max_workers == 24
        assert ws_now2.active_workers == 24
        assert ws_now2.last_throttled_day == 47
        assert ws_now2.is_mothballed is False
        return engine

    _run_t1_glut(expose_shortage=False)
    _run_t1_glut(expose_shortage=True)


def test_mothball_t2_processing_severe_track_in_band2_finished_good() -> None:
    """驗證二級加工廠於成品仍處 2 級平穩（非 4 級）且外港缺貨時，若原料＋薪資嚴重倒掛（<-30%），滿 14 天保護期即由嚴重軌直接封存。"""
    ce = _base_expansion_config(
        decision_interval_days=1,
        workshop_post_start_grace_days=28,
        workshop_severe_post_start_grace_days=14,
        loss_window_days=14,
        loss_days_trigger=10,
        severe_loss_days_trigger=10,
    )
    base_prices = {
        "rice": Fraction(10, 1),
        "hemp": Fraction(20, 1),
        "cloth": Fraction(14, 1),
        "timber": Fraction(20, 1),
        "bricks": Fraction(14, 1),
        "tools": Fraction(30, 1),
    }
    model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base_prices.items()})
    # 總人口 40 人日食 20 米與 15 布（正好抵銷布坊日產 15，讓布穩守 20 天 2 級平穩價 14 元）
    cfg = replace(
        _sim_cfg(
            per_capita_poor={"rice": Fraction(1, 2), "cloth": Fraction(3, 8)},
            wages_by_class={
                ResidentClass.POOR: Fraction(1, 1),
                ResidentClass.MIDDLE: Fraction(15, 1),
            },
            migration_speed=Fraction(0, 1),
            upgrade_rate=Fraction(0, 1),
        ),
    )
    ledger = Ledger(money_scale=MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    c_acct = AccountId(AccountType.CITY, "cloth_port")
    c_ext = AccountId(AccountType.CITY, "ext_port")
    ledger.register_account(gov, Money.zero(MONEY_SCALE))
    ledger.register_account(c_acct, Money.from_whole(100000, MONEY_SCALE))
    ledger.register_account(c_ext, Money.from_whole(100000, MONEY_SCALE))

    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "cloth_port", "cloth_port"))
    wh.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
    wh.initialize_cold_start("hemp", Quantity.from_whole(150, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
    wh.initialize_cold_start("cloth", Quantity.from_whole(300, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))

    wh_reg_ext = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_ext = wh_reg_ext.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "ext_port", "ext_port"))
    wh_ext.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))

    ws_hemp = WorkshopState(
        workshop_id="ws_hemp_base",
        owner_account=c_acct,
        warehouse_id=wh.warehouse_id,
        worker_class=ResidentClass.POOR,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="hemp",
        full_output_qty=Quantity.from_whole(10, QTY_SCALE),
        full_input_demands=(),
        completed_day=0,
    )
    ws_cloth = WorkshopState(
        workshop_id="ws_cloth_loss",
        owner_account=c_acct,
        warehouse_id=wh.warehouse_id,
        worker_class=ResidentClass.MIDDLE,
        active_workers=15,
        max_workers=15,
        is_mothballed=False,
        output_good_id="cloth",
        full_output_qty=Quantity.from_whole(15, QTY_SCALE),
        full_input_demands=(("hemp", Quantity.from_whole(10, QTY_SCALE)),),
        completed_day=0,
    )
    city = SingleCitySimulation(
        city_id="cloth_port",
        config=cfg,
        price_model=model,
        tracked_goods=tuple(base_prices.keys()),
        specialty_goods=frozenset({"cloth"}),
        initial_populations={
            ResidentClass.POOR: 10,
            ResidentClass.MIDDLE: 15,
            ResidentClass.RICH: 15,
        },
        initial_satisfactions={
            ResidentClass.POOR: Fraction(80, 1),
            ResidentClass.MIDDLE: Fraction(80, 1),
            ResidentClass.RICH: Fraction(80, 1),
        },
        housing_buildings=(HousingBuildingSpec("h_c", c_acct, beds=100, location_score=100),),
        workshops=(ws_hemp, ws_cloth),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=wh,
        housing_zone_quota=_quota(inner_cap=200, outer_cap=200, inner_used=100),
        construction_rules=_construction_rules(ce),
    )
    ext_city = SingleCitySimulation(
        city_id="ext_port",
        config=cfg,
        price_model=model,
        tracked_goods=tuple(base_prices.keys()),
        specialty_goods=frozenset(),
        initial_populations={ResidentClass.POOR: 40},
        initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        housing_buildings=(HousingBuildingSpec("h_e", c_ext, beds=100, location_score=100),),
        workshops=(),
        ledger=ledger,
        warehouse_registry=wh_reg_ext,
        city_account=c_ext,
        gov_account=gov,
        city_warehouse=wh_ext,
        housing_zone_quota=_quota(inner_cap=200, outer_cap=200, inner_used=100),
        construction_rules=_construction_rules(ce),
    )
    engine = CityExpansionEngine(
        config=ce,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers={g: (2 if g == "cloth" else 1) for g in base_prices},
        stagger_seed=42,
        intel_provider=_CustomExternalIntelProvider(expose_external=True, ext_rice_stock=10),
    )
    world = _dummy_world(
        cities={"cloth_port": city, "ext_port": ext_city},
        ledger=ledger,
        engine=engine,
    )

    # 第 13 天已累計 13 天嚴重失血（營收 210 vs 原料 200+薪資 225 = -50.6%），但尚未滿 14 天嚴重保護期 -> 不封存
    _advance_days(world, 13)
    assert city.market.current_band("cloth") is PriceBand.BAND_2_EQUILIBRIUM
    assert engine.telemetry_snapshot().by_city["cloth_port"].workshop_mothballed_total == 0

    # G33 軌道④保底 20% 火種防死鎖：第 14 天滿保護期且布仍在 2 級平穩（非 TRUE_GLUT、非連續 Band 4），最低降至 20% 不直接封存歸零
    _advance_days(world, 1)
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map["ws_cloth_loss"].is_mothballed is False
    assert ws_map["ws_cloth_loss"].capacity_ratio == ce.workshop_capacity_band_step
    assert ws_map["ws_cloth_loss"].last_throttled_day == 14
    assert ws_map["ws_hemp_base"].is_mothballed is False


def test_reopen_t1_emergency_7d_vs_t2_strict_28d_cooldown() -> None:
    """驗證 T1 0% 全停僅 0 級紅燈享 7 天緊急喚醒（1/2 級等常規冷卻），減產中 20% 群組遇 0/1 級享 7 天快補，而 T2 全停即使 0 級亦嚴守常規冷卻。"""

    def _run_probe(
        *,
        is_t2: bool,
        initial_out_stock: int,
        days: int,
        initial_ratio: Fraction = Fraction(0),
    ) -> tuple[int | None, Fraction]:
        ce = _base_expansion_config(
            decision_interval_days=1,
            workshop_reopen_cooldown_days=28,
            workshop_t1_emergency_reopen_cooldown_days=7,
            reopen_local_max_stock_days=Fraction(15, 1),
            reopen_export_max_stock_days=Fraction(22, 1),
        )
        base_prices = {
            "rice": Fraction(10, 1),
            "hemp": Fraction(20, 1),
            "cloth": Fraction(30, 1),
            "timber": Fraction(20, 1),
            "bricks": Fraction(14, 1),
        }
        model = FiveBandPriceModel(
            {gid: _profile(int(px)) for gid, px in base_prices.items()}
        )
        # 若測 T1 rice 讓居民不吃米，使市場完全由對稱 0.25/0.50 參考分母計算；測 T2 cloth 則照常吃米
        pc = {"timber": Fraction(1, 2)} if not is_t2 else {"rice": Fraction(1, 2)}
        cfg = _sim_cfg(
            per_capita_poor=pc,
            wages_by_class={
                ResidentClass.POOR: Fraction(1, 1),
                ResidentClass.MIDDLE: Fraction(1, 1),
            },
            migration_speed=Fraction(0, 1),
            upgrade_rate=Fraction(0, 1),
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        c_acct = AccountId(AccountType.CITY, "wake_port")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))
        ledger.register_account(c_acct, Money.from_whole(100000, MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "wake_port", "wake_port"))
        wh.initialize_cold_start("timber", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
        wh.initialize_cold_start("hemp", Quantity.from_whole(100, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))

        if not is_t2:
            wh.initialize_cold_start(
                "rice",
                Quantity.from_whole(initial_out_stock, QTY_SCALE),
                Money.from_whole(10, MONEY_SCALE),
            )
            ws = WorkshopState(
                workshop_id="ws_probe",
                owner_account=c_acct,
                warehouse_id=wh.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=0,
                max_workers=30,
                is_mothballed=(initial_ratio == 0),
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(30, QTY_SCALE),
                full_input_demands=(),
                last_mothballed_day=(0 if initial_ratio == 0 else None),
                capacity_ratio=initial_ratio,
                last_throttled_day=(0 if 0 < initial_ratio < 1 else None),
            )
            specs = frozenset({"rice"})
        else:
            wh.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
            wh.initialize_cold_start(
                "cloth",
                Quantity.from_whole(initial_out_stock, QTY_SCALE),
                Money.from_whole(30, MONEY_SCALE),
            )
            ws = WorkshopState(
                workshop_id="ws_probe",
                owner_account=c_acct,
                warehouse_id=wh.warehouse_id,
                worker_class=ResidentClass.MIDDLE,
                active_workers=0,
                max_workers=15,
                is_mothballed=(initial_ratio == 0),
                output_good_id="cloth",
                full_output_qty=Quantity.from_whole(15, QTY_SCALE),
                full_input_demands=(("hemp", Quantity.from_whole(10, QTY_SCALE)),),
                last_mothballed_day=(0 if initial_ratio == 0 else None),
                capacity_ratio=initial_ratio,
                last_throttled_day=(0 if 0 < initial_ratio < 1 else None),
            )
            specs = frozenset({"cloth"})

        city = SingleCitySimulation(
            city_id="wake_port",
            config=cfg,
            price_model=model,
            tracked_goods=tuple(base_prices.keys()),
            specialty_goods=specs,
            initial_populations={ResidentClass.POOR: 10},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("h_w", c_acct, beds=100, location_score=100),),
            workshops=(ws,),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
            housing_zone_quota=_quota(),
            construction_rules=_construction_rules(ce),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={},
            good_tiers={"rice": 1, "hemp": 1, "cloth": 2, "timber": 1, "bricks": 1},
            stagger_seed=42,
        )
        world = _dummy_world(cities={"wake_port": city}, ledger=ledger, engine=engine)
        _advance_days(world, days)
        return city.workshops[0].last_reopened_day, city.workshops[0].effective_capacity_ratio

    # 1a. 0% T1 在 0 級嚴重紅燈（5 / 3.75 = 1.33 天 <= 3 天）：第 6 天未喚醒，第 7 天緊急升檔至 20%
    assert _run_probe(is_t2=False, initial_out_stock=5, days=6) == (None, Fraction(0))
    assert _run_probe(is_t2=False, initial_out_stock=5, days=7) == (7, Fraction(1, 5))

    # 1b. 0% T1 僅 1 級偏缺（20 / 3.75 = 5.33 天）：嚴等 28 天；但運作中 20% 減產群組遇 1 級（約 5.7 天）於第 7 天快補升至 40%
    assert _run_probe(is_t2=False, initial_out_stock=20, days=27) == (None, Fraction(0))
    assert _run_probe(is_t2=False, initial_out_stock=20, days=28) == (28, Fraction(1, 5))
    assert _run_probe(is_t2=False, initial_out_stock=1, days=6, initial_ratio=Fraction(1, 5)) == (
        None,
        Fraction(1, 5),
    )
    assert _run_probe(is_t2=False, initial_out_stock=1, days=7, initial_ratio=Fraction(1, 5)) == (
        7,
        Fraction(2, 5),
    )

    # 2. 0% T1 在 2 級平穩（45 / 3.75 = 12.0 天）：不享 7 天特例，第 27 天仍關，第 28 天才重啟
    assert _run_probe(is_t2=False, initial_out_stock=45, days=27) == (None, Fraction(0))
    assert _run_probe(is_t2=False, initial_out_stock=45, days=28) == (28, Fraction(1, 5))

    # 3. 0% T2 即使成品在 0 級嚴重缺貨（1 / 1.875 = 0.53 天）且原料足，仍嚴等 28 天冷卻
    assert _run_probe(is_t2=True, initial_out_stock=1, days=27) == (None, Fraction(0))
    assert _run_probe(is_t2=True, initial_out_stock=1, days=28) == (28, Fraction(1, 5))


def test_housing_v2_five_gates_net_poor_vacancies_actual_floor_gathering_pause_and_weekly_cap() -> None:
    """驗證住宅 v2 五大門檻：淨外部貧民職缺扣除本城失業且不看中高階職缺、實際佔床 75% 下限、籌料暫停與每週限蓋 1 棟。"""

    def _run_housing_probe(
        *,
        beds: int,
        pop_poor: int,
        extra_bricks: int = 500,
        workshops: tuple[WorkshopState, ...] = (),
        pending_poor_workshop_vacancies: tuple[int, ...] = (),
        pre_start_gathering_city_house: bool = False,
    ) -> tuple[int, int]:
        ce = _base_expansion_config(
            decision_interval_days=1,
            housing_min_actual_occupancy_ratio=Fraction(75, 100),
            housing_lookahead_days=7,
            housing_max_new_per_review=1,
        )
        base_prices = {
            "rice": Fraction(10, 1),
            "timber": Fraction(20, 1),
            "bricks": Fraction(14, 1),
        }
        model = FiveBandPriceModel(
            {gid: _profile(int(px)) for gid, px in base_prices.items()}
        )
        base_cfg = _sim_cfg(migration_speed=Fraction(1, 1), upgrade_rate=Fraction(0, 1))
        cfg = replace(
            base_cfg,
            population_flow_config=replace(
                base_cfg.population_flow_config,
                unemployed_poor_migration_threshold=0,
            ),
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        c_acct = AccountId(AccountType.CITY, "gate_port")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))
        ledger.register_account(c_acct, Money.zero(MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "gate_port", "gate_port"))
        wh.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
        wh.initialize_cold_start("timber", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
        if extra_bricks > 0:
            wh.initialize_cold_start("bricks", Quantity.from_whole(extra_bricks, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))

        bound_ws = tuple(
            replace(w, owner_account=c_acct, warehouse_id=wh.warehouse_id)
            for w in workshops
        )
        city = SingleCitySimulation(
            city_id="gate_port",
            config=cfg,
            price_model=model,
            tracked_goods=("rice", "timber", "bricks"),
            specialty_goods=frozenset(),
            initial_populations={ResidentClass.POOR: pop_poor},
            initial_satisfactions={ResidentClass.POOR: Fraction(100, 1)},
            housing_buildings=(HousingBuildingSpec("h_g", c_acct, beds=beds, location_score=100),),
            workshops=bound_ws,
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
            housing_zone_quota=_quota(inner_cap=500, outer_cap=500, inner_used=beds),
            construction_rules=_construction_rules(ce),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={},
            good_tiers={"rice": 1, "timber": 1, "bricks": 1},
            stagger_seed=42,
        )
        world = _dummy_world(cities={"gate_port": city}, ledger=ledger, engine=engine)
        for pend_max in pending_poor_workshop_vacancies:
            w_proj = city.start_workshop_construction(
                owner_account=c_acct,
                owner_warehouse=wh,
                worker_class=ResidentClass.POOR,
                max_workers=pend_max,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(pend_max, QTY_SCALE),
                full_input_demands=(),
                required_materials={
                    "timber": Quantity.from_whole(1, QTY_SCALE),
                    "bricks": Quantity.from_whole(1, QTY_SCALE),
                },
                base_prices=base_prices,
                total_build_days=10,
                cash_cost=Money.zero(MONEY_SCALE),
                round_index=0,
            )
            assert w_proj.status is ConstructionStatus.BUILDING
        if pre_start_gathering_city_house:
            proj = city.start_housing_construction(
                owner_account=c_acct,
                owner_warehouse=wh,
                beds=40,
                required_materials={
                    "timber": Quantity.from_whole(8, QTY_SCALE),
                    "bricks": Quantity.from_whole(6, QTY_SCALE),
                },
                base_prices=base_prices,
                total_build_days=10,
                cash_cost=Money.zero(MONEY_SCALE),
                round_index=0,
            )
            assert proj.status is ConstructionStatus.GATHERING_MATERIALS

        _advance_days(world, 1)
        cm = city.construction_manager
        assert cm is not None
        return engine.telemetry_snapshot().housing_started_total, len(cm.list_projects())

    acct_placeholder = AccountId(AccountType.CITY, "gate_port")
    wh_placeholder = WarehouseId(WarehouseOwnerType.CITY, "gate_port", "gate_port")

    # 1a. 中產空職缺 15 不納入推算，且貧民在建職缺 20 全被本城 20 名失業貧民抵銷 -> 淨外部職缺 0 -> 80/100=80% 不蓋房
    started_1a, _ = _run_housing_probe(
        beds=100,
        pop_poor=80,
        workshops=(
            WorkshopState(
                workshop_id="ws_poor",
                owner_account=acct_placeholder,
                warehouse_id=wh_placeholder,
                worker_class=ResidentClass.POOR,
                active_workers=60,
                max_workers=60,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(60, QTY_SCALE),
            ),
            WorkshopState(
                workshop_id="ws_mid",
                owner_account=acct_placeholder,
                warehouse_id=wh_placeholder,
                worker_class=ResidentClass.MIDDLE,
                active_workers=0,
                max_workers=15,
                is_mothballed=False,
                output_good_id="timber",
                full_output_qty=Quantity.from_whole(15, QTY_SCALE),
            ),
        ),
        pending_poor_workshop_vacancies=(20,),
    )
    # 統一勞動力池：ws_mid 的 15 個中產職缺亦計入全城總職缺，加上 20 在建職缺 = 35，
    # 淨外部職缺 15 -> 預期 95/100 >= 85% -> 立項 1 棟民居
    assert started_1a == 1

    # 1b. 對照：在職滿編 80 且外掛 10 個在建貧民缺額（淨外部職缺 10）-> 預期 90/100 = 90% >= 85% -> 立項 1 棟
    started_1b, _ = _run_housing_probe(
        beds=100,
        pop_poor=80,
        workshops=(
            WorkshopState(
                workshop_id="ws_poor_full",
                owner_account=acct_placeholder,
                warehouse_id=wh_placeholder,
                worker_class=ResidentClass.POOR,
                active_workers=80,
                max_workers=80,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(80, QTY_SCALE),
            ),
        ),
        pending_poor_workshop_vacancies=(10,),
    )
    assert started_1b == 1

    # 2. 實際佔床率僅 70/100 = 70% < 75%（即使外部職缺 30 使預期達 100%）-> 遭實際佔床下限攔截
    started_2, _ = _run_housing_probe(
        beds=100,
        pop_poor=70,
        workshops=(
            WorkshopState(
                workshop_id="ws_poor_floor",
                owner_account=acct_placeholder,
                warehouse_id=wh_placeholder,
                worker_class=ResidentClass.POOR,
                active_workers=70,
                max_workers=70,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(70, QTY_SCALE),
            ),
        ),
        pending_poor_workshop_vacancies=(30,),
    )
    assert started_2 == 0

    # 3. 城內已有城市自建住宅卡於 GATHERING_MATERIALS 時，嚴禁繼續堆疊空殼
    started_3, total_proj_3 = _run_housing_probe(
        beds=100,
        pop_poor=95,
        extra_bricks=0,
        workshops=(
            WorkshopState(
                workshop_id="ws_poor_busy",
                owner_account=acct_placeholder,
                warehouse_id=wh_placeholder,
                worker_class=ResidentClass.POOR,
                active_workers=95,
                max_workers=95,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(95, QTY_SCALE),
            ),
        ),
        pre_start_gathering_city_house=True,
    )
    assert started_3 == 0
    assert total_proj_3 == 1

    # 4. 單次週檢即使人口 100 + 外部職缺 40（蓋 1 棟變 140 床仍 >= 85%），每城最多只蓋 1 棟標準住宅
    started_4, _ = _run_housing_probe(
        beds=100,
        pop_poor=100,
        workshops=(
            WorkshopState(
                workshop_id="ws_poor_cap",
                owner_account=acct_placeholder,
                warehouse_id=wh_placeholder,
                worker_class=ResidentClass.POOR,
                active_workers=100,
                max_workers=100,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(100, QTY_SCALE),
            ),
        ),
        pending_poor_workshop_vacancies=(40,),
    )
    assert started_4 == 1


def test_owner_good_20pct_banding_isolation_integer_steps_and_zero_floor() -> None:
    """驗證同業主×同貨 20% 同步階梯調產（可一路降至 0%）、T1/T2/T3 整數編制精確、與玩家同貨 100% 完全隔離。"""
    # 1. 驗證 T1=30 / T2=15 / T3=10 在 100%→80%→60%→40%→20%→0% 六檔均為精確整數
    c_dummy = AccountId(AccountType.CITY, "c")
    w_dummy = WarehouseId(WarehouseOwnerType.CITY, "c", "c")
    expected_caps = {
        30: [30, 24, 18, 12, 6, 0],
        15: [15, 12, 9, 6, 3, 0],
        10: [10, 8, 6, 4, 2, 0],
    }
    ratios = [Fraction(k, 5) for k in range(5, -1, -1)]
    for max_w, exp_list in expected_caps.items():
        base_ws = WorkshopState(
            workshop_id=f"ws_{max_w}",
            owner_account=c_dummy,
            warehouse_id=w_dummy,
            worker_class=ResidentClass.POOR,
            active_workers=max_w,
            max_workers=max_w,
            is_mothballed=False,
            output_good_id="rice",
            full_output_qty=Quantity.from_whole(max_w, QTY_SCALE),
        )
        got = [base_ws.with_capacity_ratio(r, day=1).effective_max_workers for r in ratios]
        assert got == exp_list

    # 2. 實跑城市連虧 20% 逐步降檔（100%→80%→60%→40%→20%→0%），同步調控城市 2 座米坊並立即釋放多餘人力，玩家 1 座米坊絲毫不受影響
    ce = _base_expansion_config(
        decision_interval_days=1,
        workshop_post_start_grace_days=1,
        workshop_severe_post_start_grace_days=99,
        workshop_mothball_cooldown_days=2,
        loss_window_days=4,
        loss_days_trigger=4,
        severe_loss_days_trigger=4,
        workshop_expansion_cooldown_days=999,
    )
    base_prices = {"rice": Fraction(10, 1), "timber": Fraction(20, 1), "bricks": Fraction(14, 1)}
    model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base_prices.items()})
    cfg = _sim_cfg(
        per_capita_poor={"rice": Fraction(1, 4)},
        wages_by_class={ResidentClass.POOR: Fraction(5, 1)},
        migration_speed=Fraction(0, 1),
        upgrade_rate=Fraction(0, 1),
    )
    ledger = Ledger(money_scale=MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    c_acct = AccountId(AccountType.CITY, "glut_port")
    p_acct = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(gov, Money.zero(MONEY_SCALE))
    ledger.register_account(c_acct, Money.from_whole(100000, MONEY_SCALE))
    ledger.register_account(p_acct, Money.from_whole(100000, MONEY_SCALE))
    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    c_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "glut_port", "glut_port"))
    p_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, "glut_port", "player_1"))
    # Band 4 爆倉（800 份），4 級地板價 2 元 vs 薪資 5 元 -> 穩定虧損
    c_wh.initialize_cold_start("rice", Quantity.from_whole(800, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))

    ws_city_1 = WorkshopState(
        workshop_id="ws_c_1",
        owner_account=c_acct,
        warehouse_id=c_wh.warehouse_id,
        worker_class=ResidentClass.POOR,
        active_workers=30,
        max_workers=30,
        is_mothballed=False,
        output_good_id="rice",
        full_output_qty=Quantity.from_whole(30, QTY_SCALE),
        completed_day=0,
    )
    ws_city_2 = WorkshopState(
        workshop_id="ws_c_2",
        owner_account=c_acct,
        warehouse_id=c_wh.warehouse_id,
        worker_class=ResidentClass.POOR,
        active_workers=30,
        max_workers=30,
        is_mothballed=False,
        output_good_id="rice",
        full_output_qty=Quantity.from_whole(30, QTY_SCALE),
        completed_day=0,
    )
    ws_player = WorkshopState(
        workshop_id="ws_p_1",
        owner_account=p_acct,
        warehouse_id=p_wh.warehouse_id,
        worker_class=ResidentClass.POOR,
        active_workers=30,
        max_workers=30,
        is_mothballed=False,
        output_good_id="rice",
        full_output_qty=Quantity.from_whole(30, QTY_SCALE),
        completed_day=0,
    )
    city = SingleCitySimulation(
        city_id="glut_port",
        config=cfg,
        price_model=model,
        tracked_goods=("rice", "timber", "bricks"),
        specialty_goods=frozenset({"rice"}),
        initial_populations={ResidentClass.POOR: 90},
        initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        housing_buildings=(HousingBuildingSpec("h_g", c_acct, beds=200, location_score=100),),
        workshops=(ws_city_1, ws_city_2, ws_player),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=c_wh,
        housing_zone_quota=_quota(inner_cap=400, outer_cap=400, inner_used=200),
        construction_rules=_construction_rules(ce),
    )
    engine = CityExpansionEngine(
        config=ce,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers={"rice": 1, "timber": 1, "bricks": 1},
        stagger_seed=42,
    )
    world = _dummy_world(cities={"glut_port": city}, ledger=ledger, engine=engine)

    # 每次降檔需過至少 4 天虧損累積＋4 天 4 級視窗，逐步看城市 2 廠同步走過 80% -> 60% -> 40% -> 20% -> 0%
    seen_ratios: list[Fraction] = []
    for _ in range(35):
        _advance_days(world, 1)
        ws_now = {w.workshop_id: w for w in city.workshops}
        # 玩家同貨米坊永遠保持 100% (30/30)，絲毫不受城市調產影響
        assert ws_now["ws_p_1"].effective_capacity_ratio == Fraction(1)
        assert ws_now["ws_p_1"].active_workers == 30
        assert ws_now["ws_c_1"].effective_capacity_ratio == ws_now["ws_c_2"].effective_capacity_ratio
        cur_c_ratio = ws_now["ws_c_1"].effective_capacity_ratio
        if not seen_ratios or seen_ratios[-1] != cur_c_ratio:
            seen_ratios.append(cur_c_ratio)

    assert seen_ratios == [Fraction(1), Fraction(4, 5), Fraction(3, 5), Fraction(2, 5), Fraction(1, 5), Fraction(0)]
    tel = engine.telemetry_snapshot()
    assert tel.workshop_mothballed_total == 5
    assert tel.workshop_stopped_zero_total == 1
    ws_final = {w.workshop_id: w for w in city.workshops}
    assert ws_final["ws_c_1"].is_mothballed is True
    assert ws_final["ws_c_2"].is_mothballed is True
    assert ws_final["ws_c_1"].active_workers == 0
    assert ws_final["ws_p_1"].effective_capacity_ratio == Fraction(1)


def test_severe_track_evaluates_base_price_and_isolates_band4_finished_good_glut() -> None:
    """驗證嚴重失血軌依基準價評估：成品 4 級地板價爆倉不誤觸發嚴重直降 0%；真原料飆漲使基準價毛利 <-30% 才於 14 天直落 0%。"""
    base_prices = {
        "rice": Fraction(10, 1),
        "wine": Fraction(20, 1),
        "timber": Fraction(20, 1),
        "bricks": Fraction(14, 1),
    }

    def _run_wine_case(
        *, rice_stock_whole: int, rice_unit_cost: int, wine_stock_whole: int, days: int
    ) -> tuple[bool, int, int]:
        ce = _base_expansion_config(
            decision_interval_days=1,
            workshop_post_start_grace_days=56,
            workshop_severe_post_start_grace_days=14,
            loss_window_days=14,
            loss_days_trigger=10,
            severe_loss_days_trigger=10,
        )
        # rice 在庫存極缺時可急漲至天花板價 50（5 倍基準），足以把 15*20=300 基準價營收打成負超過 30%
        wine_prof = _profile(20)
        rice_prof = GoodPriceProfile(
            base_price=Fraction(10, 1),
            price_floor=Fraction(2, 1),
            price_ceiling=Fraction(50, 1),
            elasticity=Fraction(1, 2),
            band0_width_days=Fraction(3, 1),
            band1_width_days=Fraction(7, 1),
            band2_base_width_days=Fraction(10, 1),
            specialty_band2_multiplier=Fraction(2, 1),
            band2_half_swing_ratio=Fraction(5, 100),
            band1_swing_ratio=Fraction(25, 100),
        )
        model = FiveBandPriceModel(
            {
                "rice": rice_prof,
                "wine": wine_prof,
                "timber": _profile(20),
                "bricks": _profile(14),
            }
        )
        cfg = _sim_cfg(
            per_capita_poor={"rice": Fraction(1, 4)},
            wages_by_class={ResidentClass.MIDDLE: Fraction(2, 1)},
            migration_speed=Fraction(0, 1),
            upgrade_rate=Fraction(0, 1),
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        c_acct = AccountId(AccountType.CITY, "wine_port")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))
        ledger.register_account(c_acct, Money.from_whole(100000, MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "wine_port", "wine_port"))
        wh.initialize_cold_start("rice", Quantity.from_whole(rice_stock_whole, QTY_SCALE), Money.from_whole(rice_unit_cost, MONEY_SCALE))
        wh.initialize_cold_start("wine", Quantity.from_whole(wine_stock_whole, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))

        ws_wine = WorkshopState(
            workshop_id="ws_wine",
            owner_account=c_acct,
            warehouse_id=wh.warehouse_id,
            worker_class=ResidentClass.MIDDLE,
            active_workers=15,
            max_workers=15,
            is_mothballed=False,
            output_good_id="wine",
            full_output_qty=Quantity.from_whole(15, QTY_SCALE),
            full_input_demands=(("rice", Quantity.from_whole(10, QTY_SCALE)),),
            completed_day=0,
        )
        city = SingleCitySimulation(
            city_id="wine_port",
            config=cfg,
            price_model=model,
            tracked_goods=tuple(base_prices.keys()),
            specialty_goods=frozenset({"wine"}),
            initial_populations={ResidentClass.POOR: 20, ResidentClass.MIDDLE: 15},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1), ResidentClass.MIDDLE: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("h_w", c_acct, beds=100, location_score=100),),
            workshops=(ws_wine,),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
            housing_zone_quota=_quota(),
            construction_rules=_construction_rules(ce),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={},
            good_tiers={"rice": 1, "wine": 2, "timber": 1, "bricks": 1},
            stagger_seed=42,
        )
        world = _dummy_world(cities={"wine_port": city}, ledger=ledger, engine=engine)
        _advance_days(world, days)
        tel = engine.telemetry_snapshot()
        return city.workshops[0].is_mothballed, tel.workshop_mothballed_total, tel.workshop_stopped_zero_total

    # 1. 酒跌至 4 級地板價 4 元（實價虧損 -53%），但米 10 元時基準價毛利 +130% >= -30%，
    #    前 20 天（56 天保護期內）絕不誤走嚴重失血軌直殺
    mb1, step1, zero1 = _run_wine_case(
        rice_stock_whole=1000, rice_unit_cost=10, wine_stock_whole=1000, days=20
    )
    assert mb1 is False
    assert step1 == 0
    assert zero1 == 0

    # 2. 對照：高帳面成本 50 元/米（10*50 + 30 = 530 vs 基準價產出 300 -> -43.4% < -30%）且每天維持高成本時，滿 14 天嚴重失血直落 0%
    mb2, step2, zero2 = _run_wine_case(
        rice_stock_whole=300, rice_unit_cost=50, wine_stock_whole=1000, days=14
    )
    assert mb2 is True
    assert step2 == 1
    assert zero2 == 1


def test_master_merchant_profit_gate_and_all_upstream_band0_brake() -> None:
    """驗證大商賈 B-1 擴建雙剎車：(1) 既有群組近視窗虧損不盲目擴建；(2) 上游已知產地全亮 0 級斷供時暫緩蓋加工廠（除非本地料已寬裕）。"""
    base_prices = {
        "rice": Fraction(10, 1),
        "hemp": Fraction(12, 1),
        "cloth": Fraction(25, 1),
        "timber": Fraction(20, 1),
        "bricks": Fraction(14, 1),
        "tools": Fraction(30, 1),
    }
    model = FiveBandPriceModel({gid: _profile(int(px)) for gid, px in base_prices.items()})

    # === Part A: 既有廠近視窗淨虧損閘門 ===
    def _run_profit_gate(*, poor_wage: int) -> int:
        ce = _base_expansion_config(
            decision_interval_days=1,
            workshop_expansion_cooldown_days=0,
            workshop_hot_expansion_cooldown_days=0,
            workshop_post_start_grace_days=99,
            workshop_severe_post_start_grace_days=99,
        )
        cfg = _sim_cfg(
            per_capita_poor={"rice": Fraction(1, 5)},
            wages_by_class={ResidentClass.POOR: Fraction(poor_wage, 1)},
            migration_speed=Fraction(0, 1),
            upgrade_rate=Fraction(0, 1),
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        c_acct = AccountId(AccountType.CITY, "p_gate")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))
        ledger.register_account(c_acct, Money.from_whole(100000, MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "p_gate", "p_gate"))
        wh.initialize_cold_start("rice", Quantity.from_whole(300, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
        wh.initialize_cold_start("timber", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
        wh.initialize_cold_start("bricks", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
        ws = WorkshopState(
            workshop_id="ws_r1",
            owner_account=c_acct,
            warehouse_id=wh.warehouse_id,
            worker_class=ResidentClass.POOR,
            active_workers=30,
            max_workers=30,
            is_mothballed=False,
            output_good_id="rice",
            full_output_qty=Quantity.from_whole(30, QTY_SCALE),
            completed_day=0,
        )
        city = SingleCitySimulation(
            city_id="p_gate",
            config=cfg,
            price_model=model,
            tracked_goods=("rice", "timber", "bricks"),
            specialty_goods=frozenset({"rice"}),
            initial_populations={ResidentClass.POOR: 300},  # 日食 60 >> 日產 30 -> 很快跌進 0/1 級缺貨
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("h1", c_acct, beds=500, location_score=100),),
            workshops=(ws,),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
            housing_zone_quota=_quota(inner_cap=1000, outer_cap=1000, inner_used=500),
            construction_rules=_construction_rules(ce),
        )
        bp = WorkshopRecipeBlueprint(
            output_good_id="rice",
            tier=1,
            worker_class=ResidentClass.POOR,
            max_workers=30,
            full_output_qty=Quantity.from_whole(30, QTY_SCALE),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={"rice": bp},
            good_tiers={"rice": 1, "timber": 1, "bricks": 1},
            stagger_seed=42,
        )
        world = _dummy_world(cities={"p_gate": city}, ledger=ledger, engine=engine)
        _advance_days(world, 6)
        return engine.telemetry_snapshot().workshop_started_total

    # 薪資 100 元/人（營收僅 ~750 vs 薪資 3000 連日虧損）-> 賠錢生意絕不加蓋（但本地緊缺下仍可先測試攔截）
    assert _run_profit_gate(poor_wage=100) == 0
    # 薪資 1 元/人（大賺）-> 同樣 6 天立刻加蓋
    assert _run_profit_gate(poor_wage=1) == 1

    # === Part B: 已知上游產地全數 BAND_0_CRITICAL 時，T2 加工廠踩煞車（除非本地原料已達 Band 3/4 寬裕） ===
    def _run_upstream_brake(*, local_hemp_stock: int) -> int:
        ce = _base_expansion_config(
            decision_interval_days=1,
            workshop_expansion_cooldown_days=0,
            workshop_hot_expansion_cooldown_days=0,
            startup_zero_to_one_warmup_days=0,
        )
        base_cfg = _sim_cfg(
            per_capita_poor={"rice": Fraction(1, 2), "cloth": Fraction(1, 2)},
            wages_by_class={ResidentClass.POOR: Fraction(1, 1), ResidentClass.MIDDLE: Fraction(2, 1)},
            migration_speed=Fraction(0, 1),
            upgrade_rate=Fraction(0, 1),
        )
        cfg = replace(
            base_cfg,
            population_flow_config=replace(
                base_cfg.population_flow_config,
                daily_unemployed_demote_ratio=Fraction(0, 1),
            ),
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        c_cloth = AccountId(AccountType.CITY, "cloth_port")
        c_hemp = AccountId(AccountType.CITY, "hemp_origin")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))
        ledger.register_account(c_cloth, Money.from_whole(100000, MONEY_SCALE))
        ledger.register_account(c_hemp, Money.from_whole(100000, MONEY_SCALE))
        wh_reg_c = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh_c = wh_reg_c.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "cloth_port", "cloth_port"))
        wh_c.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
        wh_c.initialize_cold_start("hemp", Quantity.from_whole(local_hemp_stock, QTY_SCALE), Money.from_whole(12, MONEY_SCALE))
        # cloth_port 40 人日耗 cloth 20，開局 160 份於第 1/2 天穩居 Band 1 缺貨（local_tight_ok=True）
        wh_c.initialize_cold_start("cloth", Quantity.from_whole(160, QTY_SCALE), Money.from_whole(25, MONEY_SCALE))
        wh_c.initialize_cold_start("timber", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
        wh_c.initialize_cold_start("bricks", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
        wh_c.initialize_cold_start("tools", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(30, MONEY_SCALE))

        wh_reg_h = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh_h = wh_reg_h.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "hemp_origin", "hemp_origin"))
        wh_h.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
        wh_h.initialize_cold_start("cloth", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(25, MONEY_SCALE))
        # hemp_origin（唯一已知麻產地）麻庫存只有 1 份且停產待命，維持 BAND_0_CRITICAL
        wh_h.initialize_cold_start("hemp", Quantity.from_whole(1, QTY_SCALE), Money.from_whole(12, MONEY_SCALE))
        ws_h = WorkshopState(
            workshop_id="ws_h",
            owner_account=c_hemp,
            warehouse_id=wh_h.warehouse_id,
            worker_class=ResidentClass.POOR,
            active_workers=0,
            max_workers=30,
            is_mothballed=True,
            output_good_id="hemp",
            full_output_qty=Quantity.from_whole(30, QTY_SCALE),
            completed_day=0,
        )

        # cloth_port 有 20 名失業中產，另設停產空廠穩定產生 10/天 hemp 價格分母而不耗料亦不搶中產人力
        city_c = SingleCitySimulation(
            city_id="cloth_port",
            config=cfg,
            price_model=model,
            tracked_goods=tuple(base_prices.keys()),
            specialty_goods=frozenset({"cloth"}),
            initial_populations={ResidentClass.POOR: 20, ResidentClass.MIDDLE: 20},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1), ResidentClass.MIDDLE: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("hc", c_cloth, beds=200, location_score=100),),
            workshops=(
                WorkshopState(
                    workshop_id="ws_hemp_ref_only",
                    owner_account=c_cloth,
                    warehouse_id=wh_c.warehouse_id,
                    worker_class=ResidentClass.MIDDLE,
                    active_workers=0,
                    max_workers=15,
                    is_mothballed=True,
                    output_good_id="tools",
                    full_output_qty=Quantity.from_whole(15, QTY_SCALE),
                    full_input_demands=(("hemp", Quantity.from_whole(40, QTY_SCALE)),),
                ),
            ),
            ledger=ledger,
            warehouse_registry=wh_reg_c,
            city_account=c_cloth,
            gov_account=gov,
            city_warehouse=wh_c,
            housing_zone_quota=_quota(inner_cap=400, outer_cap=400, inner_used=200),
            construction_rules=_construction_rules(ce),
        )
        city_h = SingleCitySimulation(
            city_id="hemp_origin",
            config=cfg,
            price_model=model,
            tracked_goods=tuple(base_prices.keys()),
            specialty_goods=frozenset({"hemp"}),
            initial_populations={ResidentClass.POOR: 30},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("hh", c_hemp, beds=100, location_score=100),),
            workshops=(ws_h,),
            ledger=ledger,
            warehouse_registry=wh_reg_h,
            city_account=c_hemp,
            gov_account=gov,
            city_warehouse=wh_h,
            housing_zone_quota=_quota(),
            construction_rules=_construction_rules(ce),
        )
        bp_cloth = WorkshopRecipeBlueprint(
            output_good_id="cloth",
            tier=2,
            worker_class=ResidentClass.MIDDLE,
            max_workers=15,
            full_output_qty=Quantity.from_whole(30, QTY_SCALE),
            full_input_demands=(("hemp", Quantity.from_whole(15, QTY_SCALE)),),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={"cloth": bp_cloth},
            good_tiers={g: (2 if g == "cloth" else 1) for g in base_prices},
            stagger_seed=42,
            intel_provider=_CustomExternalIntelProvider(expose_external=True, ext_rice_stock=10),
        )
        world = _dummy_world(
            cities={"cloth_port": city_c, "hemp_origin": city_h},
            ledger=ledger,
            engine=engine,
        )
        _advance_days(world, 2)
        return engine.telemetry_snapshot().by_city["cloth_port"].workshop_started_total

    # 本城麻庫存 200 (20 天 Band 2 平穩)，但已知唯一上游產地 hemp_origin 亮 Band 0 -> 踩煞車不蓋布坊
    assert _run_upstream_brake(local_hemp_stock=200) == 0
    # 本城麻庫存達 350 (35 天 Band 3 寬裕)，自給綽綽有餘 -> 解除上游限制照樣核准立項
    assert _run_upstream_brake(local_hemp_stock=350) == 1


def test_unlimited_housing_per_review_converges_cleanly_and_rejects_negative() -> None:
    """驗證 housing_max_new_per_review=0 不限單週棟數時：料足一次補滿至 <85% 自然停止；缺料進入籌料即刻停手；負值拋錯。"""
    import pytest

    with pytest.raises(ValueError, match="housing_max_new_per_review"):
        _base_expansion_config(housing_max_new_per_review=-1)

    def _run_once(*, timber_stock: int, bricks_stock: int) -> int:
        ce = _base_expansion_config(
            decision_interval_days=1,
            housing_max_new_per_review=0,
            housing_min_actual_occupancy_ratio=Fraction(75, 100),
        )
        cfg = _sim_cfg(
            per_capita_poor={"rice": Fraction(1, 10)},
            migration_speed=Fraction(0, 1),
            upgrade_rate=Fraction(0, 1),
        )
        base_prices = {
            "rice": Fraction(10, 1),
            "timber": Fraction(20, 1),
            "bricks": Fraction(14, 1),
        }
        model = FiveBandPriceModel(
            {"rice": _profile(10), "timber": _profile(20), "bricks": _profile(14)}
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        c_acct = AccountId(AccountType.CITY, "p_unlim")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))
        ledger.register_account(c_acct, Money.from_whole(100000, MONEY_SCALE))
        wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
        wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "p_unlim", "p_unlim"))
        wh.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
        wh.initialize_cold_start("timber", Quantity.from_whole(timber_stock, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
        wh.initialize_cold_start("bricks", Quantity.from_whole(bricks_stock, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
        city = SingleCitySimulation(
            city_id="p_unlim",
            config=cfg,
            price_model=model,
            tracked_goods=("rice", "timber", "bricks"),
            specialty_goods=frozenset(),
            initial_populations={ResidentClass.POOR: 200},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
            housing_buildings=(HousingBuildingSpec("h0", c_acct, beds=100, location_score=100),),
            workshops=(),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=wh,
            housing_zone_quota=_quota(inner_cap=400, outer_cap=400, inner_used=100),
            construction_rules=_construction_rules(ce),
        )
        engine = CityExpansionEngine(
            config=ce,
            base_prices=base_prices,
            recipes_by_output={},
            good_tiers={"rice": 1, "timber": 1, "bricks": 1},
            stagger_seed=42,
        )
        world = _dummy_world(cities={"p_unlim": city}, ledger=ledger, engine=engine)
        _advance_days(world, 1)
        assert ledger.verify_conservation().imbalance.raw == 0
        return engine.telemetry_snapshot().housing_started_total

    # 200 人 / 100 床，料足一次立項 4 棟 (+160 床 -> 260 床，200/260 = 0.769 < 0.85) 即自然停止
    assert _run_once(timber_stock=500, bricks_stock=500) == 4
    # 建材不足（第 1 棟即進入 GATHERING_MATERIALS）-> 立刻停於 1 棟，絕不連開空殼
    assert _run_once(timber_stock=2, bricks_stock=2) == 1


def test_city_wallet_gate_with_safety_reserve_limits_housing_expansion() -> None:
    """驗證 L3B-v7 城市錢包閘門＋安全預備金（20,000）：動工扣完現金費後不可跌破安全預備金，且零守恆誤差。"""
    # 每棟住宅建材基準值 = 8*20 + 6*14 = 244，現金費倍率 2.0 -> 單棟現金費 = 488 元
    # 開局給 20,800 元（預備金 20,000 元 -> 僅夠蓋 1 棟扣 488 元，蓋第 2 棟會跌破 20,000 故自動停手）
    ce = _base_expansion_config(
        decision_interval_days=1,
        city_wallet_gate_enabled=True,
        city_wallet_safety_reserve=Fraction(20000, 1),
        housing_max_new_per_review=7,
        housing_min_actual_occupancy_ratio=Fraction(75, 100),
    )
    cfg = _sim_cfg(
        per_capita_poor={"rice": Fraction(1, 10)},
        migration_speed=Fraction(0, 1),
        upgrade_rate=Fraction(0, 1),
    )
    base_prices = {
        "rice": Fraction(10, 1),
        "timber": Fraction(20, 1),
        "bricks": Fraction(14, 1),
    }
    model = FiveBandPriceModel(
        {"rice": _profile(10), "timber": _profile(20), "bricks": _profile(14)}
    )
    ledger = Ledger(money_scale=MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    c_acct = AccountId(AccountType.CITY, "p_gate")
    ledger.register_account(gov, Money.zero(MONEY_SCALE))
    ledger.register_account(c_acct, Money.from_whole(20800, MONEY_SCALE))
    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, "p_gate", "p_gate"))
    wh.initialize_cold_start("rice", Quantity.from_whole(5000, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
    wh.initialize_cold_start("timber", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
    wh.initialize_cold_start("bricks", Quantity.from_whole(500, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
    city = SingleCitySimulation(
        city_id="p_gate",
        config=cfg,
        price_model=model,
        tracked_goods=("rice", "timber", "bricks"),
        specialty_goods=frozenset(),
        initial_populations={ResidentClass.POOR: 200},
        initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        housing_buildings=(HousingBuildingSpec("h0", c_acct, beds=100, location_score=100),),
        workshops=(),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=wh,
        housing_zone_quota=_quota(inner_cap=400, outer_cap=400, inner_used=100),
        construction_rules=_construction_rules(ce),
    )
    engine = CityExpansionEngine(
        config=ce,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers={"rice": 1, "timber": 1, "bricks": 1},
        stagger_seed=42,
    )
    world = _dummy_world(cities={"p_gate": city}, ledger=ledger, engine=engine)
    _advance_days(world, 1)

    # 雖 200 人/100 床缺 4 棟，但因 20,000 安全預備金閘門，當日僅立項 1 棟且餘額保持 >= 20,000
    assert engine.telemetry_snapshot().housing_started_total == 1
    assert ledger.balance_of(c_acct) >= Money.from_whole(20000, MONEY_SCALE)
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(MONEY_SCALE)


def test_phase_profiling_zero_game_impact_and_records_all_core_buckets() -> None:
    """開啟全系統效能剖析不可改變任何遊戲結果，並須完整紀錄每小時與每日結算核心環節耗時。"""
    bundle = load_world_data(DATA_DIR)
    built_base = build_world_from_data(bundle, seed_override=42)
    built_prof = build_world_from_data(bundle, seed_override=42)
    built_prof.world.enable_phase_profiling()

    tpd = bundle.rules.ticks_per_day
    for _ in range(3 * tpd):
        built_base.world.advance_tick()
        built_prof.world.advance_tick()

    for acct in built_base.ledger.list_accounts():
        assert built_base.ledger.balance_of(acct) == built_prof.ledger.balance_of(acct)
    for cid in built_base.world.list_city_ids():
        assert (
            built_base.world.get_city(cid).populations
            == built_prof.world.get_city(cid).populations
        )

    snap = built_prof.world.phase_timings_snapshot()
    expected_keys = {
        "tick_voyage",
        "tick_port_scan_overhead",
        "tick_trader_arrival_sell",
        "tick_trader_intel_fetch",
        "tick_trader_route_eval_buy",
        "day_city_lock_and_housing",
        "day_city_settlement",
        "day_city_pop_and_labor",
        "day_city_construction_finish",
        "day_d1_city_expansion",
        "day_city_step10_pricing",
        "day_city_step10_ledger_verify",
        "day_world_crew_wages",
        "day_world_fleet_expansion",
        "day_world_conservation",
    }
    assert expected_keys.issubset(set(snap.keys()))
    assert all(val >= 0.0 for val in snap.values())
    assert sum(snap.values()) > 0.0


def test_active_daily_production_cache_invalidates_and_matches_recompute() -> None:
    """驗證城市工坊日產能快取唯讀性、全部變更路徑皆會即時失效，且 20 天實盤與逐座重算 100% 一致。"""

    def _recompute(sim: SingleCitySimulation) -> dict[str, Fraction]:
        expected: dict[str, Fraction] = {}
        for ws in sim.workshops:
            if ws.is_mothballed or ws.active_workers <= 0 or ws.max_workers <= 0:
                continue
            ws_out = ws.full_output_qty.to_fraction() * Fraction(
                ws.active_workers, ws.max_workers
            )
            if ws_out > 0:
                expected[ws.output_good_id] = (
                    expected.get(ws.output_good_id, Fraction(0)) + ws_out
                )
        return expected

    ce = _base_expansion_config()
    cfg = _sim_cfg()
    model = FiveBandPriceModel(
        {
            "rice": _profile(10),
            "timber": _profile(10),
            "bricks": _profile(14),
        }
    )
    ledger = Ledger(money_scale=MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    c_acct = AccountId(AccountType.CITY, "cache_city")
    ledger.register_account(gov, Money.zero(MONEY_SCALE))
    ledger.register_account(c_acct, Money.from_whole(100000, MONEY_SCALE))
    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh = wh_reg.create_warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "cache_city", "cache_city")
    )
    wh.initialize_cold_start(
        "rice", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(10, MONEY_SCALE)
    )
    wh.initialize_cold_start(
        "timber", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(10, MONEY_SCALE)
    )
    wh.initialize_cold_start(
        "bricks", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(14, MONEY_SCALE)
    )
    city = SingleCitySimulation(
        city_id="cache_city",
        config=cfg,
        price_model=model,
        tracked_goods=("rice", "timber", "bricks"),
        specialty_goods=frozenset({"rice", "timber"}),
        initial_populations={ResidentClass.POOR: 60},
        initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        housing_buildings=(
            HousingBuildingSpec("h0", c_acct, beds=100, location_score=100),
        ),
        workshops=(
            WorkshopState(
                workshop_id="ws_rice_1",
                owner_account=c_acct,
                warehouse_id=wh.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=10,
                max_workers=30,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(6, QTY_SCALE),
            ),
            WorkshopState(
                workshop_id="ws_rice_2",
                owner_account=c_acct,
                warehouse_id=wh.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=30,
                max_workers=30,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(6, QTY_SCALE),
            ),
            WorkshopState(
                workshop_id="ws_timber",
                owner_account=c_acct,
                warehouse_id=wh.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=15,
                max_workers=30,
                is_mothballed=False,
                output_good_id="timber",
                full_output_qty=Quantity.from_whole(10, QTY_SCALE),
            ),
        ),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=c_acct,
        gov_account=gov,
        city_warehouse=wh,
        housing_zone_quota=_quota(inner_cap=200, outer_cap=200, inner_used=100),
        construction_rules=_construction_rules(ce),
    )

    prod_0 = city.active_daily_production_by_good
    assert isinstance(prod_0, MappingProxyType)
    assert getattr(prod_0, "__setitem__", None) is None
    assert city.active_daily_production_by_good is prod_0
    assert dict(prod_0) == _recompute(city)
    assert prod_0["rice"] == Fraction(8, 1)
    assert prod_0["timber"] == Fraction(5, 1)

    city.set_owner_good_capacity_ratio(
        owner_account=c_acct,
        good_id="rice",
        capacity_ratio=Fraction(1, 2),
        day=1,
    )
    prod_throttled = city.active_daily_production_by_good
    assert prod_throttled is not prod_0
    assert dict(prod_throttled) == _recompute(city)
    assert prod_throttled["rice"] == Fraction(5, 1)

    city.mothball_workshop("ws_timber", day=1)
    assert dict(city.active_daily_production_by_good) == _recompute(city)
    assert "timber" not in city.active_daily_production_by_good

    city.reopen_workshop("ws_timber", day=2)
    assert dict(city.active_daily_production_by_good) == _recompute(city)

    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    tpd = bundle.rules.ticks_per_day
    for day_idx in range(1, 21):
        for _ in range(tpd):
            world.advance_tick()
            for cid in world.list_city_ids():
                sim = world.get_city(cid)
                cached = sim.active_daily_production_by_good
                assert sim.active_daily_production_by_good is cached
                assert dict(cached) == _recompute(sim)
        assert built.ledger.verify_conservation(
            round_index=day_idx
        ).imbalance == Money.zero(bundle.rules.money_scale)


def test_city_lord_cash_distress_bypasses_glut_gate_to_stop_loss() -> None:
    """驗證當 CITY_LORD 現金跌破安全警戒線時，長期虧損工坊豁免 TRUE_GLUT 門檻觸發減產止血。"""
    from collections import deque
    from silver_sim.city_expansion import _DailyGroupLossPoint
    from silver_sim.merchant_advisor import ExternalGoodView
    from silver_sim.ledger import ExpenseNature, MARS_POOL_ACCOUNT, MoneyFlowCategory, TransferSpec

    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    ce = built.city_expansion_engine
    assert ce is not None
    m_scale = bundle.rules.money_scale

    city = world.get_city("aceh")
    lord = city.city_lord_account
    # 將城主現金壓至低於 20,000 安全警戒線
    bal_raw = built.ledger.balance_of(lord).raw
    reserve_raw = int(ce.config.city_wallet_safety_reserve) * m_scale
    drain_raw = bal_raw - (reserve_raw - 1000 * m_scale)
    if drain_raw > 0:
        built.ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.CONSTRUCTION_COST,
                from_account=lord,
                to_account=MARS_POOL_ACCOUNT,
                amount=Money(raw=drain_raw, scale=m_scale),
                nature=ExpenseNature.PASSIVE,
            ),
        )
    assert built.ledger.balance_of(lord).raw < reserve_raw

    # 構造連續虧損紀錄（未達 14 天 bypass 門檻，但已達 mild_trigger=10 天且市場非 BAND_4_GLUT）
    target_gid = "rice"
    dq = ce._group_loss_history.setdefault("aceh", {}).setdefault(target_gid, deque())
    dq.clear()
    for d in range(1, ce.config.loss_days_trigger + 1):
        dq.append(
            _DailyGroupLossPoint(
                day_index=60 + d,
                actual_profit=Fraction(-10, 1),
                is_mild_loss=True,
                is_severe_loss=False,
            )
        )
    ext_views = {
        gid: ExternalGoodView(
            has_consumer_intel=True,
            consumer_ports=1,
            consumer_shortage_ports=1,
            consumer_shortage_ratio=Fraction(1, 1),
            consumer_weighted_avg_price=Fraction(20, 1),
            consumer_is_shortage=True,
            has_producer_intel=False,
            producer_ports=0,
            producer_glut_ports=0,
            producer_glut_ratio=Fraction(0, 1),
            producer_is_glutted=False,
            producer_all_band0_critical=False,
        )
        for gid in city.tracked_goods
    }
    before_ratio = max(ws.effective_capacity_ratio for ws in city.workshops if ws.is_city_owned and ws.output_good_id == target_gid)
    ce._run_step9_1_capacity_step_down(city=city, day_index=70, ext_views=ext_views)
    after_ratio = max(ws.effective_capacity_ratio for ws in city.workshops if ws.is_city_owned and ws.output_good_id == target_gid)
    assert after_ratio < before_ratio







