"""測試三圈住宅地段配額、兩階段建造、安全底倉隔離、工坊封存／重啟與多城全球貨物＋金錢雙重守恆。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.construction import (
    ConstructionManager,
    ConstructionRulesConfig,
    ConstructionStatus,
    HousingZoneQuota,
    HousingZoneRing,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetRegistry,
    Ship,
    ShipTypeSpec,
    fleet_sell_to_market,
)
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    InsufficientFundsError,
    Ledger,
    MoneyFlowCategory,
)
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000
TEST_TICKS_PER_DAY = 24
TEST_TAX_RATE = Fraction(2, 100)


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
        band1_swing_ratio=Fraction(45, 100),
    )


def _base_prices() -> dict[str, Fraction]:
    return {
        "rice": Fraction(10, 1),
        "timber": Fraction(10, 1),
        "bricks": Fraction(14, 1),
        "tools": Fraction(38, 1),
    }


def _default_sim_config(
    *,
    migration_speed: Fraction = Fraction(0, 1),
    inactive_weight: Fraction = Fraction(25, 100),
) -> CitySimulationConfig:
    return CitySimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        trade_tax_rate=TEST_TAX_RATE,
        inactive_city_workshop_weight=inactive_weight,
        per_capita_consumption={
            ResidentClass.POOR: {
                "rice": Fraction(1, 10),
                "timber": Fraction(1, 100),
                "bricks": Fraction(2, 100),
            },
            ResidentClass.MIDDLE: {
                "rice": Fraction(1, 10),
                "timber": Fraction(1, 100),
                "bricks": Fraction(2, 100),
            },
        },
        necessity_shortage_penalties={
            ResidentClass.POOR: {"rice": Fraction(15, 1)},
            ResidentClass.MIDDLE: {"rice": Fraction(15, 1)},
        },
        consumer_good_bonuses={},
        wages_by_class={
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(2, 1),
            ResidentClass.ELITE: Fraction(4, 1),
        },
        rents_by_class={
            ResidentClass.POOR: Fraction(1, 2),
            ResidentClass.MIDDLE: Fraction(1, 1),
            ResidentClass.ELITE: Fraction(2, 1),
            ResidentClass.RICH: Fraction(4, 1),
        },
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction(100, 1),
            base_cap=Fraction(80, 1),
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
            daily_upgrade_rate_cap=Fraction(0, 1),
            daily_unemployed_demote_ratio=Fraction(0, 1),
            migration_speed_per_point=migration_speed,
            unemployed_poor_migration_threshold=10,
            leave_speed_per_point=Fraction(0, 1),
            rich_demote_speed_per_point=Fraction(0, 1),
            poor_floor_vacancy_ratio=Fraction(50, 100),
        ),
    )


def _setup_single_city(
    *,
    city_wallet_gate_enabled: bool = False,
    city_wallet_safety_reserve: Fraction = Fraction(0, 1),
    city_initial_money: int = 0,
    player_initial_money: int = 5000,
    inner_cap: int = 100,
    inner_used: int = 60,
    outer_cap: int = 80,
    outer_used: int = 40,
    poor_pop: int = 50,
    middle_pop: int = 10,
    init_timber: int = 100,
    init_bricks: int = 100,
    init_tools: int = 20,
    init_rice: int = 500,
    workshops: tuple[WorkshopState, ...] | None = None,
    migration_speed: Fraction = Fraction(0, 1),
) -> tuple[SingleCitySimulation, Ledger, AccountId, AccountId, AccountId]:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "port_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(city_acct, Money.from_whole(city_initial_money, TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(
        player_acct, Money.from_whole(player_initial_money, TEST_MONEY_SCALE)
    )

    wh_reg = WarehouseRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a")
    city_wh = wh_reg.create_warehouse(city_wid)
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "port_a", "player_1")
    wh_reg.create_warehouse(player_wid)

    base = _base_prices()
    for gid, whole_amt in (
        ("rice", init_rice),
        ("timber", init_timber),
        ("bricks", init_bricks),
        ("tools", init_tools),
    ):
        if whole_amt > 0:
            city_wh.initialize_cold_start(
                gid,
                Quantity.from_whole(whole_amt, TEST_QTY_SCALE),
                Money.from_whole(int(base[gid]), TEST_MONEY_SCALE),
            )

    model = FiveBandPriceModel({gid: _profile(int(p)) for gid, p in base.items()})
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=inner_cap,
        city_outer_bed_capacity=outer_cap,
        initial_inner_used_beds=inner_used,
        initial_outer_used_beds=outer_used,
    )
    rules = ConstructionRulesConfig(
        city_safety_reserve_days=Fraction(5, 1),
        buy_order_price_multiplier=Fraction(115, 100),
        player_safety_reserve_days=Fraction(0, 1),
        city_wallet_gate_enabled=city_wallet_gate_enabled,
        city_wallet_safety_reserve=city_wallet_safety_reserve,
    )
    default_ws = (
        (
            WorkshopState(
                workshop_id="ws_timber_01",
                owner_account=city_acct,
                warehouse_id=city_wid,
                worker_class=ResidentClass.POOR,
                active_workers=30,
                max_workers=30,
                is_mothballed=False,
                output_good_id="timber",
                full_output_qty=Quantity.from_whole(3, TEST_QTY_SCALE),
                full_input_demands=(),
            ),
        )
        if workshops is None
        else workshops
    )
    houses = (
        HousingBuildingSpec("h_inner_01", city_acct, inner_used, 100),
        HousingBuildingSpec("h_outer_01", city_acct, outer_used, 60),
    )

    sim = SingleCitySimulation(
        city_id="port_a",
        config=_default_sim_config(migration_speed=migration_speed),
        price_model=model,
        tracked_goods=tuple(sorted(base.keys())),
        specialty_goods=frozenset({"rice", "timber", "bricks"}),
        initial_populations={
            ResidentClass.POOR: poor_pop,
            ResidentClass.MIDDLE: middle_pop,
        },
        initial_satisfactions={
            ResidentClass.POOR: Fraction(70, 1),
            ResidentClass.MIDDLE: Fraction(70, 1),
        },
        housing_buildings=houses,
        workshops=default_ws,
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        housing_zone_quota=quota,
        construction_rules=rules,
    )
    return sim, ledger, city_acct, gov_acct, player_acct


def test_housing_three_rings_suburb_workshops_and_wall_score_upgrade() -> None:
    sim, ledger, city_acct, _, player_acct = _setup_single_city(
        inner_cap=100,
        inner_used=60,   # 內圈剩 40 床
        outer_cap=80,
        outer_used=40,   # 中圈剩 40 床
        poor_pop=100,
        middle_pop=20,
    )
    city_wh = sim.city_warehouse
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "port_a", "player_1")
    player_wh = sim.warehouse_registry.get_warehouse(player_wid)
    player_wh.deposit(
        "timber", Quantity.from_whole(30, TEST_QTY_SCALE), Fraction(10, 1)
    )
    player_wh.deposit(
        "bricks", Quantity.from_whole(30, TEST_QTY_SCALE), Fraction(14, 1)
    )

    base = _base_prices()
    mats_house = {
        "timber": Quantity.from_whole(5, TEST_QTY_SCALE),
        "bricks": Quantity.from_whole(5, TEST_QTY_SCALE),
    }

    # 先立項一棟郊區工坊：不扣減任何城內住宅地段額度
    assert sim.housing_zone_quota is not None
    assert sim.housing_zone_quota.remaining_beds(HousingZoneRing.INNER_CORE) == 40
    p_ws = sim.start_workshop_construction(
        owner_account=city_acct,
        owner_warehouse=city_wh,
        worker_class=ResidentClass.MIDDLE,
        max_workers=15,
        output_good_id="bricks",
        full_output_qty=Quantity.from_whole(3, TEST_QTY_SCALE),
        full_input_demands=(),
        required_materials={
            "timber": Quantity.from_whole(5, TEST_QTY_SCALE),
            "bricks": Quantity.from_whole(5, TEST_QTY_SCALE),
            "tools": Quantity.from_whole(2, TEST_QTY_SCALE),
        },
        base_prices=base,
        total_build_days=1,
        cash_cost=Money.from_whole(20, TEST_MONEY_SCALE),
    )
    assert p_ws.workshop_spec is not None
    assert sim.housing_zone_quota.remaining_beds(HousingZoneRing.INNER_CORE) == 40
    assert sim.housing_zone_quota.remaining_beds(HousingZoneRing.CITY_OUTER) == 40

    # 住宅 1（城市）：填滿內圈剩餘 40 床 → score=100
    p_h1 = sim.start_housing_construction(
        owner_account=city_acct,
        owner_warehouse=city_wh,
        beds=40,
        required_materials=mats_house,
        base_prices=base,
        total_build_days=1,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
        building_id="h_city_ring1",
    )
    assert p_h1.housing_spec is not None
    assert p_h1.housing_spec.zone_ring is HousingZoneRing.INNER_CORE
    assert p_h1.housing_spec.location_score == 100
    assert sim.housing_zone_quota.remaining_beds(HousingZoneRing.INNER_CORE) == 0

    # 住宅 2（玩家共用同一套三圈配額）：內圈已滿 → 落中圈 → score=60
    p_h2 = sim.start_housing_construction(
        owner_account=player_acct,
        owner_warehouse=player_wh,
        beds=40,
        required_materials=mats_house,
        base_prices=base,
        total_build_days=1,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
        building_id="h_player_ring2",
    )
    assert p_h2.housing_spec is not None
    assert p_h2.housing_spec.zone_ring is HousingZoneRing.CITY_OUTER
    assert p_h2.housing_spec.location_score == 60
    assert sim.housing_zone_quota.remaining_beds(HousingZoneRing.CITY_OUTER) == 0

    # 住宅 3（玩家）：內圈中圈皆滿 → 落郊區外圈 → score=40（無限可建）
    p_h3 = sim.start_housing_construction(
        owner_account=player_acct,
        owner_warehouse=player_wh,
        beds=40,
        required_materials=mats_house,
        base_prices=base,
        total_build_days=1,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
        building_id="h_player_ring3",
    )
    assert p_h3.housing_spec is not None
    assert p_h3.housing_spec.zone_ring is HousingZoneRing.SUBURB
    assert p_h3.housing_spec.location_score == 40

    # 推進 1 天全部完工落成
    rep1 = sim.advance_day()
    assert set(rep1.completed_project_ids) == {
        p_ws.project_id,
        p_h1.project_id,
        p_h2.project_id,
        p_h3.project_id,
    }
    assert sim.total_beds == 60 + 40 + 40 + 40 + 40  # 原 100 + 新增 3 棟共 120 = 220

    # 當日共住 120 人（中產 20 + 貧民 100）：初始僅有原 h_inner_01(60床, score=100) 與 h_outer_01(40床, score=60)
    # 待新增住宅落成後隔天進駐；先把郊區玩家屋 h_player_ring3 升格至 80 分（模擬日後擴城牆）
    # 排位順序應為：100(h_city_ring1=40, h_inner_01=60) → 80(h_player_ring3=40) → 60(h_outer_01=40, h_player_ring2=40)
    # 共 120 人住滿：h_city_ring1(40) + h_inner_01(60) 全給城市(=100人)，剩下 20 人全部住進升格後的玩家屋 h_player_ring3！
    sim.update_housing_location_scores({"h_player_ring3": 80})
    rep2 = sim.advance_day()
    rent_map = dict(rep2.settlement.rent_payments)
    # 升格前若為 40 分則僅剩 0 人住進郊區（會全被 60 分的 h_outer_01 與 h_player_ring2 吃掉）；
    # 升格為 80 分後，20 名貧民住進 h_player_ring3，玩家實拿 20 * 0.5 = 10 元租金
    assert rent_map[player_acct] == Money.from_whole(10, TEST_MONEY_SCALE)
    assert ledger.verify_conservation(round_index=2, full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_construction_cash_gate_safety_reserve_and_market_isolation() -> None:
    # 1. city_wallet_gate_enabled=False 允許負現金城市照樣立項；True 則擋下且零狀態改動
    sim_ungated, ledger_u, city_acct, _, player_acct = _setup_single_city(
        city_wallet_gate_enabled=False,
        city_initial_money=0,
        player_initial_money=5,
        poor_pop=50,
        middle_pop=0,
        init_timber=10,
        init_bricks=10,
    )
    # 日消耗：50 人 * timber(0.01) = 0.5/天 → 5 天安全底倉 ceil(2.5) = 2.5 單位
    #         50 人 * bricks(0.02) = 1.0/天 → 5 天安全底倉 ceil(5.0) = 5.0 單位
    before_daily_cons = sim_ungated.market.daily_consumption.as_dict()
    before_ref = sim_ungated.market.pricing_reference_rate.as_dict()

    # 需求 12 timber, 15 bricks：
    # 城市倉庫現有 10 timber（保留 2.5 底倉 → 現領 7.5，缺口 4.5 掛單）、10 bricks（保留 5.0 → 現領 5.0，缺口 10.0 掛單）
    proj = sim_ungated.start_housing_construction(
        owner_account=city_acct,
        owner_warehouse=sim_ungated.city_warehouse,
        beds=40,
        required_materials={
            "timber": Quantity.from_whole(12, TEST_QTY_SCALE),
            "bricks": Quantity.from_whole(15, TEST_QTY_SCALE),
        },
        base_prices=_base_prices(),
        total_build_days=3,
        cash_cost=Money.from_whole(25, TEST_MONEY_SCALE),
    )
    assert ledger_u.balance_of(city_acct) == Money.from_whole(-25, TEST_MONEY_SCALE)
    assert ledger_u.balance_of(MARS_POOL_ACCOUNT) == Money.from_whole(25, TEST_MONEY_SCALE)
    assert sim_ungated.city_warehouse.quantity_of("timber") == Quantity(
        raw=2500, scale=TEST_QTY_SCALE
    )
    assert sim_ungated.city_warehouse.quantity_of("bricks") == Quantity.from_whole(
        5, TEST_QTY_SCALE
    )
    assert proj.status is ConstructionStatus.GATHERING_MATERIALS
    assert proj.shortfall_of("timber", TEST_QTY_SCALE) == Quantity(
        raw=4500, scale=TEST_QTY_SCALE
    )
    assert proj.shortfall_of("bricks", TEST_QTY_SCALE) == Quantity.from_whole(
        10, TEST_QTY_SCALE
    )

    # 市場 daily_consumption 與 pricing_reference_rate 完全不受工地需求污染
    assert sim_ungated.market.daily_consumption.as_dict() == before_daily_cons
    assert sim_ungated.market.pricing_reference_rate.as_dict() == before_ref

    # 檢查無取消／退款方法（§8.2 絕不中途取消）
    assert not hasattr(ConstructionManager, "cancel_project")

    # 玩家主動立項現金不足必被拒絕，且零配額／零倉庫／零收購單變動
    player_wh = sim_ungated.warehouse_registry.get_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "port_a", "player_1")
    )
    player_wh.deposit("timber", Quantity.from_whole(10, TEST_QTY_SCALE), Fraction(10, 1))
    assert sim_ungated.housing_zone_quota is not None
    inner_rem_before = sim_ungated.housing_zone_quota.remaining_beds(HousingZoneRing.INNER_CORE)
    orders_before = len(sim_ungated.buy_order_book.list_active_orders())
    with pytest.raises(InsufficientFundsError):
        sim_ungated.start_housing_construction(
            owner_account=player_acct,
            owner_warehouse=player_wh,
            beds=40,
            required_materials={"timber": Quantity.from_whole(2, TEST_QTY_SCALE)},
            base_prices=_base_prices(),
            total_build_days=2,
            cash_cost=Money.from_whole(20, TEST_MONEY_SCALE),
        )
    assert (
        sim_ungated.housing_zone_quota.remaining_beds(HousingZoneRing.INNER_CORE)
        == inner_rem_before
    )
    assert player_wh.quantity_of("timber") == Quantity.from_whole(10, TEST_QTY_SCALE)
    assert len(sim_ungated.buy_order_book.list_active_orders()) == orders_before

    # 玩家有足夠資金時，玩家安全底倉為 0，故可全部抽走自家倉庫現貨不留底倉
    sim_ungated.start_housing_construction(
        owner_account=player_acct,
        owner_warehouse=player_wh,
        beds=40,
        required_materials={"timber": Quantity.from_whole(10, TEST_QTY_SCALE)},
        base_prices=_base_prices(),
        total_build_days=2,
        cash_cost=Money.from_whole(5, TEST_MONEY_SCALE),
    )
    assert player_wh.quantity_of("timber").raw == 0
    assert ledger_u.balance_of(player_acct) == Money.zero(TEST_MONEY_SCALE)

    # 2. 驗證 city_wallet_gate_enabled=True 時城市餘額不足亦不准立項且零副作用
    sim_gated, _, city_acct_g, _, _ = _setup_single_city(
        city_wallet_gate_enabled=True,
        city_initial_money=10,
    )
    with pytest.raises(InsufficientFundsError):
        sim_gated.start_housing_construction(
            owner_account=city_acct_g,
            owner_warehouse=sim_gated.city_warehouse,
            beds=40,
            required_materials={"timber": Quantity.from_whole(5, TEST_QTY_SCALE)},
            base_prices=_base_prices(),
            total_build_days=2,
            cash_cost=Money.from_whole(25, TEST_MONEY_SCALE),
        )
    assert len(sim_gated.buy_order_book.list_active_orders()) == 0
    assert sim_gated.construction_manager is not None
    assert len(sim_gated.construction_manager.active_projects()) == 0

    # 3. 驗證 city_wallet_safety_reserve=20,000 時，餘額須 >= cash_cost + 20,000（零副作用拒單，達標準許動工）
    sim_res_fail, ledger_rf, city_acct_rf, _, _ = _setup_single_city(
        city_wallet_gate_enabled=True,
        city_wallet_safety_reserve=Fraction(20000, 1),
        city_initial_money=20020,
    )
    with pytest.raises(InsufficientFundsError):
        sim_res_fail.start_housing_construction(
            owner_account=city_acct_rf,
            owner_warehouse=sim_res_fail.city_warehouse,
            beds=40,
            required_materials={"timber": Quantity.from_whole(5, TEST_QTY_SCALE)},
            base_prices=_base_prices(),
            total_build_days=2,
            cash_cost=Money.from_whole(25, TEST_MONEY_SCALE),
        )
    assert ledger_rf.balance_of(city_acct_rf) == Money.from_whole(20020, TEST_MONEY_SCALE)
    assert sim_res_fail.construction_manager is not None
    assert len(sim_res_fail.construction_manager.active_projects()) == 0

    sim_res_ok, ledger_ro, city_acct_ro, _, _ = _setup_single_city(
        city_wallet_gate_enabled=True,
        city_wallet_safety_reserve=Fraction(20000, 1),
        city_initial_money=20025,
    )
    proj_ok = sim_res_ok.start_housing_construction(
        owner_account=city_acct_ro,
        owner_warehouse=sim_res_ok.city_warehouse,
        beds=40,
        required_materials={"timber": Quantity.from_whole(5, TEST_QTY_SCALE)},
        base_prices=_base_prices(),
        total_build_days=2,
        cash_cost=Money.from_whole(25, TEST_MONEY_SCALE),
    )
    assert proj_ok.project_id
    assert ledger_ro.balance_of(city_acct_ro) == Money.from_whole(20000, TEST_MONEY_SCALE)
    assert ledger_ro.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_new_production_isolation_step4_pull_countdown_and_ai_visibility() -> None:
    # 驗證：當輪步驟 3 工坊新產出不可供同輪步驟 4 工地自倉領取（必須次日才能領）
    # 以及：等待籌料期工期不倒數；AI 計入城市全在建但僅計入玩家「已料齊進入 BUILDING」之工地
    city_acct = AccountId(AccountType.CITY, "port_a")
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a")
    # 每日產 4 timber 的貧民工坊 + 50 貧民（5 天底倉 = 2.5，初始 3.0 → 現領 0.5 剩 2.5）
    sim, ledger, city_acct, _, player_acct = _setup_single_city(
        poor_pop=50,
        middle_pop=0,
        init_timber=3,
        init_bricks=20,
        workshops=(
            WorkshopState(
                workshop_id="ws_t",
                owner_account=city_acct,
                warehouse_id=city_wid,
                worker_class=ResidentClass.POOR,
                active_workers=30,
                max_workers=30,
                is_mothballed=False,
                output_good_id="timber",
                full_output_qty=Quantity.from_whole(4, TEST_QTY_SCALE),
            ),
        ),
    )
    proj_city = sim.start_housing_construction(
        owner_account=city_acct,
        owner_warehouse=sim.city_warehouse,
        beds=40,
        required_materials={
            "timber": Quantity(raw=3500, scale=TEST_QTY_SCALE),  # 現領 0.5，尚缺 3.0
            "bricks": Quantity.from_whole(4, TEST_QTY_SCALE),
        },
        base_prices=_base_prices(),
        total_build_days=2,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
    )
    # 玩家同步放一筆尚未備料的工坊藍圖（應被城市 AI 忽略）＋一筆已料齊工地（應被計入）
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "port_a", "player_1")
    player_wh = sim.warehouse_registry.get_warehouse(player_wid)
    player_wh.deposit("timber", Quantity.from_whole(5, TEST_QTY_SCALE), Fraction(10, 1))
    player_wh.deposit("bricks", Quantity.from_whole(5, TEST_QTY_SCALE), Fraction(14, 1))

    proj_player_empty = sim.start_workshop_construction(
        owner_account=player_acct,
        owner_warehouse=player_wh,
        worker_class=ResidentClass.MIDDLE,
        max_workers=15,
        output_good_id="tools",
        full_output_qty=Quantity.from_whole(2, TEST_QTY_SCALE),
        full_input_demands=(),
        required_materials={
            "timber": Quantity.from_whole(5, TEST_QTY_SCALE),
            "bricks": Quantity.from_whole(5, TEST_QTY_SCALE),
            "tools": Quantity.from_whole(5, TEST_QTY_SCALE),  # 玩家倉庫無工具 → 停在 GATHERING_MATERIALS
        },
        base_prices=_base_prices(),
        total_build_days=5,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
    )
    player_wh.deposit("bricks", Quantity.from_whole(5, TEST_QTY_SCALE), Fraction(14, 1))
    proj_player_ready = sim.start_housing_construction(
        owner_account=player_acct,
        owner_warehouse=player_wh,
        beds=40,
        required_materials={"bricks": Quantity.from_whole(5, TEST_QTY_SCALE)},
        base_prices=_base_prices(),
        total_build_days=2,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
    )

    cm = sim.construction_manager
    assert cm is not None
    assert proj_city.status is ConstructionStatus.GATHERING_MATERIALS
    assert proj_player_empty.status is ConstructionStatus.GATHERING_MATERIALS
    assert proj_player_ready.status is ConstructionStatus.BUILDING
    # AI 可見性檢驗：城市籌料工地計入、玩家料齊 BUILDING 計入、玩家缺料空殼工坊完全忽略！
    assert cm.counted_in_progress_housing_beds() == 80
    assert cm.counted_in_progress_workshop_vacancies_by_class()[ResidentClass.MIDDLE] == 0
    assert not cm.has_counted_in_progress_workshop_for_good("tools")
    assert not cm.has_in_progress_city_workshop_for_good("tools")

    # 第 1 天結算：
    # 居民消耗 timber 0.5（倉庫 2.5 -> 2.0）；工坊當輪產出 4.0 timber 在步驟 5 才入庫，
    # 所以步驟 4 工地只能看 2.0 <= 2.5 底倉，本輪無法從倉庫多領，proj_city 仍為 GATHERING_MATERIALS 且工期不減！
    sim.advance_day()
    proj_city_d1 = cm.get_project(proj_city.project_id)
    assert proj_city_d1.status is ConstructionStatus.GATHERING_MATERIALS
    assert proj_city_d1.remaining_build_days == 2
    assert proj_city_d1.shortfall_of("timber", TEST_QTY_SCALE) == Quantity.from_whole(
        3, TEST_QTY_SCALE
    )
    # 玩家已料齊工地已倒數 1 天
    assert cm.get_project(proj_player_ready.project_id).remaining_build_days == 1

    # 第 2 天結算：
    # 期初倉庫現有 6.0 timber，居民消耗 0.5 剩 5.5；步驟 4 保留 2.5 底倉後恰好領走 3.0 補齊 proj_city 並自動撤單！
    # 步驟 8 同日倒數 1 天（2 -> 1），並完成 proj_player_ready！
    rep2 = sim.advance_day()
    assert proj_player_ready.project_id in rep2.completed_project_ids
    proj_city_d2 = cm.get_project(proj_city.project_id)
    assert proj_city_d2.status is ConstructionStatus.BUILDING
    assert proj_city_d2.remaining_build_days == 1
    assert not sim.buy_order_book.has_order(proj_city.buy_order_id_for("timber") or "")

    # 第 3 天結算：proj_city 完工落成
    rep3 = sim.advance_day()
    assert proj_city.project_id in rep3.completed_project_ids
    assert cm.get_project(proj_city.project_id).status is ConstructionStatus.COMPLETED
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_mothball_and_reopen_workshop_primitives() -> None:
    city_acct = AccountId(AccountType.CITY, "port_a")
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a")
    ws1 = WorkshopState(
        workshop_id="ws_tools_01",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.MIDDLE,
        active_workers=15,
        max_workers=15,
        is_mothballed=False,
        output_good_id="tools",
        full_output_qty=Quantity.from_whole(3, TEST_QTY_SCALE),
        full_input_demands=(("timber", Quantity.from_whole(4, TEST_QTY_SCALE)),),
    )
    sim, ledger, _, _, _ = _setup_single_city(
        poor_pop=20,
        middle_pop=15,
        workshops=(ws1,),
    )
    sim.city_warehouse.deposit("timber", Quantity.from_whole(50, TEST_QTY_SCALE), Fraction(10, 1))

    # 第 1 天正常運作：15 名中產正常領薪水（30 元）＋ 消耗 4 timber
    rep1 = sim.advance_day()
    assert rep1.settlement.workshop_records[0].wages_paid == Money.from_whole(
        30, TEST_MONEY_SCALE
    )
    assert sim.workshops[0].active_workers == 15

    # 封存工坊：當下 active_workers 立即歸 0（釋放回失業池，總人口不變）
    mothballed = sim.mothball_workshop("ws_tools_01")
    assert mothballed.is_mothballed is True
    assert mothballed.active_workers == 0
    assert mothballed.last_mothballed_day == 1
    assert sim.populations[ResidentClass.MIDDLE] == 15

    entries_before_reopen = len(ledger.entries)
    # 第 2 天：封存免付工資、0 產出、不再補職，且日消耗改按 inactive_city_workshop_weight=0.25 * 4 = 1.0 計入
    rep2 = sim.advance_day()
    assert rep2.settlement.workshop_records[0].wages_paid == Money.zero(TEST_MONEY_SCALE)
    assert rep2.settlement.workshop_records[0].output_quantity.raw == 0
    assert sim.workshops[0].active_workers == 0
    # timber daily_consumption = 居民 (35 * 0.01 = 0.35) + 封存工坊 (4 * 0.25 = 1.0) = 1.35
    assert rep2.new_daily_consumption.consumption_of("timber") == Fraction(135, 100)

    # 重啟工坊：免費（0 分類帳條目）、active_workers=0、隔日開放職缺由既有 5 步人口流動補回
    entries_before = len(ledger.entries)
    reopened = sim.reopen_workshop("ws_tools_01")
    assert len(ledger.entries) == entries_before
    assert reopened.is_mothballed is False
    assert reopened.active_workers == 0
    assert reopened.last_reopened_day == 2

    # 第 3 天：當輪以鎖定 0 人先結算，結算末人口流動自然把 15 名待機中產全額補回在職
    rep3 = sim.advance_day()
    assert rep3.settlement.workshop_records[0].wages_paid == Money.zero(TEST_MONEY_SCALE)
    assert sim.workshops[0].active_workers == 15

    # 第 4 天：全額復工付薪生產
    rep4 = sim.advance_day()
    assert rep4.settlement.workshop_records[0].wages_paid == Money.from_whole(
        30, TEST_MONEY_SCALE
    )
    assert rep4.settlement.workshop_records[0].output_quantity == Quantity.from_whole(
        3, TEST_QTY_SCALE
    )
    assert entries_before_reopen >= 0
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )


def test_multicity_world_24_tick_construction_and_buy_order_conservation() -> None:
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(40, 1)),
    )
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    gov = AccountId(AccountType.GOV, "gov_world")
    trader = AccountId(AccountType.TRADER, "trader_1")
    player = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(gov, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(trader, Money.from_whole(2000, TEST_MONEY_SCALE))
    ledger.register_account(player, Money.from_whole(2000, TEST_MONEY_SCALE))

    base = _base_prices()
    model = FiveBandPriceModel({gid: _profile(int(p)) for gid, p in base.items()})
    rules = ConstructionRulesConfig(
        city_safety_reserve_days=Fraction(5, 1),
        buy_order_price_multiplier=Fraction(115, 100),
        player_safety_reserve_days=Fraction(0, 1),
        city_wallet_gate_enabled=False,
    )

    cities: dict[str, SingleCitySimulation] = {}
    for pid, timber_stock, bricks_stock in (
        ("port_a", 10, 8),   # port_a 缺料蓋房＋新廠，會發布 PortBuyOrder
        ("port_b", 200, 200),
    ):
        c_acct = AccountId(AccountType.CITY, pid)
        ledger.register_account(c_acct, Money.zero(TEST_MONEY_SCALE))
        wh_reg = WarehouseRegistry(
            qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
        )
        c_wid = WarehouseId(WarehouseOwnerType.CITY, pid, pid)
        c_wh = wh_reg.create_warehouse(c_wid)
        c_wh.initialize_cold_start(
            "rice", Quantity.from_whole(300, TEST_QTY_SCALE), Money.from_whole(10, TEST_MONEY_SCALE)
        )
        c_wh.initialize_cold_start(
            "timber",
            Quantity.from_whole(timber_stock, TEST_QTY_SCALE),
            Money.from_whole(10, TEST_MONEY_SCALE),
        )
        c_wh.initialize_cold_start(
            "bricks",
            Quantity.from_whole(bricks_stock, TEST_QTY_SCALE),
            Money.from_whole(14, TEST_MONEY_SCALE),
        )
        c_wh.initialize_cold_start(
            "tools", Quantity.from_whole(30, TEST_QTY_SCALE), Money.from_whole(38, TEST_MONEY_SCALE)
        )
        if pid == "port_a":
            wh_reg.create_warehouse(
                WarehouseId(WarehouseOwnerType.PLAYER, pid, "player_1")
            )

        quota = HousingZoneQuota(
            inner_core_score=100,
            city_outer_score=60,
            suburb_score=40,
            inner_core_bed_capacity=120,
            city_outer_bed_capacity=80,
            initial_inner_used_beds=80,
            initial_outer_used_beds=0,
        )
        cities[pid] = SingleCitySimulation(
            city_id=pid,
            config=_default_sim_config(migration_speed=Fraction(20, 100)),
            price_model=model,
            tracked_goods=tuple(sorted(base.keys())),
            specialty_goods=frozenset({"rice", "timber", "bricks"}),
            initial_populations={ResidentClass.POOR: 50, ResidentClass.MIDDLE: 0},
            initial_satisfactions={ResidentClass.POOR: Fraction(80, 1)},
            housing_buildings=(
                HousingBuildingSpec(f"h_{pid}", c_acct, 80, 100),
            ),
            workshops=(
                WorkshopState(
                    workshop_id=f"ws_rice_{pid}",
                    owner_account=c_acct,
                    warehouse_id=c_wid,
                    worker_class=ResidentClass.POOR,
                    active_workers=20,
                    max_workers=30,
                    is_mothballed=False,
                    output_good_id="rice",
                    full_output_qty=Quantity.from_whole(15, TEST_QTY_SCALE),
                ),
            ),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov,
            city_warehouse=c_wh,
            housing_zone_quota=quota,
            construction_rules=rules,
        )

    fleet_reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    ship_type = ShipTypeSpec(
        ship_type_id="merchant",
        speed_cells_per_tick=Fraction(5, 1),
        cargo_capacity=Fraction(200, 1),
        crew_wage_per_day=Fraction(2, 1),
    )
    trader_fleet = fleet_reg.create_fleet(
        "fleet_t1",
        owner_account=trader,
        port_id="port_a",
        ships=(Ship("ship_t1", ship_type),),
        sea_chart=chart,
    )
    # 預先於開局前把貨物放入船艙，使 snapshot_all_goods() 正確納為期初全圖存量
    trader_fleet.cargo_hold.deposit_with_total_cost(
        "timber", Quantity.from_whole(40, TEST_QTY_SCALE), Money.from_whole(400, TEST_MONEY_SCALE)
    )
    trader_fleet.cargo_hold.deposit_with_total_cost(
        "bricks", Quantity.from_whole(40, TEST_QTY_SCALE), Money.from_whole(560, TEST_MONEY_SCALE)
    )

    world = MultiCityWorld(
        config=WorldSimulationConfig(
            money_scale=TEST_MONEY_SCALE,
            qty_scale=TEST_QTY_SCALE,
            ticks_per_day=TEST_TICKS_PER_DAY,
            port_min_stay_ticks=0,
            min_voyage_ticks=1,
            default_good_cargo_space=Fraction(1, 1),
        ),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleet_reg,
    )

    port_a = world.get_city("port_a")
    # 1. 第 1 日盤中立項兩座工地（含當下超出 5 天底倉之立即自倉領料）＋ 一張玩家非施工補倉收購單
    house_proj = port_a.start_housing_construction(
        owner_account=port_a.city_account,
        owner_warehouse=port_a.city_warehouse,
        beds=40,
        required_materials={
            "timber": Quantity.from_whole(15, TEST_QTY_SCALE),
            "bricks": Quantity.from_whole(12, TEST_QTY_SCALE),
        },
        base_prices=base,
        total_build_days=2,
        cash_cost=Money.from_whole(30, TEST_MONEY_SCALE),
    )
    ws_proj = port_a.start_workshop_construction(
        owner_account=port_a.city_account,
        owner_warehouse=port_a.city_warehouse,
        worker_class=ResidentClass.POOR,
        max_workers=30,
        output_good_id="bricks",
        full_output_qty=Quantity.from_whole(6, TEST_QTY_SCALE),
        full_input_demands=(),
        required_materials={
            "timber": Quantity.from_whole(10, TEST_QTY_SCALE),
            "bricks": Quantity.from_whole(10, TEST_QTY_SCALE),
        },
        base_prices=base,
        total_build_days=2,
        cash_cost=Money.from_whole(40, TEST_MONEY_SCALE),
    )
    player_wid_a = WarehouseId(WarehouseOwnerType.PLAYER, "port_a", "player_1")
    port_a.buy_order_book.create_order(
        owner_account=player,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="p_import",
        good_id="timber",
        quantity=Quantity.from_whole(5, TEST_QTY_SCALE),
        max_unit_price=Fraction(10, 1),
        priority_rank=5,
        created_day=1,
        destination_warehouse_id=player_wid_a,
    )

    # 2. 第 1 日盤中由在港船隊直接交付全數缺口（先填施工單再填玩家補倉單，含工地直接消耗與倉庫入庫）
    world.deliver_fleet_to_port_buy_orders(
        fleet_id="fleet_t1",
        good_id="timber",
        max_quantity=Quantity.from_whole(25, TEST_QTY_SCALE),
    )
    world.deliver_fleet_to_port_buy_orders(
        fleet_id="fleet_t1",
        good_id="bricks",
        max_quantity=Quantity.from_whole(25, TEST_QTY_SCALE),
    )

    # 第 1 天推進至日終結算：確認兩座工地進入 BUILDING 倒數、玩家倉庫收到 timber、雙重守恆誤差嚴格為 0
    day1 = world.advance_day()
    assert day1.settlement.money_conservation.imbalance == Money.zero(TEST_MONEY_SCALE)
    for g_rec in day1.settlement.global_goods_conservation.records:
        assert g_rec.imbalance.raw == 0
    const_map_d1 = {
        r.good_id: r.construction_consumed.raw
        for r in day1.settlement.global_goods_conservation.records
    }
    # G32A 整數件船艙紅線：fleet_t1 對 7.5 timber 買單僅交 7 整件（避免留下 0.5 幽靈尾差貨），
    # 剩餘 0.5 timber 於第 2 日日終步驟 4 自 city_warehouse 補足並轉入 BUILDING。
    assert const_map_d1["timber"] == 24500
    assert const_map_d1["bricks"] == 22 * TEST_QTY_SCALE
    p_wh_a = world.get_player_warehouse("port_a", "player_1")
    assert p_wh_a is not None
    assert p_wh_a.quantity_of("timber") == Quantity.from_whole(5, TEST_QTY_SCALE)

    # 3. 第 2 天於港口仍處 5 天底倉保護水位時再開 1 座住宅，確認先停在 GATHERING_MATERIALS 並掛單；
    #    接著在港商船直接賣貨進城市公開市場拉高倉庫庫存，讓日終步驟 4 自倉領取多餘現貨、自動撤單、當日完工，
    #    並精確反映於第 2 天的全球與單倉 construction_consumed 守恆（誤差 = 0）。
    house_proj2 = port_a.start_housing_construction(
        owner_account=port_a.city_account,
        owner_warehouse=port_a.city_warehouse,
        beds=40,
        required_materials={
            "timber": Quantity.from_whole(4, TEST_QTY_SCALE),
            "bricks": Quantity.from_whole(4, TEST_QTY_SCALE),
        },
        base_prices=base,
        total_build_days=1,
        cash_cost=Money.from_whole(25, TEST_MONEY_SCALE),
    )
    assert house_proj2.status is ConstructionStatus.GATHERING_MATERIALS
    hp2_timber_oid = house_proj2.buy_order_id_for("timber")
    hp2_bricks_oid = house_proj2.buy_order_id_for("bricks")
    assert hp2_timber_oid is not None and port_a.buy_order_book.has_order(hp2_timber_oid)
    assert hp2_bricks_oid is not None and port_a.buy_order_book.has_order(hp2_bricks_oid)

    fleet_sell_to_market(
        fleet=trader_fleet,
        market=port_a.market,
        round_index=world.active_round_index,
        good_id="timber",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
    )
    fleet_sell_to_market(
        fleet=trader_fleet,
        market=port_a.market,
        round_index=world.active_round_index,
        good_id="bricks",
        quantity=Quantity.from_whole(10, TEST_QTY_SCALE),
    )

    day2 = world.advance_day()
    assert day2.settlement.money_conservation.imbalance == Money.zero(TEST_MONEY_SCALE)
    for g_rec in day2.settlement.global_goods_conservation.records:
        assert g_rec.imbalance.raw == 0
    const_map_d2 = {
        r.good_id: r.construction_consumed.raw
        for r in day2.settlement.global_goods_conservation.records
    }
    assert const_map_d2["timber"] == 4500
    assert const_map_d2["bricks"] == 4 * TEST_QTY_SCALE
    assert not port_a.buy_order_book.has_order(hp2_timber_oid)
    assert not port_a.buy_order_book.has_order(hp2_bricks_oid)

    # 第 2 天末：ws_proj 與 house_proj2 落成（total_beds 80 -> 120）；house_proj 於第 3 天末完工（120 -> 160）
    port_a_d2_rep = dict(day2.settlement.city_reports)["port_a"]
    assert ws_proj.project_id in port_a_d2_rep.completed_project_ids
    assert house_proj2.project_id in port_a_d2_rep.completed_project_ids
    assert port_a.total_beds == 120
    assert any(
        w.output_good_id == "bricks" and w.active_workers == 0 and w.completed_day == 2
        for w in port_a.workshops
    )
    day3 = world.advance_day()
    assert day3.settlement.money_conservation.imbalance == Money.zero(TEST_MONEY_SCALE)
    for g_rec in day3.settlement.global_goods_conservation.records:
        assert g_rec.imbalance.raw == 0
    port_a_d3_rep = dict(day3.settlement.city_reports)["port_a"]
    assert house_proj.project_id in port_a_d3_rep.completed_project_ids
    assert port_a.total_beds == 160
    assert ledger.verify_conservation(full_replay=True).imbalance == Money.zero(
        TEST_MONEY_SCALE
    )
    assert any(
        e.category is MoneyFlowCategory.CONSTRUCTION_COST for e in ledger.entries
    )


def test_construction_active_project_set_sync_and_duplicate_id_guards() -> None:
    """驗證 active_projects 集合在建案推進與完工全程精確同步，且完工後重複 ID 仍被阻擋。"""
    sim, _, city_acct, _, _ = _setup_single_city(
        inner_cap=120,
        inner_used=40,
        outer_cap=80,
        outer_used=0,
        poor_pop=100,
    )
    base = _base_prices()

    h1 = sim.start_housing_construction(
        owner_account=city_acct,
        owner_warehouse=sim.city_warehouse,
        beds=20,
        required_materials={
            "timber": Quantity.from_whole(5, TEST_QTY_SCALE),
            "bricks": Quantity.from_whole(5, TEST_QTY_SCALE),
        },
        base_prices=base,
        total_build_days=1,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
        project_id="proj_h1",
        building_id="house_unique_1",
    )
    # 故意下高需求讓第二案停在 GATHERING_MATERIALS
    w1 = sim.start_workshop_construction(
        owner_account=city_acct,
        owner_warehouse=sim.city_warehouse,
        worker_class=ResidentClass.POOR,
        max_workers=10,
        output_good_id="bricks",
        full_output_qty=Quantity.from_whole(5, TEST_QTY_SCALE),
        full_input_demands=(("timber", Quantity.from_whole(2, TEST_QTY_SCALE)),),
        required_materials={"timber": Quantity.from_whole(500, TEST_QTY_SCALE)},
        base_prices=base,
        total_build_days=2,
        cash_cost=Money.from_whole(10, TEST_MONEY_SCALE),
        project_id="proj_w1",
        workshop_id="ws_unique_1",
    )

    mgr = sim.construction_manager
    assert mgr is not None
    assert h1.status is ConstructionStatus.BUILDING
    assert w1.status is ConstructionStatus.GATHERING_MATERIALS
    assert [p.project_id for p in mgr.active_projects()] == [
        p.project_id
        for p in mgr.list_projects()
        if p.status is not ConstructionStatus.COMPLETED
    ]

    # 推進 1 天：h1 完工移出 active_projects，w1 仍在 active_projects
    sim.advance_day()
    assert mgr.get_project("proj_h1").status is ConstructionStatus.COMPLETED
    assert [p.project_id for p in mgr.active_projects()] == ["proj_w1"]
    assert [p.project_id for p in mgr.active_projects()] == [
        p.project_id
        for p in mgr.list_projects()
        if p.status is not ConstructionStatus.COMPLETED
    ]

    # 即使已完工，重複 building_id 或尚在建重複 workshop_id 仍必須拒絕
    with pytest.raises(ValueError, match="Duplicate building_id"):
        sim.start_housing_construction(
            owner_account=city_acct,
            owner_warehouse=sim.city_warehouse,
            beds=10,
            required_materials={"timber": Quantity.from_whole(1, TEST_QTY_SCALE)},
            base_prices=base,
            total_build_days=1,
            cash_cost=Money.from_whole(5, TEST_MONEY_SCALE),
            building_id="house_unique_1",
        )
    with pytest.raises(ValueError, match="Duplicate workshop_id"):
        sim.start_workshop_construction(
            owner_account=city_acct,
            owner_warehouse=sim.city_warehouse,
            worker_class=ResidentClass.POOR,
            max_workers=10,
            output_good_id="bricks",
            full_output_qty=Quantity.from_whole(5, TEST_QTY_SCALE),
            full_input_demands=(),
            required_materials={"timber": Quantity.from_whole(1, TEST_QTY_SCALE)},
            base_prices=base,
            total_build_days=1,
            cash_cost=Money.from_whole(5, TEST_MONEY_SCALE),
            workshop_id="ws_unique_1",
        )
