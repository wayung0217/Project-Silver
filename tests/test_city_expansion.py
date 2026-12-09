"""測試 L3B D1 城市動態擴建、三圈住宅選址、雙軌早鳥工坊、工坊封存與免費重啟系統。"""

from __future__ import annotations

from dataclasses import replace
from fractions import Fraction
from pathlib import Path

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
    housing_min_actual_occupancy_ratio: Fraction = Fraction(75, 100),
    housing_lookahead_days: int = 7,
    housing_max_new_per_review: int = 1,
    workshop_expansion_cooldown_days: int = 28,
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
) -> CityExpansionConfig:
    return CityExpansionConfig(
        enabled=enabled,
        decision_interval_days=decision_interval_days,
        city_wallet_gate_enabled=city_wallet_gate_enabled,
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
        workshop_expansion_cooldown_days=workshop_expansion_cooldown_days,
        existing_workshop_min_occupancy_ratio=Fraction(80, 100),
        signal_window_days=14,
        high_price_ratio_of_base=Fraction(105, 100),
        local_shortage_band_day_ratio=Fraction(50, 100),
        local_tight_stock_days=Fraction(15, 1),
        export_local_max_stock_days=Fraction(22, 1),
        external_shortage_port_ratio=Fraction(25, 100),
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
    """驗證工坊雙軌早鳥擴建：外港缺貨＋本城未囤貨可觸發軌道二（無外部情報時安全跳過）；嚴格遵守冷卻、在職率與安全毛利。"""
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
        *, expose_external: bool, initial_completed_day: int, cooldown_days: int
    ) -> tuple[int, int]:
        ce = _base_expansion_config(
            decision_interval_days=1,
            workshop_expansion_cooldown_days=cooldown_days,
        )
        ledger = Ledger(money_scale=MONEY_SCALE)
        gov = AccountId(AccountType.GOV, "gov")
        ledger.register_account(gov, Money.zero(MONEY_SCALE))

        def _make_city(
            cid: str, rice_stock: int, spec: frozenset[str], pop: int, ws_workers: int
        ) -> SingleCitySimulation:
            c_acct = AccountId(AccountType.CITY, cid)
            ledger.register_account(c_acct, Money.zero(MONEY_SCALE))
            wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
            wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, cid, cid))
            wh.initialize_cold_start("rice", Quantity.from_whole(rice_stock, QTY_SCALE), Money.from_whole(10, MONEY_SCALE))
            wh.initialize_cold_start("timber", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(20, MONEY_SCALE))
            wh.initialize_cold_start("bricks", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(14, MONEY_SCALE))
            workshops = (
                (
                    WorkshopState(
                        workshop_id=f"ws_{cid}_rice",
                        owner_account=c_acct,
                        warehouse_id=wh.warehouse_id,
                        worker_class=ResidentClass.POOR,
                        active_workers=ws_workers,
                        max_workers=30,
                        is_mothballed=False,
                        output_good_id="rice",
                        full_output_qty=Quantity.from_whole(30, QTY_SCALE),
                        completed_day=initial_completed_day,
                    ),
                )
                if ws_workers > 0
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

        # prod_port：本地消耗 150*0.2 = 30，產出 30（淨變動 0/天）-> 庫存 570 穩居 19.0 天（Band 2 正中心偏穩、不觸發 Track 1），另有失業貧民 120 人；
        # 若有外部情報見 ext_port 缺貨，透過 Track 2 即早蓋米坊（19 天 <= 22 天未囤貨）
        prod_city = _make_city("prod_port", 570, frozenset({"rice"}), pop=150, ws_workers=30)
        ext_city = _make_city("ext_port", 700, frozenset(), pop=100, ws_workers=0)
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
        world = _dummy_world(
            cities={"prod_port": prod_city, "ext_port": ext_city},
            ledger=ledger,
            engine=engine,
        )
        _advance_days(world, 30)
        tel = engine.telemetry_snapshot()
        return (
            tel.by_city["prod_port"].workshop_started_total,
            tel.by_city["ext_port"].workshop_started_total,
        )

    # 有外部情報＋已滿 28 天冷卻：ext_port 缺貨透過 Track 2 使 prod_port 立項擴建 1 座米坊（ext_port 無 rice 特產不蓋）
    p_yes, e_yes = _run_scenario(
        expose_external=True, initial_completed_day=0, cooldown_days=28
    )
    assert p_yes == 1
    assert e_yes == 0

    # 無外部情報（例如未來 F2 孤立港）且本地維持於 Band 2 平穩時：Track 2 安全跳過不誤蓋
    p_no, _ = _run_scenario(
        expose_external=False, initial_completed_day=0, cooldown_days=28
    )
    assert p_no == 0

    # 雖有外部情報但距上一座完成仍未滿冷卻期時，受冷卻期阻擋不得重覆開蓋
    p_cd, _ = _run_scenario(
        expose_external=True, initial_completed_day=0, cooldown_days=40
    )
    assert p_cd == 0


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
        workshop_id="ws_bricks_idle",
        owner_account=c_acct,
        warehouse_id=wh.warehouse_id,
        worker_class=ResidentClass.MIDDLE,
        active_workers=0,
        max_workers=15,
        is_mothballed=False,
        output_good_id="bricks",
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

    # 跑 12 天（> 5d 保護期＋10 天虧損）：應封存 ws_bricks_active，且 0 人空廠 ws_bricks_idle 絕不誤封
    _advance_days(world, 12)
    tel_mid = engine.telemetry_snapshot()
    assert tel_mid.workshop_mothballed_total == 1
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map["ws_bricks_active"].is_mothballed is True
    assert ws_map["ws_bricks_active"].active_workers == 0
    assert ws_map["ws_bricks_idle"].is_mothballed is False
    # 兩棟無員工工坊皆依 0.25 權重計入原料需求：(10 + 10)*0.25 = 5
    assert city.market.daily_consumption.consumption_of("timber") == Fraction(5, 1)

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
    assert total_crew_start == 396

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
    assert world.fleet_registry.snapshot_ship_crews() == initial_crews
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
        _advance_days(world, 1)  # 第 38 天：滿 10 天輕微虧損＋14 天全 4 級
        if not expose_shortage:
            assert (
                engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total
                == 1
            )
            assert farm_city.workshops[0].last_mothballed_day == 38
            return engine

        # 有外港缺貨情報時，庫存 <= 90 天（第 38..46 天 81.3..89.3 天）仍獲外銷保護；
        # 第 47 天庫存達 1355（90.33 天 > 90 天極端爆倉閥）照樣強制停損封存！
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 0
        _advance_days(world, 8)  # 第 46 天
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 0
        _advance_days(world, 1)  # 第 47 天
        assert engine.telemetry_snapshot().by_city["farm_port"].workshop_mothballed_total == 1
        assert farm_city.workshops[0].last_mothballed_day == 47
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

    # 第 14 天滿保護期，即使布仍在 2 級平穩且外港沒布，嚴重軌直接封存 ws_cloth_loss（麻坊獲利不封存）
    _advance_days(world, 1)
    ws_map = {w.workshop_id: w for w in city.workshops}
    assert ws_map["ws_cloth_loss"].is_mothballed is True
    assert ws_map["ws_cloth_loss"].last_mothballed_day == 14
    assert ws_map["ws_hemp_base"].is_mothballed is False


def test_reopen_t1_emergency_7d_vs_t2_strict_28d_cooldown() -> None:
    """驗證 T1 在 0/1 級缺貨享 7 天緊急喚醒（2 級仍等 28 天），而 T2 即使 0 級缺貨也嚴守 28 天冷卻。"""

    def _run_probe(*, is_t2: bool, initial_out_stock: int, days: int) -> int | None:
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
        # 若測 T1 rice 讓居民不吃米，使市場完全由對稱 0.25 參考分母凍結庫存天數；測 T2 cloth 則照常吃米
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
                is_mothballed=True,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(30, QTY_SCALE),
                full_input_demands=(),
                last_mothballed_day=0,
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
                is_mothballed=True,
                output_good_id="cloth",
                full_output_qty=Quantity.from_whole(15, QTY_SCALE),
                full_input_demands=(("hemp", Quantity.from_whole(10, QTY_SCALE)),),
                last_mothballed_day=0,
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
        return city.workshops[0].last_reopened_day

    # 1. T1 在 1 級偏缺（20 / 3.75 = 5.33 天）：第 6 天未重啟，第 7 天緊急喚醒
    assert _run_probe(is_t2=False, initial_out_stock=20, days=6) is None
    assert _run_probe(is_t2=False, initial_out_stock=20, days=7) == 7

    # 2. T1 在 2 級平穩（45 / 3.75 = 12.0 天）：不享 7 天特例，第 27 天仍關，第 28 天才重啟
    assert _run_probe(is_t2=False, initial_out_stock=45, days=27) is None
    assert _run_probe(is_t2=False, initial_out_stock=45, days=28) == 28

    # 3. T2 即使成品在 0 級嚴重缺貨（1 / 1.875 = 0.53 天）且原料足，仍嚴等 28 天冷卻
    assert _run_probe(is_t2=True, initial_out_stock=1, days=27) is None
    assert _run_probe(is_t2=True, initial_out_stock=1, days=28) == 28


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
    assert started_1a == 0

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

