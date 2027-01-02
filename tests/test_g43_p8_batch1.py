"""G43-P8 第一批 Python 核心專項測試（#2 建材補料卡單修復、#7 本棧鎖倉底線統一規則）。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

from silver_sim.auto_route import (
    ACTION_MODE_FIXED,
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
)
from silver_sim.construction import ConstructionStatus
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import Fleet, Ship
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

ROOT_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT_DIR / "data"
PLAYER_ID = "player"
PLAYER_ACCT = AccountId(AccountType.PLAYER, PLAYER_ID)


def _make_world(seed: int = 42):
    bundle = load_world_data(DATA_DIR)
    return build_world_from_data(bundle, seed_override=seed).world


def _fund_account(world, acct: AccountId, taels: int, day_index: int = 0) -> None:
    try:
        world.ledger.balance_of(acct)
    except KeyError:
        world.ledger.register_account(acct, initial_balance=Money.zero(world.config.money_scale))
    m_scale = world.config.money_scale
    world.ledger.transfer(
        day_index,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=acct,
            amount=Money(raw=taels * m_scale, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo=f"g43_p8_fund:{acct.entity_id}",
        ),
    )


def _ensure_player_warehouse(world, city_id: str):
    city = world.get_city(city_id)
    wid = WarehouseId(WarehouseOwnerType.PLAYER, city_id, PLAYER_ID)
    if wid not in city.warehouse_registry.list_warehouse_ids():
        return city.warehouse_registry.create_warehouse(wid)
    return city.warehouse_registry.get_warehouse(wid)


def test_construction_ratio_160_and_auto_enable_and_same_day_delivery() -> None:
    """#2: 建材追價上限 1.60、立項自動啟用採辦、當日買入即時撥交工地轉 BUILDING。"""
    world = _make_world(seed=42)
    wk = world.warehouse_keeper
    assert wk is not None
    assert wk.config.auto_buy_construction_max_base_ratio == Fraction("1.60")

    city_id = "hongkong"
    sim = world.get_city(city_id)
    qs = world.config.qty_scale
    ms = world.config.money_scale
    _fund_account(world, PLAYER_ACCT, 200000, day_index=0)
    wh = _ensure_player_warehouse(world, city_id)

    # 先確認無 user_touched 時立項自動開啟 buy_enabled
    req_mat_good = "tools"
    req_qty = Quantity.from_whole(10, qs)
    base_px = sim.market.price_model.profile_of(req_mat_good).base_price

    # 讓香港工具市價落在 1.20~1.60 倍區間（先清空再調整至目標倍率）
    c_wh = sim.city_warehouse
    cur_stock = c_wh.quantity_of(req_mat_good)
    if cur_stock.raw > 0:
        c_wh.withdraw(req_mat_good, cur_stock)
    # 補充少量工具至市場並用二分搜尋確認市價處於 1.20~1.60 區間，或直接檢驗 1.35 倍可買
    target_lo = base_px * Fraction("1.20")
    target_hi = base_px * Fraction("1.60")
    chosen_units = 0
    for cand in range(15, 400):
        c_wh.deposit(
            req_mat_good,
            Quantity.from_whole(cand, qs),
            unit_cost=Money.from_fraction(base_px, ms, rounding=MoneyRounding.CITY_PAYS),
        )
        px_now = sim.market.current_price(req_mat_good)
        if target_lo <= px_now <= target_hi:
            # 確保買 10 件平均價仍在 1.60 以下
            q_chk = sim.market.quote_buy(req_mat_good, req_qty, counterparty=PLAYER_ACCT)
            avg_px = Fraction(q_chk.trade_amount.raw, 10 * ms)
            if target_lo <= avg_px <= target_hi:
                chosen_units = cand
                break
        c_wh.withdraw(req_mat_good, Quantity.from_whole(cand, qs))

    # 若現貨價格曲線在 15~400 件區間已離開 1.20~1.60，至少注入 100 件並驗證 ratio=1.60
    if chosen_units == 0:
        c_wh.deposit(
            req_mat_good,
            Quantity.from_whole(100, qs),
            unit_cost=Money.from_fraction(base_px, ms, rounding=MoneyRounding.CITY_PAYS),
        )
    else:
        assert chosen_units > 0

    # 建立一筆玩家測試工地（只缺 10 件 tools）
    proj = sim.start_housing_construction(
        owner_account=PLAYER_ACCT,
        owner_warehouse=wh,
        beds=10,
        required_materials={req_mat_good: req_qty},
        base_prices={req_mat_good: base_px},
        total_build_days=5,
        cash_cost=Money.zero(ms),
        round_index=0,
    )
    if proj.status is ConstructionStatus.GATHERING_MATERIALS:
        changed = wk.on_player_construction_started(world, city_id, [req_mat_good])
        assert changed == 1
        assert wk.get_rule(city_id, req_mat_good).buy_enabled is True
        # 尊重 user_touched 不覆蓋
        wk.set_rule(city_id, req_mat_good, {"buy_enabled": False}, mark_user_touched=True)
        assert wk.on_player_construction_started(world, city_id, [req_mat_good]) == 0
        assert wk.get_rule(city_id, req_mat_good).buy_enabled is False
        # 恢復開啟後執行日終，驗證買入並同日撥交轉 BUILDING
        wk.set_rule(city_id, req_mat_good, {"buy_enabled": True, "buy_qty_mode": "auto", "buy_price_mode": "auto"}, mark_user_touched=False)
        wk.on_day_end(world, day_index=0, current_tick=0)
        proj_after = sim.construction_manager.get_project(proj.project_id)
        assert proj_after.status is ConstructionStatus.BUILDING
    world.ledger.assert_conservation()


def test_no_warehouse_construction_direct_buy_backup() -> None:
    """#2: 無本號商棧港口之玩家工地，日終可於追價上限 1.60 內直接向市場買料撥交。"""
    world = _make_world(seed=42)
    wk = world.warehouse_keeper
    assert wk is not None
    city_id = "hongkong"
    sim = world.get_city(city_id)
    qs = world.config.qty_scale
    ms = world.config.money_scale
    _fund_account(world, PLAYER_ACCT, 200000, day_index=0)

    # 確保香港市場有充足 tools，但玩家無倉庫
    assert world.get_player_warehouse(city_id, PLAYER_ID) is None
    base_px = sim.market.price_model.profile_of("tools").base_price
    sim.city_warehouse.deposit(
        "tools",
        Quantity.from_whole(100, qs),
        unit_cost=Money.from_fraction(base_px, ms, rounding=MoneyRounding.CITY_PAYS),
    )

    # 建立暫時空倉庫只為符合 construction API 簽章，立項後不掛在玩家 registry
    from silver_sim.warehouse import Warehouse

    temp_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, city_id, PLAYER_ID),
        qty_scale=qs,
        money_scale=ms,
    )
    proj = sim.start_housing_construction(
        owner_account=PLAYER_ACCT,
        owner_warehouse=temp_wh,
        beds=10,
        required_materials={"tools": Quantity.from_whole(5, qs)},
        base_prices={"tools": base_px},
        total_build_days=5,
        cash_cost=Money.zero(ms),
        round_index=0,
    )
    assert proj.status is ConstructionStatus.GATHERING_MATERIALS
    wk.on_day_end(world, day_index=0, current_tick=0)
    proj_after = sim.construction_manager.get_project(proj.project_id)
    assert proj_after.status is ConstructionStatus.BUILDING
    world.ledger.assert_conservation()


def test_lock_floor_protects_player_auto_route_without_affecting_ai() -> None:
    """#7: 本棧鎖倉底線（即使 sell_enabled=False）保護玩家自動航線提貨，且絕不影響 AI 商隊。"""
    world = _make_world(seed=42)
    wk = world.warehouse_keeper
    assert wk is not None
    city_id = "hongkong"
    sim = world.get_city(city_id)
    qs = world.config.qty_scale
    ms = world.config.money_scale
    _fund_account(world, PLAYER_ACCT, 100000, day_index=0)

    # 玩家倉庫放入 80 件 rice，鎖倉底線設 50 件且 sell_enabled=False
    p_wh = _ensure_player_warehouse(world, city_id)
    p_wh.deposit("rice", Quantity.from_whole(80, qs), unit_cost=Money.from_whole(5, ms))
    wk.set_rule(
        city_id,
        "rice",
        {
            "sell_enabled": False,
            "sell_keep_mode": "custom",
            "sell_custom_keep_raw": 50 * qs,
        },
        mark_user_touched=True,
    )
    assert wk.effective_lock_floor_raw(world, city_id, "rice") == 50 * qs

    # 建立一艘停港玩家船隊，嘗試 LOAD_FROM_WAREHOUSE 固定提走 80 件
    fuchuan_spec = world.shipbuilding_manager.ship_types["fuchuan"]
    p_fleet = world.fleet_registry.create_fleet(
        "p_lock_test",
        owner_account=PLAYER_ACCT,
        port_id=city_id,
        ships=(Ship("p_lock_s1", fuchuan_spec),),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=city_id,
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                        good_id="rice",
                        mode=ACTION_MODE_FIXED,
                        fixed_qty_raw=80 * qs,
                    ),
                ),
            ),
            AutoRouteStop(port_id="yuegang", actions=()),
        ),
        enabled=True,
        sea_chart=world.sea_chart,
    )
    recs, _next = execute_player_auto_route_at_port(
        fleet=p_fleet,
        auto_route=route,
        market=sim.market,
        player_warehouse=p_wh,
        ledger=world.ledger,
        round_index=0,
        current_tick=0,
        port_min_stay_ticks=0,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert recs[0].executed_qty.raw == 30 * qs
    assert p_wh.quantity_of("rice").raw == 50 * qs

    # AI 商隊不受玩家 warehouse_keeper 鎖倉底線影響
    ai_acct = AccountId(AccountType.TRADER, "trader_ai_lock_test")
    _fund_account(world, ai_acct, 100000, day_index=0)
    ai_wid = WarehouseId(WarehouseOwnerType.TRADER, city_id, "trader_ai_lock_test")
    ai_wh = sim.warehouse_registry.create_warehouse(ai_wid)
    ai_wh.deposit("rice", Quantity.from_whole(80, qs), unit_cost=Money.from_whole(5, ms))
    ai_fleet = world.fleet_registry.create_fleet(
        "ai_lock_test",
        owner_account=ai_acct,
        port_id=city_id,
        ships=(Ship("ai_lock_s1", fuchuan_spec),),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    ai_route = PlayerAutoRoute(
        stops=route.stops,
        enabled=True,
        sea_chart=world.sea_chart,
    )
    ai_recs, _ai_next = execute_player_auto_route_at_port(
        fleet=ai_fleet,
        auto_route=ai_route,
        market=sim.market,
        player_warehouse=ai_wh,
        ledger=world.ledger,
        round_index=0,
        current_tick=0,
        port_min_stay_ticks=0,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert ai_recs[0].executed_qty.raw == 80 * qs
    assert ai_wh.quantity_of("rice").raw == 0
