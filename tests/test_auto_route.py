"""測試玩家自動循環貿易航線與折線限價精確可買賣量求解。"""

from __future__ import annotations

from fractions import Fraction

import pytest

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
    max_affordable_buy_qty,
    max_buy_qty_within_price_limit,
    max_sell_qty_within_price_limit,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import FleetRegistry, FleetStatus, Ship, ShipTypeSpec
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import (
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    GoodPriceProfile,
)
from silver_sim.sea_chart import SeaChart, SeaNode, SeaNodeType
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000
TEST_TAX_RATE = Fraction(2, 100)
TEST_DEFAULT_SPACE = Fraction(1, 1)


def _grain_profile() -> GoodPriceProfile:
    # base=10, floor=2, ceil=25, e=0.25 -> 1~3級 [9.25, 10.75], 0級 3天內直衝 25
    return GoodPriceProfile(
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


def _setup_market(
    *,
    initial_stock_whole: int,
    daily_consumption: Fraction,
    player_cash_raw: int = 1000000,
) -> tuple[CityMarket, Ledger, Warehouse, AccountId]:
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "port_a")
    gov_acct = AccountId(AccountType.GOV, "gov_world")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(city_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player_acct, Money(raw=player_cash_raw, scale=TEST_MONEY_SCALE))

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    if initial_stock_whole > 0:
        city_wh.initialize_cold_start(
            "grain",
            Quantity.from_whole(initial_stock_whole, TEST_QTY_SCALE),
            Money.from_whole(10, TEST_MONEY_SCALE),
        )
    market = CityMarket(
        city_id="port_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=FiveBandPriceModel({"grain": _grain_profile()}),
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(
            {"grain": daily_consumption}
        ),
    )
    return market, ledger, city_wh, player_acct


def test_exact_price_limit_buy_and_sell_across_five_bands() -> None:
    # 庫存 150 (15 天)，日耗 10 -> 起價 10.00
    market, _, _, _ = _setup_market(
        initial_stock_whole=150, daily_consumption=Fraction(10, 1)
    )

    # 最高可接受買入邊際價 10.75 (d=3, stock=30) -> 精確可買 120 單位
    buy_q = max_buy_qty_within_price_limit(
        market=market,
        good_id="grain",
        max_marginal_price=Fraction(1075, 100),
        max_qty=Quantity.from_whole(150, TEST_QTY_SCALE),
    )
    assert buy_q == Quantity.from_whole(120, TEST_QTY_SCALE)
    assert market.quote_buy("grain", buy_q).price_after <= Fraction(1075, 100)
    over_buy = Quantity(raw=buy_q.raw + 1, scale=TEST_QTY_SCALE)
    assert market.quote_buy("grain", over_buy).price_after > Fraction(1075, 100)

    # 若最高買價低於當前起價（9.90 < 10.00），不可買入
    assert (
        max_buy_qty_within_price_limit(
            market=market,
            good_id="grain",
            max_marginal_price=Fraction(990, 100),
            max_qty=Quantity.from_whole(50, TEST_QTY_SCALE),
        )
        == Quantity.zero(TEST_QTY_SCALE)
    )

    # 最高買價高於天花板 25.00 -> 可買光現有庫存 150
    assert (
        max_buy_qty_within_price_limit(
            market=market,
            good_id="grain",
            max_marginal_price=Fraction(30, 1),
            max_qty=Quantity.from_whole(200, TEST_QTY_SCALE),
        )
        == Quantity.from_whole(150, TEST_QTY_SCALE)
    )

    # 最低可接受賣出邊際價 9.25 (d=27, stock=270) -> 從 150 精確可賣 120 單位
    sell_q = max_sell_qty_within_price_limit(
        market=market,
        good_id="grain",
        min_marginal_price=Fraction(925, 100),
        max_qty=Quantity.from_whole(200, TEST_QTY_SCALE),
    )
    assert sell_q == Quantity.from_whole(120, TEST_QTY_SCALE)
    assert market.quote_sell("grain", sell_q).price_after >= Fraction(925, 100)
    over_sell = Quantity(raw=sell_q.raw + 1, scale=TEST_QTY_SCALE)
    assert market.quote_sell("grain", over_sell).price_after < Fraction(925, 100)

    # 0 消耗市場（價格恆等於地板 2.00）
    zero_market, _, _, _ = _setup_market(
        initial_stock_whole=50, daily_consumption=Fraction(0, 1)
    )
    assert (
        max_buy_qty_within_price_limit(
            market=zero_market,
            good_id="grain",
            max_marginal_price=Fraction(2, 1),
            max_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        )
        == Quantity.from_whole(20, TEST_QTY_SCALE)
    )
    assert (
        max_sell_qty_within_price_limit(
            market=zero_market,
            good_id="grain",
            min_marginal_price=Fraction(250, 100),
            max_qty=Quantity.from_whole(20, TEST_QTY_SCALE),
        )
        == Quantity.zero(TEST_QTY_SCALE)
    )


def test_max_affordable_buy_qty_respects_cash_plus_tax() -> None:
    # 玩家只有 510.00（51000 raw），在 10.00 附近買 50 單位含 2% 稅約需 ~513+ 元
    market, _, _, _ = _setup_market(
        initial_stock_whole=150,
        daily_consumption=Fraction(10, 1),
        player_cash_raw=51000,
    )
    budget = Money(raw=51000, scale=TEST_MONEY_SCALE)
    aff_q = max_affordable_buy_qty(
        market=market,
        good_id="grain",
        max_qty=Quantity.from_whole(100, TEST_QTY_SCALE),
        available_balance=budget,
    )
    assert aff_q.raw > 0
    quote_ok = market.quote_buy("grain", aff_q)
    assert quote_ok.trade_amount + quote_ok.tax_amount <= budget
    quote_over = market.quote_buy(
        "grain", Quantity(raw=aff_q.raw + 1, scale=TEST_QTY_SCALE)
    )
    assert quote_over.trade_amount + quote_over.tax_amount > budget


def test_auto_route_validation_pause_resume_and_min_stay_no_duplicate_exec() -> None:
    market, ledger, _, player_acct = _setup_market(
        initial_stock_whole=150,
        daily_consumption=Fraction(10, 1),
        player_cash_raw=500000,
    )
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("wp_1", SeaNodeType.WAYPOINT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=(
            *SeaChart.bidirectional_lane("port_a", "wp_1", Fraction(10, 1)),
            *SeaChart.bidirectional_lane("wp_1", "port_b", Fraction(10, 1)),
        ),
    )

    # 非法自動航線檢查：少於 2 站、相鄰重複、海上要衝皆拒絕
    with pytest.raises(ValueError):
        PlayerAutoRoute(
            stops=(AutoRouteStop("port_a", ()),),
            sea_chart=chart,
        )
    with pytest.raises(ValueError):
        PlayerAutoRoute(
            stops=(AutoRouteStop("port_a", ()), AutoRouteStop("port_a", ())),
            sea_chart=chart,
        )
    with pytest.raises(ValueError):
        PlayerAutoRoute(
            stops=(AutoRouteStop("port_a", ()), AutoRouteStop("wp_1", ())),
            sea_chart=chart,
        )

    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    cog = ShipTypeSpec("cog", Fraction(5, 1), Fraction(100, 1), Fraction(10, 1))
    fleet = reg.create_fleet(
        "p_auto",
        owner_account=player_acct,
        port_id="port_a",
        ships=(Ship("s1", cog),),
        sea_chart=chart,
        arrived_tick=5,
    )
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                "port_a",
                (
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="grain",
                        quantity=Quantity.from_whole(30, TEST_QTY_SCALE),
                        price_limit=Fraction(12, 1),
                    ),
                ),
            ),
            AutoRouteStop("port_b", ()),
        ),
        sea_chart=chart,
    )

    # 測試暫停功能：暫停期間不執行也不起航
    route.pause()
    r_paused, np_paused = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=5,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert r_paused == () and np_paused is None

    # 恢復後，於 port_min_stay_ticks=2 下：
    # tick=5（剛到 0 小時）：買入 30 單位一次，但因停泊未滿 2 小時不離港
    route.resume()
    r5, np5 = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=5,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert len(r5) == 1
    assert r5[0].executed_qty == Quantity.from_whole(30, TEST_QTY_SCALE)
    assert np5 is None

    # tick=6（停 1 小時）：不重複買入，仍不離港
    r6, np6 = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=6,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert r6 == () and np6 is None
    assert fleet.cargo_hold.quantity_of("grain") == Quantity.from_whole(30, TEST_QTY_SCALE)

    # tick=7（停滿 2 小時）：不重複買入，回傳下一站 port_b
    r7, np7 = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=7,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert r7 == () and np7 == "port_b"
    assert fleet.cargo_hold.quantity_of("grain") == Quantity.from_whole(30, TEST_QTY_SCALE)
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)


def test_auto_route_price_limits_follow_pricing_reference_rate() -> None:
    profile = _grain_profile()
    model = FiveBandPriceModel({"grain": profile})
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "port_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    ledger.register_account(city_acct, Money.from_whole(10000, TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    city_wh.initialize_cold_start(
        "grain",
        Quantity.from_whole(450, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )
    daily_cons = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(10, 1)})
    pricing_ref = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(30, 1)})
    market = CityMarket(
        city_id="port_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=daily_cons,
        pricing_reference_rate=pricing_ref,
    )

    baseline_market = CityMarket(
        city_id="port_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=TEST_TAX_RATE,
        daily_consumption=daily_cons,
    )

    # 在 ref=30 下：450 = 15 天（10.00 元）；Band 1 端點 3 天為 10.75 元、10 天為 10.125 元，
    # 買限價 10.50 元對應 5.8 天（174 單位）-> 可買 450 - 174 = 276 單位
    buy_qty = max_buy_qty_within_price_limit(
        market=market,
        good_id="grain",
        max_marginal_price=Fraction(105, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert buy_qty == Quantity.from_whole(276, TEST_QTY_SCALE)
    wrong_buy_qty = max_buy_qty_within_price_limit(
        market=baseline_market,
        good_id="grain",
        max_marginal_price=Fraction(105, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert buy_qty != wrong_buy_qty

    # 在 ref=30 下：賣限價 9.50 元對應 24.2 天（726 單位）-> 可賣 726 - 450 = 276 單位
    sell_qty = max_sell_qty_within_price_limit(
        market=market,
        good_id="grain",
        min_marginal_price=Fraction(95, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert sell_qty == Quantity.from_whole(276, TEST_QTY_SCALE)
    wrong_sell_qty = max_sell_qty_within_price_limit(
        market=baseline_market,
        good_id="grain",
        min_marginal_price=Fraction(95, 10),
        max_qty=Quantity.from_whole(500, TEST_QTY_SCALE),
    )
    assert sell_qty != wrong_sell_qty


def _make_stage4_world_env() -> tuple[Ledger, CityMarket, Warehouse, Fleet, SeaChart, AccountId]:
    profile = _grain_profile()
    model = FiveBandPriceModel({"grain": profile})
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "port_a")
    gov_acct = AccountId(AccountType.GOV, "gov_a")
    player_acct = AccountId(AccountType.PLAYER, "p1")
    ledger.register_account(city_acct, Money.from_whole(100000, TEST_MONEY_SCALE))
    ledger.register_account(gov_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player_acct, Money.from_whole(1000, TEST_MONEY_SCALE))

    city_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "port_a", "port_a"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    city_wh.initialize_cold_start(
        "grain",
        Quantity.from_whole(200, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )
    player_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "port_a", "p1"),
        qty_scale=TEST_QTY_SCALE,
        money_scale=TEST_MONEY_SCALE,
    )
    daily_cons = DailyConsumptionSnapshot.from_mapping({"grain": Fraction(10, 1)})
    market = CityMarket(
        city_id="port_a",
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        ledger=ledger,
        price_model=model,
        trade_tax_rate=Fraction(5, 100),
        daily_consumption=daily_cons,
    )
    chart = SeaChart(
        nodes=(
            SeaNode("port_a", SeaNodeType.PORT),
            SeaNode("port_b", SeaNodeType.PORT),
        ),
        lanes=SeaChart.bidirectional_lane("port_a", "port_b", Fraction(10, 1)),
    )
    reg = FleetRegistry(qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    spec = ShipTypeSpec("barque", Fraction(1, 1), Fraction(200, 1), Fraction(10, 1))
    fleet = reg.create_fleet(
        "f1",
        owner_account=player_acct,
        port_id="port_a",
        ships=(Ship(ship_id="s1", ship_type=spec),),
        sea_chart=chart,
        arrived_tick=0,
    )
    return ledger, market, player_wh, fleet, chart, player_acct


def test_stage4_fill_up_unload_cost_basis_sell_and_cash_reserve_floor() -> None:
    from silver_sim.auto_route import (
        DEFAULT_MIN_MARGIN_BPS,
        PAUSE_REASON_EMPTY_LOOPS,
    )
    from silver_sim.fleet import fleet_buy_from_market

    ledger, market, player_wh, fleet, chart, player_acct = _make_stage4_world_env()
    # 先讓船隊持有 50 單位 grain（含稅成本均價 > 10.00）
    fleet_buy_from_market(
        fleet=fleet,
        market=market,
        round_index=1,
        current_tick=0,
        good_id="grain",
        quantity=Quantity.from_whole(50, TEST_QTY_SCALE),
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    # 商棧已有 10 單位 grain，設定補齊水線至 30 單位 -> 應只卸入 20 單位，留 30 單位在船
    player_wh.initialize_cold_start(
        "grain",
        Quantity.from_whole(10, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )
    # 故意把 BUY 放前面、SELL 放中間、UNLOAD 放最後，驗證流水線強制 UNLOAD -> SELL -> BUY
    reserve_floor = ledger.balance_of(player_acct).raw - 50 * TEST_MONEY_SCALE
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="port_a",
                actions=(
                    AutoRouteAction(
                        AutoRouteActionType.BUY_FROM_MARKET,
                        "grain",
                        quantity=Quantity.from_whole(40, TEST_QTY_SCALE),
                    ),
                    AutoRouteAction(
                        AutoRouteActionType.SELL_TO_MARKET,
                        "grain",
                        protect_cost_basis=True,
                        min_margin_bps=DEFAULT_MIN_MARGIN_BPS,
                    ),
                    AutoRouteAction(
                        AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                        "grain",
                        fill_up_to_qty_raw=30 * TEST_QTY_SCALE,
                    ),
                ),
            ),
            AutoRouteStop(port_id="port_b", actions=()),
        ),
        sea_chart=chart,
        account_cash_reserve_floor_raw=reserve_floor,
    )
    recs, _ = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=market,
        player_warehouse=player_wh,
        ledger=ledger,
        round_index=1,
        current_tick=10,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    # 1. 商棧被精確補至 30 單位
    assert player_wh.quantity_of("grain").raw == 30 * TEST_QTY_SCALE
    # 2. 保本賣出 +5%：因同港買後即賣市價低於含稅成本 * 1.05，應擋虧賣出 0 單位
    sell_rec = next(r for r in recs if r.action_type is AutoRouteActionType.SELL_TO_MARKET)
    assert sell_rec.executed_qty.raw == 0
    # 3. 買入後總庫銀不得跌破保命保留底金
    assert ledger.balance_of(player_acct).raw >= reserve_floor
    assert ledger.verify_conservation().imbalance == Money.zero(TEST_MONEY_SCALE)

    # 測試保留底倉 keep_floor_qty_raw = 25 -> 從現存 30 中最多只能裝走 5
    route_load = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="port_a",
                actions=(
                    AutoRouteAction(
                        AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                        "grain",
                        keep_floor_qty_raw=25 * TEST_QTY_SCALE,
                    ),
                ),
            ),
            AutoRouteStop(port_id="port_b", actions=()),
        ),
        sea_chart=chart,
    )
    fleet._arrived_tick = 20  # noqa: SLF001
    recs2, _ = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route_load,
        market=market,
        player_warehouse=player_wh,
        ledger=ledger,
        round_index=2,
        current_tick=30,
        port_min_stay_ticks=2,
        per_good_spaces=None,
        default_good_cargo_space=TEST_DEFAULT_SPACE,
    )
    assert recs2[0].executed_qty.raw == 5 * TEST_QTY_SCALE
    assert player_wh.quantity_of("grain").raw == 25 * TEST_QTY_SCALE

    # 測試連續 2 圈零成交自動暫停
    empty_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id="port_a", actions=()),
            AutoRouteStop(port_id="port_b", actions=()),
        ),
        sea_chart=chart,
        auto_pause_on_empty_loops=True,
        empty_loop_pause_threshold=2,
    )
    assert empty_route.complete_loop_check("port_b", 40, 2) is False
    assert empty_route.enabled is True
    assert empty_route.complete_loop_check("port_b", 50, 3) is True
    assert empty_route.enabled is False
    assert empty_route.last_pause_reason == PAUSE_REASON_EMPTY_LOOPS
    assert len(empty_route.pause_alerts) == 1


def test_stage4_world_tavern_armory_doctrine_and_route_pnl_bucket() -> None:
    from pathlib import Path
    from silver_sim.auto_route import (
        COMBAT_DOCTRINE_RANSOM_PARLEY,
        CREW_REFILL_MAX,
        PAUSE_REASON_STUCK_CREW,
    )
    from silver_sim.world_data import build_world_from_data, load_world_data

    bundle = load_world_data(Path(__file__).resolve().parents[1] / "data")
    built = build_world_from_data(bundle, seed_override=42)
    world = built.world
    player_acct = AccountId(AccountType.PLAYER, "player")
    world.ledger.register_account(player_acct, Money.from_whole(50000, world.ledger.money_scale))
    qs = world.get_city("yuegang").market.city_warehouse.qty_scale
    home_port = next(
        cid
        for cid in world.list_city_ids()
        if "weapons" in world.get_city(cid).tracked_goods
        and world.get_city(cid).market.city_warehouse.quantity_of("weapons").raw >= 2 * qs
    )
    port_b = next(cid for cid in world.list_city_ids() if cid != home_port)
    spec = built.ship_types["guangchuan"]
    ship = Ship(ship_id="p_s1", ship_type=spec, crew_count=spec.min_crew)
    fl = world.fleet_registry.create_fleet(
        "p_f1",
        owner_account=player_acct,
        port_id=home_port,
        ships=(ship,),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    city_home = world.get_city(home_port)
    wh = city_home.warehouse_registry.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, home_port, "player"))
    city_home.market.buy_from_city(
        round_index=1,
        buyer_account=player_acct,
        good_id="weapons",
        quantity=Quantity.from_whole(2, qs),
        buyer_warehouse=wh,
        fleet_id=None,
    )
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id=home_port, actions=()),
            AutoRouteStop(port_id=port_b, actions=()),
        ),
        sea_chart=world.sea_chart,
        crew_refill_mode=CREW_REFILL_MAX,
        auto_refill_armory=True,
        armory_max_price_raw=9000,
        combat_doctrine=COMBAT_DOCTRINE_RANSOM_PARLEY,
    )
    world.set_player_auto_route("p_f1", route)
    assert world.tavern_manager is not None
    # 推進 1 天（24 tick）：Step 3 自動補員與先商棧後市場補軍械，且貨物與金錢全守恆
    day_rep = world.advance_day()
    assert day_rep.settlement.money_conservation.imbalance.raw == 0
    assert all(r.imbalance.raw == 0 for r in day_rep.settlement.global_goods_conservation.records)
    assert fl.total_crew >= spec.min_crew
    # 航線損益桶應已同步（包含水手安家費、日薪或軍械補給）
    pnl = route.route_pnl_bucket
    assert pnl["sailor_recruitment_raw"] >= 0
    assert pnl["armory_supply_raw"] > 0
    assert pnl["operating_expenses_raw"] > 0
    # 暫停／恢復保留累計損益，手動 reset 歸零
    saved_opex = pnl["operating_expenses_raw"]
    world.pause_player_auto_route("p_f1")
    world.resume_player_auto_route("p_f1")
    assert route.route_pnl_bucket["operating_expenses_raw"] == saved_opex
    world.reset_player_auto_route_pnl("p_f1")
    assert route.route_pnl_bucket["operating_expenses_raw"] == 0

    # 卡港缺人止血告警：強制把水手降到 0 且清空本港酒館待募池
    fl.replace_ships((ship.with_crew_count(0),))
    fl._status = FleetStatus.DOCKED  # noqa: SLF001
    fl._current_port_id = home_port  # noqa: SLF001
    fl._voyage = None  # noqa: SLF001
    pool = world.tavern_manager.get_pool(home_port)
    assert pool is not None
    pool.available = 0
    fl._arrived_tick = world.current_tick  # noqa: SLF001
    route_stuck = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id=home_port, actions=()),
            AutoRouteStop(port_id=port_b, actions=()),
        ),
        sea_chart=world.sea_chart,
        crew_refill_mode=CREW_REFILL_MAX,
    )
    world.set_player_auto_route("p_f1", route_stuck)
    world.advance_tick()
    assert route_stuck.enabled is False
    assert route_stuck.last_pause_reason == PAUSE_REASON_STUCK_CREW
    assert len(route_stuck.pause_alerts) == 1


def _build_g15_real_world(home_port: str = "ningbo", cash_str: str = "500000"):
    from pathlib import Path
    from silver_sim.world_data import build_world_from_data, load_world_data

    bundle = load_world_data(Path(__file__).resolve().parents[1] / "data")
    built = build_world_from_data(
        bundle,
        seed_override=12345,
        broker_intel_enabled_override=True,
    )
    world = built.world
    player_acct = AccountId(AccountType.PLAYER, "player_g15")
    world.ledger.register_account(
        player_acct, Money.from_whole(int(cash_str), world.ledger.money_scale)
    )
    spec = built.ship_types["fuchuan"]
    ship = Ship(ship_id="p_g15_s1", ship_type=spec, crew_count=spec.min_crew)
    world.fleet_registry.create_fleet(
        "p_g15_f1",
        owner_account=player_acct,
        port_id=home_port,
        ships=(ship,),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    city_home = world.get_city(home_port)
    city_home.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, home_port, "player_g15")
    )
    return built


def test_g15_scene_a_dual_specialty_smart_hold_never_fills_100_pct():
    """場景 A：雙特產迴圈 AUTO 買入互賣＋開啟智慧留艙，驗證首港不會買滿 100% 貨艙。"""
    from silver_sim.auto_route import (
        ACTION_MODE_AUTO,
        compute_auto_route_stop_plan,
        execute_player_auto_route_at_port,
    )

    built = _build_g15_real_world("ningbo", "500000")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g15_f1")
    qs = world.config.qty_scale

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="ningbo",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="sugar",
                        mode=ACTION_MODE_AUTO,
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="tea",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="yuegang",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="tea",
                        mode=ACTION_MODE_AUTO,
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="sugar",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
        smart_hold_reserve=True,
    )
    world.set_player_auto_route("p_g15_f1", route)
    nb_city = world.get_city("ningbo")
    plan_a = compute_auto_route_stop_plan(
        fleet=fl,
        auto_route=route,
        stop_index=0,
        market=nb_city.market,
        player_warehouse=world.get_player_warehouse("ningbo", "player_g15"),
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert plan_a["smart_hold_active"] is True
    assert plan_a["usable_slots"] == (plan_a["total_slots"] * 95) // 100
    assert plan_a["cur_stop_auto_slot_cap"] < plan_a["total_slots"]
    assert plan_a["effective_reserve_slots"] > 0
    assert plan_a["other_hold_share_pct"] > 0
    assert plan_a["cur_stop_auto_slot_cap"] >= (plan_a["usable_slots"] * 65) // 100

    # 實跑靠港確認首港不塞爆 100% 艙容且守恆誤差為 0
    recs, _next = execute_player_auto_route_at_port(
        fleet=fl,
        auto_route=route,
        market=nb_city.market,
        player_warehouse=world.get_player_warehouse("ningbo", "player_g15"),
        ledger=world.ledger,
        round_index=1,
        current_tick=world.current_tick,
        port_min_stay_ticks=world.config.port_min_stay_ticks,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        hull_repair_manager=world.hull_repair_manager,
        world_ref=world,
        tavern_manager=world.tavern_manager,
    )
    used_after = fl.cargo_hold.used_cargo_space(
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_space=world.config.default_good_cargo_space,
    )
    assert used_after < fl.total_cargo_capacity
    tea_bought = sum(r.executed_qty.raw for r in recs if r.action_type is AutoRouteActionType.BUY_FROM_MARKET and r.good_id == "tea")
    assert tea_bought > 0
    assert tea_bought <= plan_a["cur_stop_auto_slot_cap"] * qs * 4  # 確認未超智慧配額
    assert world.ledger.verify_conservation().imbalance.raw == 0


def test_g15_scene_b_dynamic_scales_with_demand_and_workshop():
    """場景 B：目的港新建工坊或人口日耗翻倍後，AUTO 航線免修改自動放大需求與配額。"""
    from silver_sim.auto_route import (
        ACTION_MODE_AUTO,
        compute_auto_route_stop_plan,
    )
    from silver_sim.simulation import WorkshopState

    built = _build_g15_real_world("ningbo", "500000")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g15_f1")
    qs = world.config.qty_scale
    yg_city = world.get_city("yuegang")
    yg_wh = yg_city.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "yuegang", "player_g15")
    )

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="ningbo",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="raw_silk",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="yuegang",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                        good_id="raw_silk",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
        smart_hold_reserve=False,
    )
    nb_city = world.get_city("ningbo")
    # 建廠前：純轉運倉預設目標水位 40 件
    plan_before = compute_auto_route_stop_plan(
        fleet=fl,
        auto_route=route,
        stop_index=1,
        market=yg_city.market,
        player_warehouse=yg_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert plan_before["action_plans"][0]["target_stock_raw"] == 40 * qs

    # 於月港加入一座消耗 raw_silk（日耗 5 件）的本號工坊（18 日目標水位 = 90 件 > 40 件）
    ws_test = WorkshopState(
        workshop_id="p_ws_g15_silk",
        owner_account=AccountId(AccountType.PLAYER, "player_g15"),
        warehouse_id=yg_wh.warehouse_id,
        worker_class=yg_city.workshops[0].worker_class,
        max_workers=10,
        active_workers=10,
        is_mothballed=False,
        output_good_id="silk_fabric",
        full_output_qty=Quantity.from_whole(3, qs),
        full_input_demands=(("raw_silk", Quantity.from_whole(5, qs)),),
    )
    yg_city._workshops = yg_city._workshops + (ws_test,)  # noqa: SLF001

    plan_after = compute_auto_route_stop_plan(
        fleet=fl,
        auto_route=route,
        stop_index=1,
        market=yg_city.market,
        player_warehouse=yg_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert plan_after["action_plans"][0]["target_stock_raw"] == 90 * qs
    assert "18 日原料水位" in plan_after["action_plans"][0]["reason_zh"]
    # 確認上游 A 港買入配額也隨下游工坊缺口自動放大
    plan_src_after = compute_auto_route_stop_plan(
        fleet=fl,
        auto_route=route,
        stop_index=0,
        market=nb_city.market,
        player_warehouse=world.get_player_warehouse("ningbo", "player_g15"),
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert plan_src_after["action_plans"][0]["est_qty_raw"] > 0
    assert "自家商棧缺口 90 件" in plan_src_after["action_plans"][0]["reason_zh"]


def test_g15_scene_c_strict_market_vs_warehouse_split_no_mis_sell():
    """場景 C：途經中繼港執行 AUTO 市集賣出時 100% 保留運往 B 港自家工坊的原料不誤賣。"""
    from silver_sim.auto_route import (
        ACTION_MODE_AUTO,
        compute_auto_route_stop_plan,
        execute_player_auto_route_at_port,
    )
    from silver_sim.simulation import WorkshopState

    built = _build_g15_real_world("hongkong", "500000")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g15_f1")
    qs = world.config.qty_scale
    p_acct = AccountId(AccountType.PLAYER, "player_g15")

    # 給 B 港（yuegang）開商棧＋消耗 timber（日耗 2 件 -> 18 日目標 36 件）的工坊，現存 6 件 -> 缺口 30 件
    yg_city = world.get_city("yuegang")
    yg_wh = yg_city.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "yuegang", "player_g15")
    )
    yg_city.market.buy_from_city(
        round_index=1,
        buyer_account=p_acct,
        good_id="timber",
        quantity=Quantity.from_whole(6, qs),
        buyer_warehouse=yg_wh,
        fleet_id=None,
    )
    ws_tim = WorkshopState(
        workshop_id="p_ws_g15_tim",
        owner_account=p_acct,
        warehouse_id=yg_wh.warehouse_id,
        worker_class=yg_city.workshops[0].worker_class,
        max_workers=10,
        active_workers=10,
        is_mothballed=False,
        output_good_id="bricks",
        full_output_qty=Quantity.from_whole(2, qs),
        full_input_demands=(("timber", Quantity.from_whole(2, qs)),),
    )
    yg_city._workshops = yg_city._workshops + (ws_tim,)  # noqa: SLF001
    # 船隊裝載 30 件 timber（全數要運往 yuegang 自家工坊）
    hk_city = world.get_city("hongkong")
    world.player_buy_for_fleet(
        fleet_id="p_g15_f1",
        good_id="timber",
        quantity=Quantity.from_whole(30, qs),
    )

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="hongkong",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="timber",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="yuegang",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                        good_id="timber",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
        smart_hold_reserve=True,
    )
    world.set_player_auto_route("p_g15_f1", route)
    plan_hk = compute_auto_route_stop_plan(
        fleet=fl,
        auto_route=route,
        stop_index=0,
        market=hk_city.market,
        player_warehouse=world.get_player_warehouse("hongkong", "player_g15"),
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert plan_hk["reserved_for_warehouse"]["timber"] == 30 * qs
    assert plan_hk["action_plans"][0]["est_qty_raw"] == 0

    recs, _ = execute_player_auto_route_at_port(
        fleet=fl,
        auto_route=route,
        market=hk_city.market,
        player_warehouse=world.get_player_warehouse("hongkong", "player_g15"),
        ledger=world.ledger,
        round_index=1,
        current_tick=world.current_tick,
        port_min_stay_ticks=world.config.port_min_stay_ticks,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        hull_repair_manager=world.hull_repair_manager,
        world_ref=world,
    )
    assert sum(r.executed_qty.raw for r in recs) == 0
    assert fl.cargo_hold.quantity_of("timber").raw == 30 * qs


def test_g15_scene_d_fog_of_war_no_leak_and_legacy_migration():
    """場景 D：observed_tick == 0 未探明外港不洩漏真實庫存；舊格式無 mode 字典無損遷移。"""
    from silver_sim.auto_route import (
        ACTION_MODE_AUTO,
        ACTION_MODE_FIXED,
        ACTION_MODE_FULL,
        compute_auto_route_stop_plan,
        migrate_legacy_action_dict,
    )

    built = _build_g15_real_world("ningbo", "500000")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g15_f1")
    qs = world.config.qty_scale

    # 清空玩家對 batavia 的情報快照，模擬 observed_tick == 0 未探明外港
    hook = world.intel_sync_hook
    assert hook is not None
    p_key = f"player:player_g15"
    if p_key in hook._owner_ledgers:  # noqa: SLF001
        hook._owner_ledgers[p_key].pop("batavia", None)  # noqa: SLF001
    # 即使在暗中改動 batavia 真實庫存，未探明港的 AUTO 計算也不得改變
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="ningbo",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="tea",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
            AutoRouteStop(
                port_id="batavia",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="tea",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
        smart_hold_reserve=False,
    )
    nb_city = world.get_city("ningbo")
    plan1 = compute_auto_route_stop_plan(
        fleet=fl,
        auto_route=route,
        stop_index=0,
        market=nb_city.market,
        player_warehouse=world.get_player_warehouse("ningbo", "player_g15"),
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert plan1["action_plans"][0]["fog_tier"] == "fog"
    assert plan1["action_plans"][0]["est_qty_units"] <= 10
    assert "未探明港採保守試探配額 10 件" in plan1["action_plans"][0]["reason_zh"]

    # 舊格式動作遷移驗證
    m_unlim = migrate_legacy_action_dict({"action_type": "buy_from_market", "good_id": "tea", "unlimited_qty": True})
    assert m_unlim["mode"] == ACTION_MODE_FULL
    m_fixed = migrate_legacy_action_dict({"action_type": "buy_from_market", "good_id": "tea", "quantity_raw": 12 * qs})
    assert m_fixed["mode"] == ACTION_MODE_FIXED
    assert m_fixed["fixed_qty_raw"] == 12 * qs
    m_fill = migrate_legacy_action_dict({"action_type": "unload_to_warehouse", "good_id": "timber", "fill_up_to_qty_raw": 50 * qs})
    assert m_fill["mode"] == ACTION_MODE_AUTO
    assert m_fill["target_stock_raw"] == 50 * qs


def _build_g21_world(home_port: str = "hongkong", ship_type: str = "niaochuan", cash_str: str = "500000"):
    from pathlib import Path
    from silver_sim.world_data import build_world_from_data, load_world_data

    bundle = load_world_data(Path(__file__).resolve().parents[1] / "data")
    built = build_world_from_data(
        bundle,
        seed_override=12345,
        broker_intel_enabled_override=True,
    )
    world = built.world
    player_acct = AccountId(AccountType.PLAYER, "player_g21")
    world.ledger.register_account(
        player_acct, Money.from_whole(int(cash_str), world.ledger.money_scale)
    )
    spec = built.ship_types[ship_type]
    ship = Ship(ship_id="p_g21_s1", ship_type=spec, crew_count=spec.min_crew)
    world.fleet_registry.create_fleet(
        "p_g21_f1",
        owner_account=player_acct,
        port_id=home_port,
        ships=(ship,),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    city_home = world.get_city(home_port)
    city_home.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, home_port, "player_g21")
    )
    return bundle, built, player_acct


def _reveal_port_g21(world, player_acct: AccountId, port_id: str, tick_val: int = 1) -> None:
    hook = world.intel_sync_hook
    assert hook is not None
    fl = world.fleet_registry.get_fleet("p_g21_f1")
    hook.on_fleet_arrival(world, fl, port_id, tick_val)


def test_g21_12port_no_truncation_and_smart_hold_35_cap():
    """G21：① 12 港全勾買賣不再因中途 BUY 截斷視野；③ 智慧留艙 35% 封頂並扣除沿途 expected_freed_slots。"""
    from silver_sim.auto_route import ACTION_MODE_AUTO, compute_auto_route_stop_plan

    bundle, built, p_acct = _build_g21_world("hongkong", "niaochuan")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g21_f1")
    qs = world.config.qty_scale
    ar = world.auto_route_rules
    assert ar["smart_hold_max_reserve_pct"] == 20
    assert ar["sell_hold_for_better_port_min_gain_bps"] == 2500
    assert ar["sell_hold_lookahead_max_stops"] == 2
    assert ar["buy_min_profit_margin_bps"] == 300

    ports_12 = [
        "hongkong", "yuegang", "ningbo", "dengzhou", "busan", "nagasaki",
        "sakai", "naha", "anping", "manila", "hoian", "yazhou",
    ]
    for pid in ports_12:
        _reveal_port_g21(world, p_acct, pid, 1)

    goods_7 = ["tea", "raw_silk", "silk", "porcelain", "sugar", "salt", "rice"]
    stops = []
    for pid in ports_12:
        acts = [AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, g, mode=ACTION_MODE_AUTO) for g in goods_7]
        acts += [AutoRouteAction(AutoRouteActionType.BUY_FROM_MARKET, g, mode=ACTION_MODE_AUTO) for g in goods_7]
        stops.append(AutoRouteStop(port_id=pid, actions=tuple(acts)))
    route = PlayerAutoRoute(stops=tuple(stops), sea_chart=world.sea_chart, smart_hold_reserve=True)
    world.set_player_auto_route("p_g21_f1", route)
    hk_mkt = world.get_city("hongkong").market
    hk_wh = world.get_player_warehouse("hongkong", "player_g21")

    plan_on = compute_auto_route_stop_plan(
        fleet=fl, auto_route=route, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )
    usable = plan_on["usable_slots"]
    assert plan_on["effective_reserve_slots"] <= (usable * 20) // 100
    assert plan_on["cur_stop_auto_slot_cap"] >= (usable * 80) // 100
    assert any(
        ap["action_type"] == AutoRouteActionType.BUY_FROM_MARKET.value and ap["target_port_id"] != ""
        for ap in plan_on["action_plans"]
    )

    # 裝上 20 件米（將在下一站賣出），expected_freed_slots > 0 並折抵留艙
    world.player_buy_for_fleet(fleet_id="p_g21_f1", good_id="rice", quantity=Quantity.from_whole(20, qs))
    plan_freed = compute_auto_route_stop_plan(
        fleet=fl, auto_route=route, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )
    assert plan_freed["expected_freed_slots"] > 0

    # 關閉智慧留艙時 100% 開放剩餘可用艙容
    route_off = PlayerAutoRoute(stops=tuple(stops), sea_chart=world.sea_chart, smart_hold_reserve=False)
    plan_off = compute_auto_route_stop_plan(
        fleet=fl, auto_route=route_off, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )
    assert plan_off["effective_reserve_slots"] == 0
    assert plan_off["cur_stop_auto_slot_cap"] < plan_off["total_slots"]  # 已裝 20 件米


def test_g21_greedy_profit_priority_and_workshop_tier0():
    """G21：② 每格淨利由高到低貪婪裝滿，且第一優先保護自家工坊原料缺口（Tier 0）。"""
    from silver_sim.auto_route import ACTION_MODE_AUTO, compute_auto_route_stop_plan
    from silver_sim.simulation import WorkshopState

    _, built, p_acct = _build_g21_world("ningbo", "niaochuan")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g21_f1")
    qs = world.config.qty_scale
    yg_city = world.get_city("yuegang")
    yg_wh = yg_city.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "yuegang", "player_g21")
    )
    _reveal_port_g21(world, p_acct, "yuegang", 1)

    ws_in = WorkshopState(
        workshop_id="p_ws_g21_silk", owner_account=p_acct, warehouse_id=yg_wh.warehouse_id,
        worker_class=yg_city.workshops[0].worker_class, max_workers=10, active_workers=10,
        is_mothballed=False, output_good_id="silk",
        full_output_qty=Quantity.from_whole(6, qs),
        full_input_demands=(("raw_silk", Quantity.from_whole(10, qs)),),
    )
    yg_city._workshops = yg_city._workshops + (ws_in,)  # noqa: SLF001

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="ningbo",
                actions=(
                    AutoRouteAction(AutoRouteActionType.BUY_FROM_MARKET, "tea", mode=ACTION_MODE_AUTO),
                    AutoRouteAction(AutoRouteActionType.BUY_FROM_MARKET, "raw_silk", mode=ACTION_MODE_AUTO),
                ),
            ),
            AutoRouteStop(
                port_id="yuegang",
                actions=(
                    AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, "tea", mode=ACTION_MODE_AUTO),
                    AutoRouteAction(AutoRouteActionType.UNLOAD_TO_WAREHOUSE, "raw_silk", mode=ACTION_MODE_AUTO),
                ),
            ),
        ),
        sea_chart=world.sea_chart, smart_hold_reserve=False,
    )
    plan = compute_auto_route_stop_plan(
        fleet=fl, auto_route=route, stop_index=0, market=world.get_city("ningbo").market,
        player_warehouse=world.get_player_warehouse("ningbo", "player_g21"),
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )
    assert plan["greedy_buy_order"][0] == 1
    assert plan["action_plans"][1]["priority_tier"] == 0
    assert plan["action_plans"][1]["est_qty_raw"] > 0


def test_g21_cross_stop_sell_hold_and_fog_isolation():
    """G21：④ 15% 跨站惜售僅對 AUTO 觸發，FULL/FIXED 不觸發，且嚴守三級迷霧不偷看未探明港。"""
    from silver_sim.auto_route import (
        ACTION_MODE_AUTO, ACTION_MODE_FIXED, ACTION_MODE_FULL, compute_auto_route_stop_plan,
    )

    _, built, p_acct = _build_g21_world("hongkong", "niaochuan")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g21_f1")
    qs = world.config.qty_scale
    world.player_buy_for_fleet(fleet_id="p_g21_f1", good_id="tea", quantity=Quantity.from_whole(10, qs))
    _reveal_port_g21(world, p_acct, "sakai", 1)

    # 將玩家對 sakai 的延遲情報 tea 庫存設為 0（模擬已知缺貨高價港）
    hook = world.intel_sync_hook
    assert hook is not None
    snaps = hook.owner_ledger_snapshot(p_acct)
    sk_snap = snaps["sakai"]
    new_sbg = dict(sk_snap.stocks_by_good)
    new_sbg["tea"] = Quantity.zero(qs)
    object.__setattr__(sk_snap, "stocks_by_good", new_sbg)

    hk_mkt = world.get_city("hongkong").market
    hk_wh = world.get_player_warehouse("hongkong", "player_g21")
    stop_dst = AutoRouteStop("sakai", (AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, "tea", mode=ACTION_MODE_AUTO),))

    r_auto = PlayerAutoRoute(
        stops=(AutoRouteStop("hongkong", (AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, "tea", mode=ACTION_MODE_AUTO),)), stop_dst),
        sea_chart=world.sea_chart, smart_hold_reserve=False,
    )
    p_auto = compute_auto_route_stop_plan(
        fleet=fl, auto_route=r_auto, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )["action_plans"][0]
    assert p_auto["est_qty_raw"] == 0
    assert p_auto["hold_for_port_id"] == "sakai"
    assert p_auto["hold_gain_pct"] >= 15

    # FULL / FIXED 不觸發惜售
    for m_chk in (ACTION_MODE_FULL, ACTION_MODE_FIXED):
        act_s = AutoRouteAction(
            AutoRouteActionType.SELL_TO_MARKET, "tea", mode=m_chk,
            fixed_qty_raw=5 * qs if m_chk == ACTION_MODE_FIXED else 0,
        )
        r_m = PlayerAutoRoute(
            stops=(AutoRouteStop("hongkong", (act_s,)), stop_dst),
            sea_chart=world.sea_chart, smart_hold_reserve=False,
        )
        pm = compute_auto_route_stop_plan(
            fleet=fl, auto_route=r_m, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
            per_good_spaces=world.config.per_good_cargo_spaces,
            default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
        )["action_plans"][0]
        assert pm["est_qty_raw"] > 0
        assert pm["hold_for_port_id"] == ""

    # 清除 sakai 情報模擬迷霧 (observed_tick == 0)，嚴禁偷看觸發惜售
    p_key = "player:player_g21"
    hook._owner_ledgers[p_key].pop("sakai", None)  # noqa: SLF001
    p_fog = compute_auto_route_stop_plan(
        fleet=fl, auto_route=r_auto, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )["action_plans"][0]
    assert p_fog["hold_for_port_id"] == ""


def test_g21_niaochuan_12port_60day_profit_benchmark():
    """G21：⑤ G19 5× 基線下 1 艘鳥船（100 格）× 12 城全自動買賣實跑 60 天基準驗證。"""
    from silver_sim.auto_route import ACTION_MODE_AUTO

    bundle, built, p_acct = _build_g21_world("hongkong", "niaochuan")
    world = built.world
    fl = world.fleet_registry.get_fleet("p_g21_f1")
    ports_12 = [
        "hongkong", "yuegang", "ningbo", "dengzhou", "busan", "nagasaki",
        "sakai", "naha", "anping", "manila", "hoian", "yazhou",
    ]
    all_goods = sorted(g.good_id for g in bundle.goods if getattr(g, "enabled", True))
    stops = []
    for pid in ports_12:
        # G43-P1 修正後未勾保本之 AUTO 賣出允許止損；G21 基準原測試語意依賴 0% 保本底線，故顯式開啟 protect_cost_basis=True
        acts = [AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, g, mode=ACTION_MODE_AUTO, protect_cost_basis=True, min_margin_bps=0) for g in all_goods]
        acts += [AutoRouteAction(AutoRouteActionType.BUY_FROM_MARKET, g, mode=ACTION_MODE_AUTO) for g in all_goods]
        stops.append(AutoRouteStop(port_id=pid, actions=tuple(acts)))
    route = PlayerAutoRoute(stops=tuple(stops), sea_chart=world.sea_chart, smart_hold_reserve=True)
    world.set_player_auto_route("p_g21_f1", route)

    total_cap = float(fl.total_cargo_capacity)
    fill_samples = []
    last_port = fl.current_port_id
    for _ in range(60 * 24):
        world.advance_tick()
        if fl.status.value == "sailing" and last_port is not None:
            used = float(fl.cargo_hold.used_cargo_space(
                per_good_spaces=world.config.per_good_cargo_spaces,
                default_space=world.config.default_good_cargo_space,
            ))
            fill_samples.append(used / total_cap * 100.0)
            last_port = None
        elif fl.status.value == "docked":
            last_port = fl.current_port_id
    avg_fill = sum(fill_samples) / len(fill_samples)
    net_pnl_silver = route.route_pnl_bucket["operating_net_profit_raw"] / world.config.money_scale
    assert avg_fill >= 69.0
    assert net_pnl_silver >= 3500.0
    assert world.ledger.verify_conservation().imbalance.raw == 0


def test_g43_auto_sell_protect_cost_basis_dual_path():
    """G43-P1：AUTO 賣出未勾保本允許低於成本價止損出清；勾選保本則阻擋虧損賣出。"""
    from silver_sim.auto_route import (
        ACTION_MODE_AUTO,
        compute_auto_route_stop_plan,
        execute_player_auto_route_at_port,
    )

    bundle, built, _p_acct = _build_g21_world("hongkong", "niaochuan")
    world = built.world
    qs = world.config.qty_scale
    fl = world.fleet_registry.get_fleet("p_g21_f1")
    hk_city = world.get_city("hongkong")
    hk_mkt = hk_city.market
    hk_wh = world.get_player_warehouse("hongkong", "player_g21")

    # 同港買入後立即賣回（含買賣價差與貿易稅），天然低於含稅持倉均價，必屬虧損止損情境
    buy_qty = Quantity.from_whole(10, qs)
    ok_buy = world.player_buy_for_fleet(fleet_id="p_g21_f1", good_id="tea", quantity=buy_qty)
    assert ok_buy
    assert fl.cargo_hold.quantity_of("tea").raw == 10 * qs

    route_prot = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="hongkong",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="tea",
                        mode=ACTION_MODE_AUTO,
                        protect_cost_basis=True,
                        min_margin_bps=0,
                    ),
                ),
            ),
            AutoRouteStop(port_id="sakai", actions=()),
        ),
        sea_chart=world.sea_chart,
        smart_hold_reserve=False,
    )
    plan_prot = compute_auto_route_stop_plan(
        fleet=fl, auto_route=route_prot, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )["action_plans"][0]
    assert plan_prot["est_qty_raw"] == 0, f"protect_cost_basis=True should block loss sell, got {plan_prot}"
    assert "保本" in plan_prot["reason_zh"]

    route_loss = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id="hongkong",
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id="tea",
                        mode=ACTION_MODE_AUTO,
                        protect_cost_basis=False,
                        min_margin_bps=0,
                    ),
                ),
            ),
            AutoRouteStop(port_id="sakai", actions=()),
        ),
        sea_chart=world.sea_chart,
        smart_hold_reserve=False,
    )
    plan_loss = compute_auto_route_stop_plan(
        fleet=fl, auto_route=route_loss, stop_index=0, market=hk_mkt, player_warehouse=hk_wh,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space, world_ref=world,
    )["action_plans"][0]
    assert plan_loss["est_qty_raw"] > 0, f"protect_cost_basis=False should allow stop-loss sell, got {plan_loss}"
    assert "止損" in plan_loss["reason_zh"]

    def _sell_cb(f, g, q, px):
        rep = world.sell_fleet_cargo_at_port(
            fleet_id=f.fleet_id,
            good_id=g,
            quantity=q,
            min_marginal_price=px,
        )
        return rep.total_sold_qty, rep.total_net_cash_delta

    recs_prot, _ = execute_player_auto_route_at_port(
        fleet=fl, auto_route=route_prot, market=hk_mkt, player_warehouse=hk_wh,
        ledger=world.ledger, round_index=1, current_tick=world.current_tick,
        port_min_stay_ticks=world.config.port_min_stay_ticks,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        hull_repair_manager=world.hull_repair_manager, world_ref=world,
        sell_unified=_sell_cb,
    )
    assert recs_prot[0].executed_qty.raw == 0

    recs_loss, _ = execute_player_auto_route_at_port(
        fleet=fl, auto_route=route_loss, market=hk_mkt, player_warehouse=hk_wh,
        ledger=world.ledger, round_index=1, current_tick=world.current_tick,
        port_min_stay_ticks=world.config.port_min_stay_ticks,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        hull_repair_manager=world.hull_repair_manager, world_ref=world,
        sell_unified=_sell_cb,
    )
    assert recs_loss[0].executed_qty.raw > 0
    assert world.ledger.verify_conservation().imbalance.raw == 0
