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
    workshop_expansion_cooldown_days: int = 28,
    workshop_post_start_grace_days: int = 21,
    workshop_mothball_cooldown_days: int = 21,
    workshop_reopen_cooldown_days: int = 14,
    loss_window_days: int = 14,
    loss_days_trigger: int = 10,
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
        housing_lookahead_days=14,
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
        workshop_mothball_cooldown_days=workshop_mothball_cooldown_days,
        loss_window_days=loss_window_days,
        loss_days_trigger=loss_days_trigger,
        severe_loss_margin_threshold=Fraction(-20, 100),
        severe_loss_day_share_threshold=Fraction(50, 100),
        workshop_reopen_cooldown_days=workshop_reopen_cooldown_days,
        reopen_min_input_buffer_days=Fraction(2, 1),
        reopen_local_max_stock_days=Fraction(20, 1),
        reopen_export_max_stock_days=Fraction(25, 1),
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

    # Day 1 即是單城唯一相位日 -> 同週立即爆發開蓋多棟住宅直到滿足 (200 + 40_player + 3*40 = 360; 300/360 = 0.833 < 0.85)
    _advance_days(world, 1)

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

    # (B) 純工業品（daily_consumption["bricks"] == 0）靠假設參考規模脫離地板死鎖並免費重啟（0 元 0 材料 0 工期）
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
        cargo_capacity=Fraction(50, 1),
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

    # 先過 6 天冷卻，因 timber=0（< 2 天滿編備料 20），仍保持封存；第 7 天由玩家船賣進 30 timber 後立即免費重啟！
    _advance_days(world2, 6)
    assert engine2.telemetry_snapshot().workshop_reopened_total == 0

    world2.player_sell_from_fleet(
        fleet_id="sup_fleet",
        good_id="timber",
        quantity=Quantity.from_whole(30, QTY_SCALE),
    )
    _advance_days(world2, 1)
    tel_re = engine2.telemetry_snapshot()
    assert tel_re.workshop_reopened_total == 1
    assert tel_re.construction_cash_cost_raw == 0
    reopened_ws = city2.workshops[0]
    assert reopened_ws.is_mothballed is False
    assert reopened_ws.last_reopened_day == 7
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
