"""G29 專項驗收測試：Greenfield First、孤兒專線即時解綁與獨立商首分紅公庫底線。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import Fleet, Ship
from silver_sim.ledger import AccountId, AccountType
from silver_sim.property_acquisition import VALUATION_BASIS_NAV_FLOOR
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _top_up_account(world, acct: AccountId, taels: int) -> None:
    m_scale = world.config.money_scale
    delta_raw = taels * m_scale
    new_init = Money(raw=world.ledger._initial_balances[acct].raw + delta_raw, scale=m_scale)  # noqa: SLF001
    new_bal = Money(raw=world.ledger._balances[acct].raw + delta_raw, scale=m_scale)  # noqa: SLF001
    world.ledger._initial_balances[acct] = new_init  # noqa: SLF001
    world.ledger._initial_balances_raw[acct] = new_init.raw  # noqa: SLF001
    world.ledger._balances[acct] = new_bal  # noqa: SLF001


def _grant_standing_tier(pg, acct: AccountId, city_id: str, min_tier: int) -> None:
    circle_id = pg.circle_of_city(city_id)
    pts_needed = pg.config.tier_thresholds_points[min_tier]
    cur_pts = pg.standing_points(acct, circle_id)
    if cur_pts < pts_needed:
        delta_raw = (pts_needed - cur_pts + 5) * pg.divisor_raw
        pg.record_contribution(city_id, acct, delta_raw, "market_trade")


def test_g29_config_keys_loaded() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    rtd = built.world.rival_tycoon_director
    pg = built.polity_governance
    assert rtd is not None
    assert rtd.config.prefer_greenfield_when_land_available is True
    assert rtd.config.opportunistic_mna_min_tier_when_land_available == 2
    assert rtd.config.use_active_workers_for_greenfield_check is True
    assert rtd.config.workshop_input_buffer_days == 2
    assert pg is not None
    assert pg.config.governor_dividend_treasury_floor == Fraction(5000, 1)


def test_g29_greenfield_first_blocks_t1_distressed_but_allows_t2_when_land_available() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    pg = built.polity_governance
    rtd = w.rival_tycoon_director
    assert rtd is not None and pg is not None

    rival_ids = list(rtd.active_rival_ids)
    buyer_id, seller_id = rival_ids[0], rival_ids[1]
    buyer_acct = built.trader_accounts[buyer_id]
    seller_acct = built.trader_accounts[seller_id]

    city_id = ""
    t1_ws = None
    t2_ws = None
    for cid in w.list_city_ids():
        sim_c = w.get_city(cid)
        if w.city_grid_of(cid) is None or not rtd._city_grid_has_buildable_plot(w, cid, "workshop"):  # noqa: SLF001
            continue
        c_t1 = next(
            (
                ws for ws in sim_c.workshops
                if ws.tier == 1
                and ws.output_good_id in ("salt", "tea")
                and ws.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
            ),
            None,
        )
        from silver_sim.rival_tycoon_director import PRIORITY_T2_T3_GOODS

        c_t2 = next(
            (
                ws for ws in sim_c.workshops
                if ws.tier >= 2
                and ws.output_good_id in PRIORITY_T2_T3_GOODS
                and ws.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
                and rtd._has_viable_input_supply(  # noqa: SLF001
                    world=w,
                    trader_id=buyer_id,
                    city_id=cid,
                    output_good_id=ws.output_good_id,
                    full_output_qty_raw=ws.full_output_qty.raw,
                    full_input_demands=ws.full_input_demands,
                    worker_class=ws.worker_class,
                    max_workers=ws.max_workers,
                    tier=ws.tier,
                    cash=Fraction(1_000_000, 1),
                )
            ),
            None,
        )
        if c_t1 is not None and c_t2 is not None:
            city_id = cid
            t1_ws = c_t1
            t2_ws = c_t2
            break
    assert city_id and t1_ws is not None and t2_ws is not None
    sim = w.get_city(city_id)

    _top_up_account(w, buyer_acct, 1_000_000)
    assert w.establish_trader_warehouse(trader_id=buyer_id, city_id=city_id, fee_raw=0)
    assert w.establish_trader_warehouse(trader_id=seller_id, city_id=city_id, fee_raw=0)
    _grant_standing_tier(pg, buyer_acct, city_id, 2)

    seller_wh = w.get_trader_warehouse(city_id, seller_id)
    assert seller_wh is not None

    # 僅讓 T1 工坊淪為不良資產 → 有空地時應拒絕在 distressed_only 抄底一階官坊／同行廠
    sim.transfer_workshop_ownership(
        workshop_id=t1_ws.workshop_id,
        new_owner_account=seller_acct,
        new_warehouse_id=seller_wh.warehouse_id,
        acquired_day=0,
    )
    sim.mothball_workshop(t1_ws.workshop_id, day=1)
    w._current_day = 100  # noqa: SLF001
    q1 = w.quote_workshop_acquisition(buyer_acct, city_id, t1_ws.workshop_id)
    assert q1.can_acquire and q1.valuation_basis == VALUATION_BASIS_NAV_FLOOR
    # 即使該港尚有其他 T2 nav_floor 可買，亦絕不得誤買 T1 不良資產
    rtd._try_acquire_property(w, buyer_id, [city_id], Fraction(900_000, 1), distressed_only=True)  # noqa: SLF001
    assert any(ws.workshop_id == t1_ws.workshop_id and ws.owner_account == seller_acct for ws in sim.workshops)
    for ws in sim.workshops:
        if ws.owner_account == buyer_acct:
            assert ws.tier >= 2

    # 讓全部現有 T2+ 轉為不可買（設給 seller 並留在冷卻期內），僅留 t1_ws 為可買 nav_floor → 必須回傳 False
    for ws in sim.workshops:
        if ws.tier >= 2 and ws.owner_account != buyer_acct:
            sim.transfer_workshop_ownership(
                workshop_id=ws.workshop_id,
                new_owner_account=seller_acct,
                new_warehouse_id=seller_wh.warehouse_id,
                acquired_day=99,
            )
    assert rtd._try_acquire_property(w, buyer_id, [city_id], Fraction(900_000, 1), distressed_only=True) is False  # noqa: SLF001

    # 讓 t2_ws 過冷卻並停工淪為不良資產 → 有空地時必須允許精準狙擊
    sim.transfer_workshop_ownership(
        workshop_id=t2_ws.workshop_id,
        new_owner_account=seller_acct,
        new_warehouse_id=seller_wh.warehouse_id,
        acquired_day=0,
    )
    sim.mothball_workshop(t2_ws.workshop_id, day=1)
    q2 = w.quote_workshop_acquisition(buyer_acct, city_id, t2_ws.workshop_id)
    assert q2.can_acquire and q2.valuation_basis == VALUATION_BASIS_NAV_FLOOR
    assert rtd._try_acquire_property(w, buyer_id, [city_id], Fraction(900_000, 1), distressed_only=True) is True  # noqa: SLF001
    assert any(ws.workshop_id == t2_ws.workshop_id and ws.owner_account == buyer_acct for ws in sim.workshops)
    assert rtd.telemetry["workshops_acquired_rival"] >= 1


def test_g29_workshop_loss_immediately_detaches_orphan_liner_and_frees_warehouse_surplus() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    pg = built.polity_governance
    rtd = w.rival_tycoon_director
    assert rtd is not None and pg is not None

    rival_ids = list(rtd.active_rival_ids)
    buyer_id, seller_id = rival_ids[0], rival_ids[1]
    buyer_acct = built.trader_accounts[buyer_id]
    seller_acct = built.trader_accounts[seller_id]

    city_id = ""
    target_ws = None
    for cid in w.list_city_ids():
        sim_c = w.get_city(cid)
        cand = next(
            (
                ws for ws in sim_c.workshops
                if ws.tier >= 2
                and ws.full_input_demands
                and ws.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
            ),
            None,
        )
        if cand is not None:
            city_id = cid
            target_ws = cand
            break
    assert city_id and target_ws is not None
    other_port = next(cid for cid in w.list_city_ids() if cid != city_id)
    sim = w.get_city(city_id)

    _top_up_account(w, buyer_acct, 1_000_000)
    assert w.establish_trader_warehouse(trader_id=buyer_id, city_id=city_id, fee_raw=0)
    assert w.establish_trader_warehouse(trader_id=seller_id, city_id=city_id, fee_raw=0)
    _grant_standing_tier(pg, buyer_acct, city_id, 2)

    seller_wh = w.get_trader_warehouse(city_id, seller_id)
    assert seller_wh is not None

    # 挑一座含原料需求之二階工坊過戶給 seller
    in_gid = target_ws.full_input_demands[0][0]
    out_gid = target_ws.output_good_id
    sim.transfer_workshop_ownership(
        workshop_id=target_ws.workshop_id,
        new_owner_account=seller_acct,
        new_warehouse_id=seller_wh.warehouse_id,
        acquired_day=0,
    )
    sim.mothball_workshop(target_ws.workshop_id, day=1)
    # 預放原料入原業主商棧
    q_scale = w.config.qty_scale
    deposit_q = Quantity(raw=20 * q_scale, scale=q_scale)
    seller_wh.deposit(in_gid, deposit_q, Money(raw=0, scale=w.config.money_scale))

    # 掛載一條綁定服務該工坊之 MerchantAutoRoute 專線給 seller
    seller_fleet = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == seller_acct)
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=other_port,
                actions=(
                    AutoRouteAction(action_type=AutoRouteActionType.SELL_TO_MARKET, good_id=out_gid),
                    AutoRouteAction(action_type=AutoRouteActionType.BUY_FROM_MARKET, good_id=in_gid),
                ),
            ),
            AutoRouteStop(
                port_id=city_id,
                actions=(
                    AutoRouteAction(action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE, good_id=in_gid),
                    AutoRouteAction(action_type=AutoRouteActionType.LOAD_FROM_WAREHOUSE, good_id=out_gid),
                ),
            ),
        ),
        sea_chart=w.sea_chart,
        start_stop_index=0,
        enabled=True,
    )
    w.set_merchant_auto_route(seller_fleet.fleet_id, route)
    assert w.get_player_auto_route(seller_fleet.fleet_id) is not None

    # 推進過冷卻期後執行敵意收購
    w._current_day = 100  # noqa: SLF001
    res = w.execute_workshop_acquisition(buyer_acct, city_id, target_ws.workshop_id)
    assert res.ok
    # 驗證專線在收購當刻立即解除
    assert w.get_player_auto_route(seller_fleet.fleet_id) is None
    assert rtd.telemetry["orphan_liners_detached"] >= 1
    assert rtd.telemetry["liners_detached"] >= 1

    # 驗證每日餘料清倉不再保留已失去工坊之原料額度
    before_in = seller_wh.quantity_of(in_gid).raw
    rtd._clear_private_warehouse_surplus(w, seller_id, 100)  # noqa: SLF001
    assert seller_wh.quantity_of(in_gid).raw < before_in


def test_g29_daily_private_warehouse_input_procurement_and_guard() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    rtd = w.rival_tycoon_director
    assert rtd is not None

    rival_id = list(rtd.active_rival_ids)[0]
    rival_acct = built.trader_accounts[rival_id]

    # 挑選一座當地市集有充裕原料且當下邊際為正之二階加工工坊
    city_id = ""
    target_ws = None
    for cid in w.list_city_ids():
        sim_c = w.get_city(cid)
        for ws in sim_c.workshops:
            if not ws.full_input_demands or ws.is_mothballed:
                continue
            margin = rtd._estimate_workshop_daily_net_margin(  # noqa: SLF001
                sim=sim_c,
                acct=rival_acct,
                output_good_id=ws.output_good_id,
                full_output_qty_raw=ws.full_output_qty.raw,
                full_input_demands=ws.full_input_demands,
                worker_class=ws.worker_class,
                max_workers=ws.max_workers,
                tier=ws.tier,
                qty_scale=w.config.qty_scale,
            )
            if margin > 0 and all(
                sim_c.market.max_buyable_quantity(ig).raw
                >= iq.raw * rtd.config.workshop_input_buffer_days
                for ig, iq in ws.full_input_demands
            ):
                city_id = cid
                target_ws = ws
                break
        if target_ws is not None:
            break
    assert city_id and target_ws is not None
    sim = w.get_city(city_id)
    assert w.establish_trader_warehouse(trader_id=rival_id, city_id=city_id, fee_raw=0)
    wh = w.get_trader_warehouse(city_id, rival_id)
    assert wh is not None

    sim.transfer_workshop_ownership(
        workshop_id=target_ws.workshop_id,
        new_owner_account=rival_acct,
        new_warehouse_id=wh.warehouse_id,
        acquired_day=0,
    )

    # 1) 資金充裕時：自動買入缺口原料至備料天數上限，且守恆 0 raw
    _top_up_account(w, rival_acct, 500_000)
    in_gid, in_q = target_ws.full_input_demands[0]
    before_qty = wh.quantity_of(in_gid).raw
    rtd._procure_private_warehouse_inputs(w, rival_id, 5)  # noqa: SLF001
    after_qty = wh.quantity_of(in_gid).raw
    assert after_qty > before_qty
    assert rtd.telemetry["private_inputs_procured_qty_raw"] > 0
    assert w.ledger.verify_conservation(full_replay=True).imbalance.raw == 0

    # 2) 清倉邏輯不應賣掉剛補進之備料額度
    rtd._clear_private_warehouse_surplus(w, rival_id, 5)  # noqa: SLF001
    assert wh.quantity_of(in_gid).raw == after_qty

    # 3) 資金低於周轉金安全墊時：拒絕動用護欄資金補料
    wh.withdraw(in_gid, wh.quantity_of(in_gid))
    m_scale = w.config.money_scale
    cur_bal_raw = w.ledger._balances[rival_acct].raw  # noqa: SLF001
    delta_raw = (1_000 * m_scale) - cur_bal_raw
    w.ledger._initial_balances[rival_acct] = Money(raw=w.ledger._initial_balances[rival_acct].raw + delta_raw, scale=m_scale)  # noqa: SLF001
    w.ledger._initial_balances_raw[rival_acct] = w.ledger._initial_balances[rival_acct].raw  # noqa: SLF001
    w.ledger._balances[rival_acct] = Money(raw=1_000 * m_scale, scale=m_scale)  # noqa: SLF001
    rtd._procure_private_warehouse_inputs(w, rival_id, 6)  # noqa: SLF001
    assert wh.quantity_of(in_gid).raw == 0


def test_g29_mna_due_diligence_rejects_unviable_supply_chain() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    pg = built.polity_governance
    rtd = w.rival_tycoon_director
    assert rtd is not None and pg is not None

    rival_ids = list(rtd.active_rival_ids)
    buyer_id, seller_id = rival_ids[0], rival_ids[1]
    buyer_acct = built.trader_accounts[buyer_id]
    seller_acct = built.trader_accounts[seller_id]

    city_id = ""
    target_ws = None
    for cid in w.list_city_ids():
        sim_c = w.get_city(cid)
        for ws in sim_c.workshops:
            if (
                ws.tier >= 2
                and ws.full_input_demands
                and ws.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
            ):
                city_id = cid
                target_ws = ws
                break
        if target_ws is not None:
            break
    assert city_id and target_ws is not None
    sim = w.get_city(city_id)
    _top_up_account(w, buyer_acct, 1_000_000)
    assert w.establish_trader_warehouse(trader_id=buyer_id, city_id=city_id, fee_raw=0)
    assert w.establish_trader_warehouse(trader_id=seller_id, city_id=city_id, fee_raw=0)
    _grant_standing_tier(pg, buyer_acct, city_id, 2)
    seller_wh = w.get_trader_warehouse(city_id, seller_id)
    assert seller_wh is not None

    # 隔離其他非 target 工坊，並抽空當地市集該項原料，且確認 buyer 在原料產地港無商棧
    for ws in sim.workshops:
        if ws.workshop_id == target_ws.workshop_id:
            sim.transfer_workshop_ownership(
                workshop_id=ws.workshop_id,
                new_owner_account=seller_acct,
                new_warehouse_id=seller_wh.warehouse_id,
                acquired_day=0,
            )
            sim.mothball_workshop(ws.workshop_id, day=1)
        elif ws.owner_account != buyer_acct:
            sim.transfer_workshop_ownership(
                workshop_id=ws.workshop_id,
                new_owner_account=seller_acct,
                new_warehouse_id=seller_wh.warehouse_id,
                acquired_day=99,
            )
    in_gid = target_ws.full_input_demands[0][0]
    city_wh = sim.market._city_warehouse  # noqa: SLF001
    avail_stock = city_wh.quantity_of(in_gid)
    if avail_stock.raw > 0:
        city_wh.withdraw(in_gid, avail_stock)
    w._current_day = 100  # noqa: SLF001

    assert rtd._has_viable_input_supply(  # noqa: SLF001
        world=w,
        trader_id=buyer_id,
        city_id=city_id,
        output_good_id=target_ws.output_good_id,
        full_output_qty_raw=target_ws.full_output_qty.raw,
        full_input_demands=target_ws.full_input_demands,
        worker_class=target_ws.worker_class,
        max_workers=target_ws.max_workers,
        tier=target_ws.tier,
        cash=Fraction(1_000_000, 1),
    ) is False
    assert rtd._try_acquire_property(w, buyer_id, [city_id], Fraction(900_000, 1), distressed_only=True) is False  # noqa: SLF001
    assert any(ws.workshop_id == target_ws.workshop_id and ws.owner_account == seller_acct for ws in sim.workshops)

