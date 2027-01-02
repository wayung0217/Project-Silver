"""G43-P3 雙核防卡死保護、連續 N 圈自動止損／卸棧與零浮點規則驗證測試。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path

from silver_sim.auto_route import (
    ACTION_MODE_FIXED,
    STALLED_ACTION_DROP_COST_FLOOR,
    STALLED_ACTION_UNLOAD_TO_WAREHOUSE,
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import FleetStatus
from silver_sim.ledger import AccountId, AccountType, ExpenseNature, MoneyFlowCategory, TransferSpec
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent


def _load_built_world(seed: int = 2026):
    bundle = load_world_data(REPO_ROOT / "data")
    built = build_world_from_data(bundle, seed_override=seed)
    return bundle, built


def test_economy_rules_emergency_relief_zero_float_and_metadata() -> None:
    def _reject_float(raw: str) -> None:
        raise AssertionError(f"JSON 禁止浮點數: {raw}")

    raw_text = (REPO_ROOT / "data" / "economy_rules.json").read_text(encoding="utf-8")
    data = json.loads(raw_text, parse_float=_reject_float)
    assert "emergency_relief" in data
    er = data["emergency_relief"]
    assert er["enabled"] is True
    assert isinstance(er["cooldown_days"], int)
    assert isinstance(er["max_grants_per_player"], int)
    assert isinstance(er["standing_floor_points"], int)
    assert isinstance(er["permit_relief_standing_grant_points"], int)
    assert isinstance(er["permit_relief_cooldown_days"], int)
    assert isinstance(er["max_permit_grants_per_circle"], int)
    assert data["auto_route"]["default_stalled_loops_stop_loss_threshold"] == 0

    pm = data["parameter_metadata"]
    for key in [
        "auto_route.default_stalled_loops_stop_loss_threshold",
        "emergency_relief.enabled",
        "emergency_relief.low_cash_threshold_taels",
        "emergency_relief.relief_stipend_taels",
        "emergency_relief.cooldown_days",
        "emergency_relief.max_grants_per_player",
        "emergency_relief.standing_floor_points",
        "emergency_relief.permit_relief_standing_grant_points",
        "emergency_relief.permit_relief_cooldown_days",
        "emergency_relief.max_permit_grants_per_circle",
    ]:
        assert key in pm, f"缺少 parameter_metadata: {key}"


def test_autoroute_stalled_loop_stop_loss_drop_cost_floor() -> None:
    bundle, built = _load_built_world()
    world = built.world
    player_acct = AccountId(AccountType.PLAYER, "player")
    city_ids = sorted(world.list_city_ids())
    p_a, p_b = city_ids[0], city_ids[1]

    # 取得玩家船隊；若無則取任一船隊驗證止損演算法
    fleets = [f for f in world.fleet_registry.list_fleets() if f.owner_account == player_acct]
    fleet = fleets[0] if fleets else next(iter(world.fleet_registry.list_fleets()))
    qty_scale = world.config.qty_scale
    money_scale = world.config.money_scale
    city_b = world.get_city(p_b)
    good_id = sorted(city_b.tracked_goods)[0]
    fleet.cargo_hold.deposit_with_total_cost(
        good_id,
        Quantity(raw=5 * qty_scale, scale=qty_scale),
        Money(raw=5 * 999 * money_scale, scale=money_scale),
    )

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id=p_a, actions=()),
            AutoRouteStop(
                port_id=p_b,
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id=good_id,
                        mode=ACTION_MODE_FIXED,
                        fixed_qty_raw=5 * qty_scale,
                        protect_cost_basis=True,
                        price_limit=Fraction(999, 1),
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
        start_stop_index=1,
        stalled_loops_stop_loss_threshold=2,
        stalled_loops_action=STALLED_ACTION_DROP_COST_FLOOR,
    )
    assert route.has_stage4_features is True
    assert route.stop_loss_active is False

    # 第 1 圈載貨未賣出 -> 計數 1，尚不觸發止損
    route.complete_loop_check(p_b, 10, 1, has_cargo=True)
    assert route.consecutive_stalled_sell_loops == 1
    assert route.stop_loss_active is False

    # 第 2 圈仍未賣出 -> 觸發止損
    route.complete_loop_check(p_b, 20, 2, has_cargo=True)
    assert route.consecutive_stalled_sell_loops == 2
    assert route.stop_loss_active is True
    assert route.stop_loss_triggered_count == 1

    # 執行賣出時應繞過成本保護與 999 限價成功清倉
    fleet._status = FleetStatus.DOCKED
    fleet._current_port_id = p_b
    fleet.set_dock_timing_state(arrived_tick=20, repair_complete_tick=0, min_depart_tick_floor=0)
    records, _next_port = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=city_b.market,
        player_warehouse=None,
        ledger=world.ledger,
        round_index=2,
        current_tick=25,
        port_min_stay_ticks=0,
        per_good_spaces={good_id: Fraction(1, 1)},
        default_good_cargo_space=Fraction(1, 1),
    )
    assert records
    sold_qty = sum(r.executed_qty.raw for r in records if r.action_type is AutoRouteActionType.SELL_TO_MARKET)
    assert sold_qty == 5 * qty_scale
    # execute_player_auto_route_at_port 於終點站完成圈尾檢查，有成交賣出後會自動重置止損狀態
    assert route.consecutive_stalled_sell_loops == 0
    assert route.stop_loss_active is False


def test_autoroute_stalled_loop_stop_loss_unload_to_warehouse_conserved() -> None:
    _bundle, built = _load_built_world()
    world = built.world
    city_ids = sorted(world.list_city_ids())
    p_a, p_b = city_ids[0], city_ids[1]
    fleet = next(iter(world.fleet_registry.list_fleets()))
    qty_scale = world.config.qty_scale
    money_scale = world.config.money_scale
    city_b = world.get_city(p_b)
    good_id = sorted(city_b.tracked_goods)[0]

    wh_owner_type = (
        WarehouseOwnerType.PLAYER
        if fleet.owner_account.account_type is AccountType.PLAYER
        else WarehouseOwnerType.TRADER
    )
    wh_id = WarehouseId(
        owner_type=wh_owner_type,
        city_id=p_b,
        owner_id=fleet.owner_account.entity_id,
    )
    before_wh = Warehouse(
        wh_id,
        qty_scale=qty_scale,
        money_scale=money_scale,
    )
    move_raw = 4 * qty_scale
    fleet.cargo_hold.deposit_with_total_cost(
        good_id,
        Quantity(raw=move_raw, scale=qty_scale),
        Money(raw=4 * 50 * money_scale, scale=money_scale),
    )
    before_total = fleet.cargo_hold.quantity_of(good_id).raw + before_wh.quantity_of(good_id).raw

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id=p_a, actions=()),
            AutoRouteStop(
                port_id=p_b,
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.SELL_TO_MARKET,
                        good_id=good_id,
                        mode=ACTION_MODE_FIXED,
                        fixed_qty_raw=move_raw,
                        protect_cost_basis=True,
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
        start_stop_index=1,
        stalled_loops_stop_loss_threshold=1,
        stalled_loops_action=STALLED_ACTION_UNLOAD_TO_WAREHOUSE,
    )
    route.complete_loop_check(p_b, 10, 1, has_cargo=True)
    assert route.stop_loss_active is True

    fleet._status = FleetStatus.DOCKED
    fleet._current_port_id = p_b
    fleet.set_dock_timing_state(arrived_tick=10, repair_complete_tick=0, min_depart_tick_floor=0)
    records, _next_port = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=city_b.market,
        player_warehouse=before_wh,
        ledger=world.ledger,
        round_index=1,
        current_tick=15,
        port_min_stay_ticks=0,
        per_good_spaces={good_id: Fraction(1, 1)},
        default_good_cargo_space=Fraction(1, 1),
    )
    assert any(r.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE for r in records)
    after_total = fleet.cargo_hold.quantity_of(good_id).raw + before_wh.quantity_of(good_id).raw
    assert after_total == before_total
    assert route.stop_loss_active is False
    assert route.consecutive_stalled_sell_loops == 0


def test_emergency_cash_and_permit_relief_conserved_and_saveload_compat() -> None:
    _bundle, built = _load_built_world()
    world = built.world
    ledger = world.ledger
    m_scale = world.config.money_scale
    player_acct = AccountId(AccountType.PLAYER, "player")
    if player_acct not in set(ledger.list_accounts()):
        ledger.register_account(player_acct, Money(raw=0, scale=m_scale))

    city_id = sorted(world.list_city_ids())[0]
    pg = world.polity_governance
    circle_id = pg.circle_of_city(city_id) if pg is not None else ""
    gov_acct = AccountId(AccountType.GOV, circle_id)

    # 先確認未達危機條件時拒絕救濟
    ship_count = sum(len(f.ships) for f in world.fleet_registry.list_fleets() if f.owner_account == player_acct)
    if ledger.balance_of(player_acct).raw >= 0 and ship_count > 0:
        st_healthy = world.get_emergency_relief_status(player_acct, city_id)
        assert st_healthy["in_crisis"] is False
        rej = world.execute_emergency_cash_relief(player_acct, city_id)
        assert rej["ok"] is False

    # 強制讓玩家陷入負現金危機（合法轉帳至火星池，不破壞守恆）
    cur_bal = ledger.balance_of(player_acct).raw
    drain_raw = max(0, cur_bal) + 500 * m_scale
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.CREW_WAGE,
            from_account=player_acct,
            to_account=AccountId(AccountType.MARS_POOL, "MARS_POOL"),
            amount=Money(raw=drain_raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_drain_for_crisis",
        ),
    )
    assert ledger.balance_of(player_acct).raw < 0

    # 清空公庫時不得憑空印銀
    st_empty = world.get_emergency_relief_status(player_acct, city_id)
    assert st_empty["in_crisis"] is True
    if st_empty["available_pool_raw"] == 0:
        r_empty = world.execute_emergency_cash_relief(player_acct, city_id)
        assert r_empty["ok"] is False
        assert r_empty["error"] == "official_funds_empty"

    # 測試用：透過嚴格合法雙邊記帳鏈（MARS_POOL -> CITY_TREASURY -> GOV）模擬公庫已有稅收
    mars = AccountId(AccountType.MARS_POOL, "MARS_POOL")
    treasury_acct = AccountId(AccountType.CITY_TREASURY, city_id)
    fund_raw = 1500 * m_scale
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=mars,
            to_account=treasury_acct,
            amount=Money(raw=fund_raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_seed_treasury",
        ),
    )
    ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.TREASURY_TRIBUTE,
            from_account=treasury_acct,
            to_account=gov_acct,
            amount=Money(raw=fund_raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_seed_gov_treasury",
        ),
    )

    before_gov = ledger.balance_of(gov_acct).raw
    before_player = ledger.balance_of(player_acct).raw
    r_ok = world.execute_emergency_cash_relief(player_acct, city_id)
    assert r_ok["ok"] is True
    paid_raw = int(r_ok["paid_raw"])
    assert 0 < paid_raw <= 2000 * m_scale
    assert ledger.balance_of(player_acct).raw == before_player + paid_raw
    assert ledger.balance_of(gov_acct).raw <= before_gov

    # 驗證五方白銀守恆誤差 == 0 raw
    cons = ledger.verify_conservation()
    assert cons.imbalance.raw == 0

    # 冷卻中拒絕重複請領
    r_cd = world.execute_emergency_cash_relief(player_acct, city_id)
    assert r_cd["ok"] is False
    assert r_cd["error"] == "cooldown_active"

    # 緊急商引救濟測試
    if pg is not None and pg.enabled:
        cur_pts = pg.standing_points(player_acct, circle_id)
        if cur_pts > 0:
            pg.penalize_standing_points(city_id, player_acct, cur_pts)
        assert pg.standing_points(player_acct, circle_id) == 0
        pr_res = world.execute_emergency_permit_relief(player_acct, city_id)
        assert pr_res["ok"] is True
        assert int(pr_res["granted_points"]) == 15
        assert int(pr_res["new_standing_points"]) == 15

    # 存讀檔匯出／還原與舊存檔缺欄位（None）相容驗證
    exported = world.export_emergency_relief_state()
    assert exported["grants_used"] == 1
    assert exported["total_relief_paid_raw"] == paid_raw
    world.restore_emergency_relief_state(None)
    assert world.export_emergency_relief_state()["grants_used"] == 0
    world.restore_emergency_relief_state(exported)
    assert world.export_emergency_relief_state() == exported
