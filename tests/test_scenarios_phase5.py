"""階段五整合測試：覆蓋 economy_v7.md 第 9 節全部五種情境與多輪確定性迴圈。"""

from __future__ import annotations

from fractions import Fraction

from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000


def _make_profile(
    *,
    base_price: Fraction = Fraction(100, 1),
    elasticity: Fraction = Fraction(1, 1),
) -> GoodPriceProfile:
    return GoodPriceProfile.from_base_ratios(
        base_price=base_price,
        floor_ratio_of_base=Fraction(20, 100),
        ceiling_ratio_of_base=Fraction(250, 100),
        elasticity=elasticity,
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _make_sim(
    *,
    populations: dict[ResidentClass, int],
    satisfactions: dict[ResidentClass, Fraction] | None = None,
    cold_start_goods: dict[str, tuple[int, int]] | None = None,
    profiles: dict[str, GoodPriceProfile] | None = None,
    specialty_goods: frozenset[str] = frozenset(),
    per_capita: dict[ResidentClass, dict[str, Fraction]] | None = None,
    necessity_penalties: dict[ResidentClass, dict[str, Fraction]] | None = None,
    consumer_bonuses: dict[ResidentClass, dict[str, Fraction]] | None = None,
    workshops: tuple[WorkshopState, ...] = (),
    total_beds: int = 100,
    upgrade_cap: Fraction = Fraction(20, 100),
    trader_cash_whole: int = 100000,
) -> tuple[SingleCitySimulation, AccountId, AccountId]:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "city_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    trader_acct = AccountId(AccountType.TRADER, "trader_1")
    ledger.register_account(city_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(
        trader_acct, Money.from_whole(trader_cash_whole, TEST_MONEY_SCALE)
    )

    wh_reg = WarehouseRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    city_wh = wh_reg.create_warehouse(city_wid)

    if cold_start_goods:
        for gid, (qty_whole, base_whole) in sorted(cold_start_goods.items()):
            if qty_whole > 0:
                city_wh.initialize_cold_start(
                    gid,
                    Quantity.from_whole(qty_whole, TEST_QTY_SCALE),
                    Money.from_whole(base_whole, TEST_MONEY_SCALE),
                )

    prof_map = profiles if profiles is not None else {"rice": _make_profile()}
    tracked = tuple(sorted(prof_map.keys()))

    cfg = CitySimulationConfig(
        money_scale=TEST_MONEY_SCALE,
        qty_scale=TEST_QTY_SCALE,
        trade_tax_rate=Fraction(2, 100),
        inactive_city_workshop_weight=Fraction(1, 1),
        per_capita_consumption=per_capita
        if per_capita is not None
        else {ResidentClass.POOR: {"rice": Fraction(1, 1)}},
        necessity_shortage_penalties=necessity_penalties
        if necessity_penalties is not None
        else {ResidentClass.POOR: {"rice": Fraction(20, 1)}},
        consumer_good_bonuses=consumer_bonuses if consumer_bonuses is not None else {},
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
            daily_upgrade_rate_cap=upgrade_cap,
            daily_unemployed_demote_ratio=Fraction(1, 1),
            migration_speed_per_point=Fraction(1, 2),
            unemployed_poor_migration_threshold=5,
            leave_speed_per_point=Fraction(5, 100),
            rich_demote_speed_per_point=Fraction(5, 100),
            poor_floor_vacancy_ratio=Fraction(50, 100),
        ),
    )

    sim = SingleCitySimulation(
        city_id="city_a",
        config=cfg,
        price_model=FiveBandPriceModel(prof_map),
        tracked_goods=tracked,
        specialty_goods=specialty_goods,
        initial_populations=populations,
        initial_satisfactions=satisfactions,
        housing_buildings=(
            HousingBuildingSpec(
                building_id="house_city_1",
                owner_account=city_acct,
                beds=total_beds,
                location_score=100,
            ),
        ),
        workshops=workshops,
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
    )
    return sim, city_acct, trader_acct


def test_scenario_1_ship_buys_out_market_before_settlement() -> None:
    """情境 1：船先買空 -> 市場不為居民留貨 -> 居民斷糧扣滿意度 -> 農場新產出結算末才入庫。"""
    city_acct = AccountId(AccountType.CITY, "city_a")
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    farm = WorkshopState(
        workshop_id="ws_farm",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.POOR,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="rice",
        full_output_qty=Quantity.from_whole(15, TEST_QTY_SCALE),
        full_input_demands=(),
    )
    sim, _, trader_acct = _make_sim(
        populations={ResidentClass.POOR: 10},
        satisfactions={ResidentClass.POOR: Fraction(80, 1)},
        cold_start_goods={"rice": (20, 100)},
        workshops=(farm,),
    )

    # 交易期：散商買空全部 20 單位米
    sim.market.buy_from_city(
        round_index=1,
        buyer_account=trader_acct,
        good_id="rice",
        quantity=sim.market.max_buyable_quantity("rice"),
    )
    assert sim.city_warehouse.quantity_of("rice") == Quantity.zero(TEST_QTY_SCALE)

    # 結算期：居民吃不到米（0 供應、未滿足），農場新產出 15 單位於結算末才入庫
    day1 = sim.advance_day()
    assert day1.settlement.resident_records[0].supplied == Quantity.zero(TEST_QTY_SCALE)
    assert day1.settlement.resident_records[0].satisfied is False
    # 滿意度 80 缺米(權重20) -> 80 - 20*(80/100) = 64
    assert sim.satisfactions[ResidentClass.POOR] == Fraction(64, 1)
    # 結算末農場產出的 15 單位米已入庫，供第 2 天使用
    assert sim.city_warehouse.quantity_of("rice") == Quantity.from_whole(15, TEST_QTY_SCALE)
    assert day1.settlement.money_conservation.imbalance == Money.zero(TEST_MONEY_SCALE)


def test_scenario_2_workshop_receives_partial_recipe_inputs() -> None:
    """情境 2：工坊收到部分配方原料 -> 最短缺原料限制產出、餘料留庫、全額工資分攤進減產成本。"""
    city_acct = AccountId(AccountType.CITY, "city_a")
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    smith = WorkshopState(
        workshop_id="ws_smith",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.MIDDLE,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="tool",
        full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
        full_input_demands=(
            ("wood", Quantity.from_whole(20, TEST_QTY_SCALE)),
            ("iron", Quantity.from_whole(10, TEST_QTY_SCALE)),
        ),
    )
    sim, _, _ = _make_sim(
        populations={ResidentClass.MIDDLE: 10},
        cold_start_goods={"wood": (100, 5), "iron": (4, 10)},
        profiles={
            "wood": _make_profile(base_price=Fraction(5, 1)),
            "iron": _make_profile(base_price=Fraction(10, 1)),
            "tool": _make_profile(base_price=Fraction(30, 1)),
        },
        per_capita={},
        necessity_penalties={},
        workshops=(smith,),
    )

    day1 = sim.advance_day()
    ws_rec = day1.settlement.workshop_records[0]
    # 鐵只有 4/10 = 40% -> 產出 4 單位工具，只扣 8 木頭與 4 鐵，餘 92 木頭留庫
    assert ws_rec.output_quantity == Quantity.from_whole(4, TEST_QTY_SCALE)
    assert sim.city_warehouse.quantity_of("wood") == Quantity.from_whole(92, TEST_QTY_SCALE)
    assert sim.city_warehouse.quantity_of("iron") == Quantity.zero(TEST_QTY_SCALE)
    # 原料成本 = 8*5 + 4*10 = 80；全額工資 = 10*2 = 20；總成本 100 -> 4 單位均價 25
    assert sim.city_warehouse.total_cost_of("tool") == Money.from_whole(100, TEST_MONEY_SCALE)
    assert sim.city_warehouse.avg_unit_cost_of("tool") == Fraction(25, 1)


def test_scenario_3_elite_upgrade_to_rich_frees_slots_without_recomputing_same_round() -> None:
    """情境 3：精英升富人釋出職位 -> 同日中產遞補 -> 本輪產出與工資絕不回頭重算，下輪才生效。"""
    city_acct = AccountId(AccountType.CITY, "city_a")
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    ws_elite = WorkshopState(
        workshop_id="ws_elite",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.ELITE,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="jewelry",
        full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
    )
    ws_mid = WorkshopState(
        workshop_id="ws_mid",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.MIDDLE,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="cloth",
        full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
    )
    sim, _, _ = _make_sim(
        populations={ResidentClass.ELITE: 10, ResidentClass.MIDDLE: 10},
        satisfactions={
            ResidentClass.ELITE: Fraction(100, 1),
            ResidentClass.MIDDLE: Fraction(100, 1),
        },
        cold_start_goods={"rice": (100, 10)},
        profiles={
            "rice": _make_profile(base_price=Fraction(10, 1)),
            "cloth": _make_profile(base_price=Fraction(20, 1)),
            "jewelry": _make_profile(base_price=Fraction(50, 1)),
        },
        per_capita={
            ResidentClass.ELITE: {"rice": Fraction(1, 1)},
            ResidentClass.MIDDLE: {"rice": Fraction(1, 1)},
        },
        necessity_penalties={
            ResidentClass.ELITE: {"rice": Fraction(20, 1)},
            ResidentClass.MIDDLE: {"rice": Fraction(20, 1)},
        },
        workshops=(ws_elite, ws_mid),
        upgrade_cap=Fraction(20, 100),
    )

    day1 = sim.advance_day()
    # 本輪產出與工資仍用結算開始鎖定的 10/10 滿編！
    by_ws1 = {w.workshop_id: w for w in day1.settlement.workshop_records}
    assert by_ws1["ws_mid"].output_quantity == Quantity.from_whole(10, TEST_QTY_SCALE)
    assert by_ws1["ws_mid"].wages_paid == Money.from_whole(20, TEST_MONEY_SCALE)

    # 同日人口流動：2 精英升富人 -> 2 中產立刻補進精英工坊 -> 中產工坊變 8/10
    assert day1.population_flow.upgraded_elite_to_rich == 2
    assert day1.population_flow.upgraded_middle_to_elite == 2
    workers_after = {w.workshop_id: w.active_workers for w in sim.workshops}
    assert workers_after["ws_elite"] == 10
    assert workers_after["ws_mid"] == 8

    # 第 2 輪才反映中產工坊剩 8/10（產 8 單位、工資 16）
    day2 = sim.advance_day()
    by_ws2 = {w.workshop_id: w for w in day2.settlement.workshop_records}
    assert by_ws2["ws_mid"].output_quantity == Quantity.from_whole(8, TEST_QTY_SCALE)
    assert by_ws2["ws_mid"].wages_paid == Money.from_whole(16, TEST_MONEY_SCALE)


def test_scenario_4_rich_demote_and_leaving_beds_not_reused_same_day() -> None:
    """情境 4：富人退級不當日補職；離城釋出的床位不供同日貧民遷入。"""
    city_acct = AccountId(AccountType.CITY, "city_a")
    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    ws_elite = WorkshopState(
        workshop_id="ws_elite",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.ELITE,
        active_workers=0,
        max_workers=10,
        is_mothballed=False,
        output_good_id="jewelry",
        full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
    )
    ws_mid = WorkshopState(
        workshop_id="ws_mid",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.MIDDLE,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="rice",
        full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
    )
    ws_poor = WorkshopState(
        workshop_id="ws_poor",
        owner_account=city_acct,
        warehouse_id=city_wid,
        worker_class=ResidentClass.POOR,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="rice",
        full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
    )
    # 總床位剛好 30（富人 10 + 在職中產 10 + 在職貧民 10 = 30，開局 0 空床）
    # 富人滿意度 36 缺珠寶 -> 退級成精英（當日不補進精英工坊）
    # 在職中產滿意度 15 缺珠寶 -> 步驟 5 離城釋出床位；貧民極度滿意（80 > 60），但離城床位不供同日遷入 -> 第 1 天遷入必為 0！
    # 第 2 天：前一日退級的精英可補進精英工坊，前一日離城釋出的床位可供貧民遷入！
    sim, _, _ = _make_sim(
        populations={
            ResidentClass.RICH: 10,
            ResidentClass.MIDDLE: 10,
            ResidentClass.POOR: 10,
        },
        satisfactions={
            ResidentClass.RICH: Fraction(36, 1),
            ResidentClass.MIDDLE: Fraction(15, 1),
            ResidentClass.POOR: Fraction(80, 1),
        },
        cold_start_goods={"rice": (200, 10)},
        profiles={
            "rice": _make_profile(base_price=Fraction(10, 1)),
            "jewelry": _make_profile(base_price=Fraction(50, 1)),
        },
        per_capita={
            ResidentClass.RICH: {"jewelry": Fraction(1, 1)},
            ResidentClass.MIDDLE: {"jewelry": Fraction(1, 1)},
            ResidentClass.POOR: {"rice": Fraction(1, 1)},
        },
        necessity_penalties={
            ResidentClass.RICH: {"jewelry": Fraction(20, 1)},
            ResidentClass.MIDDLE: {"jewelry": Fraction(20, 1)},
            ResidentClass.POOR: {"rice": Fraction(20, 1)},
        },
        workshops=(ws_elite, ws_mid, ws_poor),
        total_beds=30,
    )

    day1 = sim.advance_day()
    assert day1.population_flow.demoted_rich_to_elite > 0
    # 剛退級成精英的前富人不得在當日補進精英工坊
    ws_map1 = {w.workshop_id: w.active_workers for w in sim.workshops}
    assert ws_map1["ws_elite"] == 0
    # 中產離城釋出床位，但該床位不供同日貧民遷入 -> 當日貧民遷入必為 0
    assert day1.population_flow.left_by_class[ResidentClass.MIDDLE] > 0
    assert day1.population_flow.migrated_poor_to_jobs == 0
    assert day1.population_flow.migrated_poor_unemployed == 0

    # 第 2 天：前一日退級的精英在本城補職進入 ws_elite，貧民也可使用前一日釋出的空床遷入
    day2 = sim.advance_day()
    ws_map2 = {w.workshop_id: w.active_workers for w in sim.workshops}
    assert ws_map2["ws_elite"] > 0
    assert (
        day2.population_flow.migrated_poor_to_jobs
        + day2.population_flow.migrated_poor_unemployed
    ) > 0


def test_scenario_5_small_city_small_staple_dump_and_multi_day_determinism() -> None:
    """情境 5：小城被少量拋售低彈性必需品（米）vs 高彈性貨物（絲綢），並驗證多輪確定性與守恆。"""
    def _run_10_days() -> tuple[Money, Quantity, dict[ResidentClass, int], Fraction]:
        sim, city_acct, trader_acct = _make_sim(
            populations={ResidentClass.POOR: 10},
            satisfactions={ResidentClass.POOR: Fraction(70, 1)},
            cold_start_goods={"rice": (150, 10), "silk": (150, 100)},
            profiles={
                "rice": _make_profile(base_price=Fraction(10, 1), elasticity=Fraction(1, 4)),
                "silk": _make_profile(base_price=Fraction(100, 1), elasticity=Fraction(1, 1)),
            },
            per_capita={
                ResidentClass.POOR: {"rice": Fraction(1, 1), "silk": Fraction(1, 1)}
            },
            necessity_penalties={ResidentClass.POOR: {"rice": Fraction(20, 1)}},
            total_beds=30,
        )
        # 第 1 天向小城各拋售 30 單位低彈性米與高彈性絲綢 -> 米跌幅比例遠小於絲綢
        rice_before = sim.market.current_price("rice")
        silk_before = sim.market.current_price("silk")
        sim.market.sell_to_city(
            round_index=1,
            seller_account=trader_acct,
            good_id="rice",
            quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
        )
        sim.market.sell_to_city(
            round_index=1,
            seller_account=trader_acct,
            good_id="silk",
            quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
        )
        rice_drop_pct = (rice_before - sim.market.current_price("rice")) / rice_before
        silk_drop_pct = (silk_before - sim.market.current_price("silk")) / silk_before
        assert rice_drop_pct < silk_drop_pct

        for _ in range(10):
            rep = sim.advance_day()
            assert rep.settlement.money_conservation.imbalance == Money.zero(
                TEST_MONEY_SCALE
            )

        return (
            sim.ledger.balance_of(city_acct),
            sim.city_warehouse.quantity_of("rice"),
            sim.populations,
            sim.market.current_price("rice"),
        )

    # 兩次完全獨立重跑，結果必須逐位完全一致（100% 確定性）
    run_a = _run_10_days()
    run_b = _run_10_days()
    assert run_a == run_b


def test_prime_location_housing_not_diluted_by_suburban_spam() -> None:
    """驗證地段優先住滿制：郊區狂蓋空屋不會稀釋市中心高價值住宅的入住率與租金。"""

    def _run_with_suburban_count(suburban_houses: int) -> tuple[Money, Money]:
        ledger = Ledger(money_scale=TEST_MONEY_SCALE)
        city_acct = AccountId(AccountType.CITY, "city_a")
        gov_acct = AccountId(AccountType.GOV, "gov_a")
        player_acct = AccountId(AccountType.PLAYER, "player_1")
        ledger.register_account(city_acct, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
        ledger.register_account(player_acct, Money.zero(TEST_MONEY_SCALE))

        wh_reg = WarehouseRegistry(
            qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
        )
        city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
        city_wh = wh_reg.create_warehouse(city_wid)

        # 市中心黃金住宅（玩家擁有，地段 100 分，20 床）+ 郊區大量住宅（城市擁有，地段 10 分，各 20 床）
        buildings: list[HousingBuildingSpec] = [
            HousingBuildingSpec("h_prime", player_acct, beds=20, location_score=100),
        ]
        for idx in range(suburban_houses):
            buildings.append(
                HousingBuildingSpec(
                    f"h_suburb_{idx:03d}", city_acct, beds=20, location_score=10
                )
            )

        cfg = CitySimulationConfig(
            money_scale=TEST_MONEY_SCALE,
            qty_scale=TEST_QTY_SCALE,
            trade_tax_rate=Fraction(2, 100),
            inactive_city_workshop_weight=Fraction(1, 1),
            per_capita_consumption={},
            necessity_shortage_penalties={},
            consumer_good_bonuses={},
            wages_by_class={},
            rents_by_class={
                ResidentClass.RICH: Fraction(4, 1),
                ResidentClass.ELITE: Fraction(2, 1),
                ResidentClass.MIDDLE: Fraction(1, 1),
                ResidentClass.POOR: Fraction(1, 2),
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
                daily_upgrade_rate_cap=Fraction(20, 100),
                daily_unemployed_demote_ratio=Fraction(1, 1),
                migration_speed_per_point=Fraction(1, 2),
                unemployed_poor_migration_threshold=5,
                leave_speed_per_point=Fraction(5, 100),
                rich_demote_speed_per_point=Fraction(5, 100),
                poor_floor_vacancy_ratio=Fraction(50, 100),
            ),
        )

        sim = SingleCitySimulation(
            city_id="city_a",
            config=cfg,
            price_model=FiveBandPriceModel({"rice": _make_profile()}),
            tracked_goods=("rice",),
            specialty_goods=frozenset(),
            initial_populations={ResidentClass.RICH: 15, ResidentClass.POOR: 10},
            initial_satisfactions=None,
            housing_buildings=tuple(buildings),
            workshops=(),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=city_acct,
            gov_account=gov_acct,
            city_warehouse=city_wh,
        )
        rep = sim.advance_day()
        rent_map = dict(rep.settlement.rent_payments)
        return rent_map[player_acct], rent_map[city_acct]

    # 無論郊區蓋 1 棟還是狂蓋 100 棟空屋，玩家市中心 20 床永遠滿租（15 富人*4 + 5 貧民*0.5 = 62.50），
    # 郊區只拿到剩下的 5 名貧民租金（2.50），一毛錢也不會稀釋市中心收益！
    p_rent_1, c_rent_1 = _run_with_suburban_count(1)
    p_rent_100, c_rent_100 = _run_with_suburban_count(100)

    assert p_rent_1 == p_rent_100 == Money(raw=6250, scale=TEST_MONEY_SCALE)
    assert c_rent_1 == c_rent_100 == Money(raw=250, scale=TEST_MONEY_SCALE)


def test_wave3_step8_to_step10_dirty_flag_and_two_pointer_housing() -> None:
    """Wave 3 防呆測試：Step 8→10 無工坊異動但倉庫被抽貨時仍須重算隔日開盤價，D1 降檔時必重算消耗；雙指標住宅入住含空床業主 1:1 等價。"""
    from silver_sim.settlement import HousingOccupancySpec, RESIDENT_SUPPLY_PRIORITY
    from silver_sim.simulation import _build_housing_occupancies

    sim, _, _ = _make_sim(
        populations={ResidentClass.POOR: 10},
        cold_start_goods={"rice": (100, 1000), "wheat": (100, 1000), "flour": (10, 1000)},
        profiles={
            "rice": _make_profile(),
            "wheat": _make_profile(),
            "flour": _make_profile(),
        },
        per_capita={ResidentClass.POOR: {"rice": Fraction(1, 1)}},
        workshops=(
            WorkshopState(
                workshop_id="ws_city_mill",
                owner_account=AccountId(AccountType.CITY, "city_a"),
                warehouse_id=WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a"),
                worker_class=ResidentClass.POOR,
                active_workers=5,
                max_workers=10,
                is_mothballed=False,
                output_good_id="flour",
                full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
                full_input_demands=(
                    ("wheat", Quantity.from_whole(10, TEST_QTY_SCALE)),
                ),
            ),
        ),
        total_beds=100,
    )

    # 情境 A：Step 8 後無工坊或人口變動，但模擬 Step 9.5 船塢直接自城市倉抽走大批庫存 -> Step 10 必照常刷新開盤市價
    pre_a = sim.advance_day_steps_1_to_8()
    cached_cons_after_step8 = sim.market.daily_consumption
    assert getattr(sim, "_consumption_and_ref_dirty") is False
    stock_before_pull = sim.city_warehouse.quantity_of("rice")
    pull_qty = Quantity(raw=(stock_before_pull.raw * 9) // 10, scale=TEST_QTY_SCALE)
    sim.city_warehouse.withdraw("rice", pull_qty)
    rep_a = sim.finalize_day_step_10(pre_a)
    assert rep_a.new_daily_consumption == cached_cons_after_step8
    assert rep_a.new_daily_consumption == sim._compute_current_daily_consumption()
    assert rep_a.post_settlement_prices["rice"] > pre_a.locked_prices["rice"]

    # 情境 B：Step 8 後由 D1 降檔工坊產能 -> _consumption_and_ref_dirty 立即置位，Step 10 必重算最新消耗與參考規模
    pre_b = sim.advance_day_steps_1_to_8()
    prev_cons_wheat = sim.market.daily_consumption.consumption_of("wheat")
    prev_ref_wheat = sim.market.pricing_reference_rate.consumption_of("wheat")
    assert prev_cons_wheat == Fraction(10, 1)
    sim.set_owner_good_capacity_ratio(
        owner_account=sim.city_account,
        good_id="flour",
        capacity_ratio=Fraction(1, 2),
        day=pre_b.round_index,
    )
    assert getattr(sim, "_consumption_and_ref_dirty") is True
    rep_b = sim.finalize_day_step_10(pre_b)
    assert rep_b.new_daily_consumption == sim._compute_current_daily_consumption()
    assert rep_b.new_daily_consumption.consumption_of("wheat") == Fraction(5, 1)
    assert sim.market.pricing_reference_rate.consumption_of("wheat") < prev_ref_wheat

    # 情境 C：雙指標 _build_housing_occupancies 含零床位建築、空城餘額業主與溢出住滿，與原始逐階掃描完全一致
    city_acct = AccountId(AccountType.CITY, "city_a")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    empty_acct = AccountId(AccountType.PLAYER, "player_empty")
    buildings = (
        HousingBuildingSpec("h_zero", empty_acct, beds=0, location_score=99),
        HousingBuildingSpec("h_p1", player_acct, beds=6, location_score=80),
        HousingBuildingSpec("h_c1", city_acct, beds=10, location_score=50),
        HousingBuildingSpec("h_tail", empty_acct, beds=5, location_score=1),
    )
    pops = {
        ResidentClass.RICH: 4,
        ResidentClass.ELITE: 5,
        ResidentClass.MIDDLE: 3,
        ResidentClass.POOR: 8,
    }
    expected_occ: tuple[HousingOccupancySpec, ...] = (
        HousingOccupancySpec(
            owner_account=city_acct,
            residents_by_class=(
                (ResidentClass.ELITE, 3),
                (ResidentClass.MIDDLE, 3),
                (ResidentClass.POOR, 4),
            ),
        ),
        HousingOccupancySpec(
            owner_account=player_acct,
            residents_by_class=(
                (ResidentClass.RICH, 4),
                (ResidentClass.ELITE, 2),
            ),
        ),
        HousingOccupancySpec(
            owner_account=empty_acct,
            residents_by_class=((ResidentClass.POOR, 4),),
        ),
    )
    assert _build_housing_occupancies(populations=pops, housing_buildings=buildings) == expected_occ
    # 未住滿情境仍須保留所有尾部零入住業主
    zero_pops = {cls: 0 for cls in RESIDENT_SUPPLY_PRIORITY}
    occ_zero = _build_housing_occupancies(populations=zero_pops, housing_buildings=buildings)
    assert [spec.owner_account for spec in occ_zero] == sorted([city_acct, player_acct, empty_acct])
    assert all(spec.residents_by_class == () for spec in occ_zero)
