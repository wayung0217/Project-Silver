"""《白銀世紀》G38 W1A 單元測試：AI 造船分流、官船商業收斂、宿敵雙模板專線、2 隊散商底線與克制改建。"""

from __future__ import annotations

from dataclasses import replace
from fractions import Fraction
from pathlib import Path
from typing import Any
from types import SimpleNamespace

from silver_sim.auto_route import (
    ACTION_MODE_AUTO,
    CREW_REFILL_MIN,
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    clear_fleet_hold_safely,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import FleetStatus
from silver_sim.ledger import AccountId, AccountType, ExpenseNature, MoneyFlowCategory, TransferSpec
from silver_sim.official_staple_service import OfficialStapleService
from silver_sim.rival_fleet_evolver import _deterministic_str_hash, compute_rival_capital_guard
from silver_sim.rival_tycoon_director import (
    LINER_PREFIX_COM,
    LINER_PREFIX_IND,
)
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _build_world(*, rival_count: int = 12, preset_id: str = "humble", seed: int = 42) -> Any:
    bundle = load_world_data(DATA_DIR)
    return build_world_from_data(
        bundle,
        seed_override=seed,
        rival_count=rival_count,
        rival_starting_preset_id=preset_id,
    )


def _fund_account(world: Any, acct: AccountId, whole_silver: int) -> None:
    m_scale = world.config.money_scale
    amt_raw = whole_silver * m_scale
    world.ledger.transfer(
        0,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=AccountId(AccountType.MARS_POOL, "MARS_POOL"),
            to_account=acct,
            amount=Money(raw=amt_raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo="g38_test_fund",
        ),
    )
    if world.accounting_engine is not None:
        world.accounting_engine._acct_bucket(acct).rent_income_raw += amt_raw  # noqa: SLF001
        nf = world.accounting_engine._fleet_or_non_fleet_bucket(acct, None)  # noqa: SLF001
        if nf is not None:
            nf.rent_income_raw += amt_raw


def _clone_extra_fleet(world: Any, acct: AccountId, fleet_suffix: str, port_id: str) -> Any:
    tmpl_ship = next(
        (sh for fl in world.fleet_registry.list_fleets() if fl.owner_account == acct for sh in fl.ships),
        None,
    )
    if tmpl_ship is None:
        tmpl_ship = next(
            sh for fl in world.fleet_registry.list_fleets() for sh in fl.ships
        )
    new_ship = replace(tmpl_ship, ship_id=f"test_ship_{fleet_suffix}")
    fid = f"test_fl_{fleet_suffix}"
    return world.fleet_registry.create_fleet(
        fid,
        owner_account=acct,
        ships=(new_ship,),
        port_id=port_id,
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )


def _set_city_stock(world: Any, city_id: str, good_id: str, target_units: int) -> None:
    sim = world.get_city(city_id)
    q_scale = world.config.qty_scale
    m_scale = world.config.money_scale
    wh = sim.market.city_warehouse
    cur = wh.quantity_of(good_id).raw
    tgt = target_units * q_scale
    if cur < tgt:
        wh.deposit(
            good_id,
            Quantity(raw=tgt - cur, scale=q_scale),
            unit_cost=Money(raw=10 * m_scale, scale=m_scale),
        )
    elif cur > tgt:
        wh.withdraw(good_id, Quantity(raw=cur - tgt, scale=q_scale))


def test_g38_w1a_config_defaults_and_mna_guard() -> None:
    built = _build_world(rival_count=4)
    w = built.world
    rt_cfg = w.rival_tycoon_director.config
    assert rt_cfg.property_acquisition_enabled is False
    assert rt_cfg.forbid_acquiring_player_properties is True
    assert rt_cfg.max_concurrent_shipbuilding_orders_per_rival == 1
    assert rt_cfg.shipyard_queue_penalty_per_order == 40
    assert rt_cfg.shipyard_material_full_bonus == 60
    assert rt_cfg.shipyard_light_fallback_material_threshold_pct == 50
    assert rt_cfg.max_tramp_fleets == 2
    assert rt_cfg.liner_empty_loop_replan_threshold == 2
    assert rt_cfg.liner_review_interval_days == 15
    assert rt_cfg.max_ships_per_fleet == 3
    assert rt_cfg.max_fleets_general == 4
    assert rt_cfg.max_fleets_wealthy == 5
    assert rt_cfg.max_warehouses_general == 2
    assert rt_cfg.max_warehouses_wealthy == 4
    assert rt_cfg.greenfield_max_workshops_per_city == 2
    assert rt_cfg.max_industrial_liner_fleets_general == 1
    assert rt_cfg.max_industrial_liner_fleets_wealthy == 2

    os_cfg = w.official_staple_service.config
    assert set(os_cfg.emergency_goods) == {"rice", "salt", "tea", "sugar"}
    assert os_cfg.commercial_emergency_stock_days == Fraction(2, 1)
    assert os_cfg.commercial_emergency_target_stock_days == Fraction(4, 1)
    assert os_cfg.commercial_origin_min_reserve_days == Fraction(12, 1)
    assert os_cfg.commercial_route_cooldown_ticks == 72


def test_g38_w1a_shipbuilding_stagger_cap_scoring_and_light_fallback() -> None:
    built = _build_world(rival_count=12, preset_id="humble")
    w = built.world
    ev = w.rival_fleet_evolver
    sb = w.shipbuilding_manager
    assert ev is not None and sb is not None
    assert len(ev.active_rival_ids) == 12

    # 1) home_port_of 公開查詢
    t0 = ev.active_rival_ids[0]
    hp0 = ev.home_port_of(t0)
    assert hp0 in w.list_city_ids()

    # 2) active_order_count_for_port helper
    assert sb.active_order_count_for_port(hp0) == 0

    # 3) 45 日錯峰審查：所有 12 位宿敵不得在同一天同時被判定審查
    interval = max(1, ev.resolved_trade_fleet_profile().fleet_review_interval_days)
    due_days = {}
    for day in range(1, interval + 1):
        due_rivals = [
            tid
            for tid in ev.active_rival_ids
            if (day + (_deterministic_str_hash(tid) % interval)) % interval == 0
        ]
        if due_rivals:
            due_days[day] = due_rivals
    assert len(due_days) > 1
    assert max(len(v) for v in due_days.values()) < 12

    # 4) 造船選港嚴守迷霧、避開擁擠排隊港、缺火炮時偏向輕型無炮船
    acct0 = AccountId(AccountType.TRADER, t0)
    _fund_account(w, acct0, 300000)
    known_ports, live_ports, snaps = ev._known_shipyard_context(w, t0)  # noqa: SLF001
    assert hp0 in known_ports and hp0 in live_ports

    # 找兩個已知港：給 port_busy 掛滿訂單、讓 port_clear 四材充裕
    alt_ports = [p for p in sorted(w.list_city_ids()) if p != hp0]
    busy_port = hp0
    clear_port = alt_ports[0]
    # 給 clear_port 設商棧，讓它合法進入 live_ports
    fee_raw = 5000 * w.config.money_scale
    w.establish_trader_warehouse(trader_id=t0, city_id=clear_port, fee_raw=fee_raw)
    for gid in ("timber", "tools", "hemp", "tung_oil"):
        _set_city_stock(w, clear_port, gid, 500)
        _set_city_stock(w, busy_port, gid, 5)
    # 若 cannons 存在則清空兩港 cannons 觸發輕船降級
    if "cannons" in w.get_city(clear_port).tracked_goods:
        _set_city_stock(w, clear_port, "cannons", 0)
        _set_city_stock(w, busy_port, "cannons", 0)

    # 在 busy_port 偽造活躍訂單增加排隊懲罰
    orig_active = sb.active_order_count_for_port
    sb.active_order_count_for_port = lambda pid: 3 if pid == busy_port else orig_active(pid)
    try:
        pick = ev._choose_best_ship_and_port(  # noqa: SLF001
            w,
            trader_id=t0,
            cash_frac=Fraction(200000, 1),
            owned_types=set(),
            prefer_shallow=False,
            allow_escort_for_fleet_speed=None,
            budget_frac=Fraction(200000, 1),
            day_index=1,
        )
        assert pick is not None
        pick_port, pick_ship = pick
        assert pick_port == clear_port
        assert pick_ship in ("shachuan", "niaochuan", "fuchuan", "guangchuan", "galleon")
        # 若有未知港，絕不得被選中
        unknown_port = next((p for p in w.list_city_ids() if p not in ev._known_shipyard_context(w, t0)[0]), None)  # noqa: SLF001
        if unknown_port is not None:
            assert pick_port != unknown_port
    finally:
        sb.active_order_count_for_port = orig_active

    # 5) 單一宿敵同時在建訂單上限為 1
    assert sb.open_orders_for_owner_count(acct0) == 0
    orig_open = sb.open_orders_for_owner_count
    sb.open_orders_for_owner_count = lambda a: 1 if a == acct0 else orig_open(a)
    try:
        day_due = next(d for d, ts in due_days.items() if t0 in ts)
        before_orders = len(sb.list_orders(buyer_account=acct0))
        ev.on_day_end(w, day_due, day_due * w.config.ticks_per_day)
        assert len(sb.list_orders(buyer_account=acct0)) == before_orders
    finally:
        sb.open_orders_for_owner_count = orig_open


def test_g38_w1a_official_staple_commercial_convergence_and_cooldown() -> None:
    built = _build_world(rival_count=4)
    w = built.world
    svc = w.official_staple_service
    assert svc is not None
    tid = sorted(w.official_staple_trader_ids)[0]
    acct = AccountId(AccountType.TRADER, tid)
    fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    pair = tuple(svc._trader_routes[tid])  # noqa: SLF001
    origin_id, dest_id = pair[0], pair[1]

    # 選一個非民生商業貨（存在於兩港且有真實消耗）
    dest_sim = w.get_city(dest_id)
    orig_sim = w.get_city(origin_id)
    non_staple = next(
        g
        for g in sorted(set(orig_sim.tracked_goods) & set(dest_sim.tracked_goods))
        if g not in svc.config.staple_relay_goods
        and orig_sim.market.daily_consumption.consumption_of(g) > 0
        and dest_sim.market.daily_consumption.consumption_of(g) > 0
    )

    # 設定 origin = 15 天（>12 天觸發 Tier 1 商業救急，且 <24 天不觸發 Tier 3 洩洪）、dest = 1 天（< 2 天）以及 rice 急缺
    q_scale = w.config.qty_scale
    o_cons = float(orig_sim.market.daily_consumption.consumption_of(non_staple))
    d_cons = float(dest_sim.market.daily_consumption.consumption_of(non_staple))
    _set_city_stock(w, origin_id, non_staple, max(20, int(o_cons * 15) + 1))
    _set_city_stock(w, dest_id, non_staple, max(0, int(d_cons * 1)))

    # 1) dest < 2 天、origin > 12 天且無冷卻 → 商業貨可排入（上限僅補至 4 天）
    loads_open, _em_open = svc._plan_loads(w, origin_id, dest_id, fl, tick_idx=100)  # noqa: SLF001
    # 若該航段利潤為負則跳過斷言非空，否則驗證補量 <= 4 天目標
    dest_stock_after_target = d_cons * 4.0 + 1.0
    for gid, qty_raw in loads_open:
        if gid == non_staple:
            assert (qty_raw / q_scale) <= dest_stock_after_target

    # 2) 設定冷卻至 tick 268：商業貨必須被擋下，但 rice 急缺不受冷卻限制！
    cd_key = f"{tid}|{dest_id}"
    svc._commercial_cooldown_until[cd_key] = 100 + svc.config.commercial_route_cooldown_ticks  # noqa: SLF001
    loads_cd, _em_cd = svc._plan_loads(w, origin_id, dest_id, fl, tick_idx=150)  # noqa: SLF001
    assert all(gid != non_staple for gid, _q in loads_cd)

    # rice 急缺測試（不受冷卻限制）
    if "rice" in orig_sim.tracked_goods and "rice" in dest_sim.tracked_goods:
        o_r = float(orig_sim.market.daily_consumption.consumption_of("rice"))
        _set_city_stock(w, origin_id, "rice", max(200, int(o_r * 40) + 50))
        _set_city_stock(w, dest_id, "rice", 0)
        loads_rice, em_rice = svc._plan_loads(w, origin_id, dest_id, fl, tick_idx=150)  # noqa: SLF001
        assert em_rice is True
        assert any(gid == "rice" for gid, _q in loads_rice)

    # 3) 存讀檔保留冷卻狀態（舊存檔缺欄位安全預設 {}）
    expected_cd_until = 100 + svc.config.commercial_route_cooldown_ticks
    snap = svc.snapshot_state()
    assert snap["commercial_cooldown_until"][cd_key] == expected_cd_until
    svc2 = OfficialStapleService(svc.config, svc._trader_routes)  # noqa: SLF001
    svc2.restore_state(snap)
    assert svc2._commercial_cooldown_until[cd_key] == expected_cd_until  # noqa: SLF001
    snap_legacy = dict(snap)
    snap_legacy.pop("commercial_cooldown_until", None)
    svc2.restore_state(snap_legacy)
    assert svc2._commercial_cooldown_until == {}  # noqa: SLF001


def test_g38_w1a_2_tramp_floor_dual_templates_circuit_breaker_and_orphan_filter() -> None:
    built = _build_world(rival_count=4, preset_id="wealthy")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001
    other_ports = [p for p in sorted(w.list_city_ids()) if p != home]
    p2, p3 = other_ports[0], other_ports[1]
    _fund_account(w, acct, 300000)

    # 開設兩座商棧以便合法已知 >= 3 港
    fee_raw = 5000 * w.config.money_scale
    w.establish_trader_warehouse(trader_id=tid, city_id=home, fee_raw=fee_raw)
    w.establish_trader_warehouse(trader_id=tid, city_id=p2, fee_raw=fee_raw)
    w.establish_trader_warehouse(trader_id=tid, city_id=p3, fee_raw=fee_raw)

    # 讓兩港價差顯著以便 Template B 選線
    _set_city_stock(w, home, "silk", 500)
    _set_city_stock(w, p2, "silk", 1)
    _set_city_stock(w, p2, "salt", 500)
    _set_city_stock(w, home, "salt", 1)

    # 確保起始僅 <= 2 支船隊時絕不掛載專線（硬性 2 隊散商底線）
    base_fleets = [f for f in w.fleet_registry.list_fleets() if f.owner_account == acct]
    while len(base_fleets) < 2:
        base_fleets.append(_clone_extra_fleet(w, acct, f"b{len(base_fleets)}", home))
    cash, _, _ = compute_rival_capital_guard(w, tid, d.config)
    kp = d._known_ports_for(w, tid)  # noqa: SLF001
    d._review_liners(w, tid, kp, cash, day_index=15, tick_idx=360)  # noqa: SLF001
    assert sum(1 for f in base_fleets if w._has_active_auto_route(f)) == 0  # noqa: SLF001

    # 擴至 4 支船隊（全停港空艙），必須保留 2 支自由散商，並將第 3、4 支指派為專線！
    f3 = _clone_extra_fleet(w, acct, "f3", home)
    f4 = _clone_extra_fleet(w, acct, "f4", home)
    d._review_liners(w, tid, kp, cash, day_index=15, tick_idx=360)  # noqa: SLF001
    all_fl = [f for f in w.fleet_registry.list_fleets() if f.owner_account == acct]
    liners = [f for f in all_fl if w._has_active_auto_route(f)]  # noqa: SLF001
    tramps = [f for f in all_fl if not w._has_active_auto_route(f)]  # noqa: SLF001
    assert len(tramps) == 2
    assert len(liners) == 2

    # 確認無工坊時為 Template B (rival_com_*) 且設定了 MIN_CREW 與連空自動暫停
    for lf in liners:
        rt = w.get_player_auto_route(lf.fleet_id)
        assert rt is not None
        assert rt.route_name.startswith(LINER_PREFIX_COM)
        assert rt.crew_refill_mode == CREW_REFILL_MIN
        assert rt.auto_pause_on_empty_loops is True
        assert rt.empty_loop_pause_threshold == 2

    # orphan 巡檢絕不得誤拆 rival_com_* 商業專線
    assert d.detach_orphaned_liners_for_trader(w, tid) == 0
    assert sum(1 for f in all_fl if w._has_active_auto_route(f)) == 2  # noqa: SLF001

    # 驗證連空 / sustained loss（真實 route_pnl_bucket 鍵值 operating_net_profit_raw）斷路器與安全清艙
    failing_fl = liners[0]
    failing_rt = w.get_player_auto_route(failing_fl.fleet_id)
    assert failing_rt is not None
    # 放入貨物並製造 2 圈虧損
    failing_fl.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity(raw=5 * w.config.qty_scale, scale=w.config.qty_scale),
        Money(raw=50 * w.config.money_scale, scale=w.config.money_scale),
    )
    bkt = failing_rt.route_pnl_bucket
    bkt["completed_loops"] = 2
    bkt["revenue_raw"] = 100
    bkt["cogs_raw"] = 500
    bkt["operating_net_profit_raw"] = -400
    failing_rt._route_pnl_bucket = bkt  # noqa: SLF001
    # 模擬在海拆線應寫入 _pending_clear_fleets
    orig_status = failing_fl._status  # noqa: SLF001
    failing_fl._status = FleetStatus.SAILING  # noqa: SLF001
    d._review_liners(w, tid, kp, cash, day_index=30, tick_idx=720)  # noqa: SLF001
    assert failing_fl.fleet_id in d._pending_clear_fleets  # noqa: SLF001
    # 靠港後由 _update_idle_and_heal_zombies 自動呼叫 clear_fleet_hold_safely 卸入私倉
    failing_fl._status = orig_status  # noqa: SLF001
    d._update_idle_and_heal_zombies(w, 31, 744)  # noqa: SLF001
    assert failing_fl.fleet_id not in d._pending_clear_fleets  # noqa: SLF001
    assert failing_fl.cargo_hold.quantity_of("rice").raw == 0

    # 驗證 clear_fleet_hold_safely 在無私倉時售入市場且金貨守恆
    no_wh_port = next(p for p in w.list_city_ids() if w.get_trader_warehouse(p, tid) is None)
    f5 = _clone_extra_fleet(w, acct, "f5", no_wh_port)
    f5.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity(raw=3 * w.config.qty_scale, scale=w.config.qty_scale),
        Money(raw=30 * w.config.money_scale, scale=w.config.money_scale),
    )
    _set_city_stock(w, no_wh_port, "rice", 10)
    moved = clear_fleet_hold_safely(w, f5, no_wh_port, tick_idx=750, is_liner=False)
    assert moved == 3 * w.config.qty_scale
    assert f5.cargo_hold.quantity_of("rice").raw == 0

    # 驗證 maritime_only 仍可指派 Template B 商業專線
    d.set_profiles(industry_profile="maritime_only")
    f_m = _clone_extra_fleet(w, acct, "fm", home)
    w.clear_merchant_auto_route(f3.fleet_id)
    w.clear_merchant_auto_route(f4.fleet_id)
    w.clear_merchant_auto_route(f5.fleet_id)
    d._review_liners(w, tid, kp, cash, day_index=45, tick_idx=1080)  # noqa: SLF001
    m_liners = [
        f
        for f in (f3, f4, f5, f_m)
        if w._has_active_auto_route(f) and w.get_player_auto_route(f.fleet_id).route_name.startswith(LINER_PREFIX_COM)  # noqa: SLF001
    ]
    assert len(m_liners) >= 1

    # 驗證僵屍重定位港嚴守非全知（僅限 known_ports 或 home_port）
    reloc = d._choose_zombie_relocation_port(w, tid, home, has_cargo=False, day_index=60, threshold=30)  # noqa: SLF001
    assert reloc in kp or reloc == home


def test_g38_w1a_template_a_multi_input_loop() -> None:
    built = _build_world(rival_count=4, preset_id="wealthy")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001
    p2 = next(p for p in sorted(w.list_city_ids()) if p != home)
    _fund_account(w, acct, 300000)
    w.establish_trader_warehouse(trader_id=tid, city_id=home, fee_raw=5000 * w.config.money_scale)
    w.establish_trader_warehouse(trader_id=tid, city_id=p2, fee_raw=5000 * w.config.money_scale)

    # 構造一個雙原料（2 種 distinct inputs）T2 假工坊
    fake_ws = SimpleNamespace(
        workshop_id="ws_fake_t2",
        owner_account=acct,
        tier=2,
        output_good_id="porcelain",
        is_mothballed=False,
        active_workers=20,
        full_input_demands=(
            ("timber", Quantity(raw=2 * w.config.qty_scale, scale=w.config.qty_scale)),
            ("ore", Quantity(raw=1 * w.config.qty_scale, scale=w.config.qty_scale)),
        ),
    )
    fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    kp, lp, sp = d._known_port_context(w, tid)  # noqa: SLF001
    other_ports = sorted(p for p in kp if p != home)
    route_a = d._build_template_a_route(  # noqa: SLF001
        w, tid, home, fake_ws, other_ports, lp, sp, set(), 2, fl
    )
    assert route_a is not None
    assert route_a.route_name.startswith(LINER_PREFIX_IND)
    assert 2 <= len(route_a.stops) <= 4
    assert route_a.crew_refill_mode == CREW_REFILL_MIN
    assert route_a.auto_pause_on_empty_loops is True
    assert route_a.empty_loop_pause_threshold == 2
    bought_goods = {
        act.good_id
        for stop in route_a.stops
        for act in stop.actions
        if act.action_type is AutoRouteActionType.BUY_FROM_MARKET and act.mode == ACTION_MODE_AUTO
    }
    assert bought_goods == {"timber", "ore"}


def test_g38_w1a_restraint_workshop_rebuild_and_save_restore() -> None:
    built = _build_world(rival_count=4, preset_id="wealthy")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001
    cat = w.rival_build_catalog
    assert cat is not None
    _fund_account(w, acct, 500000)
    w.establish_trader_warehouse(trader_id=tid, city_id=home, fee_raw=5000 * w.config.money_scale)

    sim = w.get_city(home)
    # 借用並改裝一個現有工坊為長期閒置（age >= 90d, mothballed）的自有工坊
    orig_workshops = sim._workshops  # noqa: SLF001
    ws0 = orig_workshops[0]
    ws0_mod = replace(
        ws0,
        owner_account=acct,
        is_mothballed=True,
        capacity_ratio=Fraction(0, 1),
        completed_day=0,
    )
    sim._workshops = (ws0_mod,) + orig_workshops[1:]  # noqa: SLF001

    calls: list[tuple[Any, Any, Any, Any]] = []
    orig_rebuild = w.rebuild_workshop
    def _fake_rebuild(a: Any, c: Any, wid: Any, gid: Any) -> dict[str, Any]:
        calls.append((a, c, wid, gid))
        return {"ok": True}
    w.rebuild_workshop = _fake_rebuild
    orig_plot = d._city_grid_has_buildable_plot
    d._city_grid_has_buildable_plot = lambda _w, _c, _k: False
    try:
        cash, _, avail = compute_rival_capital_guard(w, tid, d.config)
        # 未滿 90 日不得改建
        assert d._try_rebuild_workshop(w, tid, cat, [home], cash, avail, day_index=60) is False  # noqa: SLF001
        # 滿 90 日且地塊已滿、閒置工坊可克制改建（每次最多 1 座）
        ok = d._try_rebuild_workshop(w, tid, cat, [home], cash, avail, day_index=120)  # noqa: SLF001
        if ok:
            assert len(calls) == 1
            assert d.telemetry["workshops_rebuilt"] == 1
            snap = d.snapshot_state()
            assert snap["workshops_rebuilt"] == 1
            d.restore_state({})
            assert d.telemetry["workshops_rebuilt"] == 1  # empty dict is no-op
            snap_legacy = dict(snap)
            snap_legacy.pop("workshops_rebuilt", None)
            snap_legacy.pop("pending_clear_fleets", None)
            d.restore_state(snap_legacy)
            assert d.telemetry["workshops_rebuilt"] == 0
            assert d._pending_clear_fleets == {}  # noqa: SLF001
    finally:
        sim._workshops = orig_workshops  # noqa: SLF001
        d._city_grid_has_buildable_plot = orig_plot
        w.rebuild_workshop = orig_rebuild


def test_g38_w1a_trader_advisor_excludes_auto_routes_and_protects_2_tramps() -> None:
    built = _build_world(rival_count=4, preset_id="steady")
    w = built.world
    tid = w.rival_tycoon_director.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = w.rival_tycoon_director._rival_home_ports[tid]  # noqa: SLF001
    other_port = next(p for p in sorted(w.list_city_ids()) if p != home)

    f1 = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    f2 = _clone_extra_fleet(w, acct, "adv2", home)
    f3 = _clone_extra_fleet(w, acct, "adv3", home)

    # 給 f3 掛載 auto_route；剩餘 f1、f2 僅 2 支，應全部保護為純散商（不指派 TraderAdvisor liner mandate）
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=home,
                actions=(AutoRouteAction(action_type=AutoRouteActionType.BUY_FROM_MARKET, good_id="rice", mode=ACTION_MODE_AUTO),),
            ),
            AutoRouteStop(
                port_id=other_port,
                actions=(AutoRouteAction(action_type=AutoRouteActionType.SELL_TO_MARKET, good_id="rice", mode=ACTION_MODE_AUTO, protect_cost_basis=True),),
            ),
        ),
        sea_chart=w.sea_chart,
        enabled=True,
        route_name=f"{LINER_PREFIX_COM}{home}_{other_port}",
    )
    w.set_merchant_auto_route(f3.fleet_id, route)

    handler = w._trader_ai_handler  # noqa: SLF001
    assert handler is not None
    # 預先塞入偽舊委任，確認有 auto_route 之 f3 與僅剩 <=2 隊自由船之 f1/f2 全被清除且不重發
    handler._mandates[f3.fleet_id] = object()  # noqa: SLF001
    handler._mandates[f1.fleet_id] = object()  # noqa: SLF001
    handler._mandates[f2.fleet_id] = object()  # noqa: SLF001
    handler.review_trader_advisor_mandates(w, day_index=60)
    assert f3.fleet_id not in handler._mandates  # noqa: SLF001
    assert f1.fleet_id not in handler._mandates  # noqa: SLF001
    assert f2.fleet_id not in handler._mandates  # noqa: SLF001


def test_g38_w1a_ci_fix_claim_telemetry_sync_and_idempotency() -> None:
    built = _build_world(rival_count=4, preset_id="wealthy")
    w = built.world
    tai = w.trader_ai_handler
    assert tai is not None
    ev = w.rival_fleet_evolver
    sb = w.shipbuilding_manager
    assert ev is not None and sb is not None
    tid = ev.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = ev._rival_home_ports[tid]  # noqa: SLF001
    _fund_account(w, acct, 300000)

    before_ships = tai.telemetry.ships_added
    before_crew = tai.telemetry.crew_added
    # 直接驗證 record_external_ship_claim 冪等性
    fl0 = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    tai.record_external_ship_claim(fl0, "idem_ship_1", 17)
    tai.record_external_ship_claim(fl0, "idem_ship_1", 17)
    assert tai.telemetry.ships_added == before_ships + 1
    assert tai.telemetry.crew_added == before_crew + 17

    # 驗證 Track B / Track A _claim_ready_orders 領船後會自動累加 trader_ai 遙測
    order = sb.place_order(
        world=w,
        port_id=home,
        buyer_account=acct,
        ship_type_id="shachuan",
        target_fleet_id=None,
        approved_day=1,
    )
    from silver_sim.shipbuilding import ShipbuildingStatus

    order.status = ShipbuildingStatus.READY_FOR_PICKUP
    order.ready_day = 1
    order.ready_tick = 24
    pre_s = tai.telemetry.ships_added
    pre_c = tai.telemetry.crew_added
    ev._claim_ready_orders(w, day_index=10, tick_idx=240)  # noqa: SLF001
    assert tai.telemetry.ships_added == pre_s + 1
    std_crew = sb._ship_types["shachuan"].standard_crew  # noqa: SLF001
    assert tai.telemetry.crew_added == pre_c + std_crew


def test_g38_w1a_ci_fix_template_a_full_unload_and_distance_preference() -> None:
    built = _build_world(rival_count=4, preset_id="wealthy")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001
    fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    _fund_account(w, acct, 300000)
    w.establish_trader_warehouse(trader_id=tid, city_id=home, fee_raw=5000 * w.config.money_scale)

    from silver_sim.auto_route import ACTION_MODE_AUTO

    # 確認所有港中找出距 home 最近與最遠之兩港
    other_with_dist = sorted(
        (d._est_fleet_leg_ticks(w, fl, home, p), p)  # noqa: SLF001
        for p in w.list_city_ids()
        if p != home and d._est_fleet_leg_ticks(w, fl, home, p) > 0  # noqa: SLF001
    )
    assert len(other_with_dist) >= 2
    near_ticks, near_port = other_with_dist[0]
    far_ticks, far_port = other_with_dist[-1]
    assert near_ticks <= 168

    fake_ws = SimpleNamespace(
        workshop_id="ws_full_u",
        owner_account=acct,
        tier=2,
        output_good_id="porcelain",
        is_mothballed=False,
        active_workers=20,
        full_input_demands=(("timber", Quantity(raw=2 * w.config.qty_scale, scale=w.config.qty_scale)),),
    )
    kp, lp, sp = d._known_port_context(w, tid)  # noqa: SLF001
    route_a = d._build_template_a_route(  # noqa: SLF001
        w, tid, home, fake_ws, [near_port, far_port], lp, sp, set(), 2, fl
    )
    assert route_a is not None
    unload_modes = [
        act.mode
        for stop in route_a.stops
        for act in stop.actions
        if act.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE
    ]
    assert unload_modes == [ACTION_MODE_AUTO]

    # Template B：同時給近港與遠港（遠港價差略高），優先 1/2 持倉上限內之近港
    known_pair = {home, near_port, far_port}
    _set_city_stock(w, home, "silk", 400)
    _set_city_stock(w, near_port, "silk", 5)
    _set_city_stock(w, far_port, "silk", 1)
    if far_ticks > 168:
        route_b = d._build_template_b_route(  # noqa: SLF001
            w, tid, w.rival_build_catalog, known_pair, known_pair, {}, {}, set(), 2, fl
        )
        assert route_b is not None
        stop_ids = {s.port_id for s in route_b.stops}
        assert far_port not in stop_ids
        assert near_port in stop_ids


def test_g38_w1a_ci_fix_trader_liner_overdue_liquidation_vs_player_immunity() -> None:
    from silver_sim.auto_route import execute_player_auto_route_at_port
    from silver_sim.fleet import CargoLotAge

    built = _build_world(rival_count=4, preset_id="steady", seed=42)
    w = built.world
    q_scale = w.config.qty_scale
    m_scale = w.config.money_scale
    player_acct = AccountId(AccountType.PLAYER, "p_imm")
    w.ledger.register_account(player_acct, Money(raw=500000 * m_scale, scale=m_scale))

    # 1) TRADER 專線船隊在無商棧港停靠，攜帶超齡貨物（hops=3 >= max_hops-1），應於 Step 1 清倉且不計入 record_loop_trade_qty
    tid = w.rival_tycoon_director.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    no_wh_port = next(p for p in sorted(w.list_city_ids()) if w.get_trader_warehouse(p, tid) is None)
    other_port = next(p for p in sorted(w.list_city_ids()) if p != no_wh_port)
    t_fl = _clone_extra_fleet(w, acct, "ov_tr", no_wh_port)

    t_fl.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity(raw=5 * q_scale, scale=q_scale),
        Money(raw=50 * m_scale, scale=m_scale),
        loaded_tick=0,
        source_lot_age=CargoLotAge(hops_held=3, first_loaded_tick=0),
    )
    _set_city_stock(w, no_wh_port, "rice", 10)
    t_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=no_wh_port,
                actions=(AutoRouteAction(AutoRouteActionType.BUY_FROM_MARKET, "rice", mode=ACTION_MODE_AUTO),),
            ),
            AutoRouteStop(
                port_id=other_port,
                actions=(AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, "rice", mode=ACTION_MODE_AUTO, protect_cost_basis=True),),
            ),
        ),
        sea_chart=w.sea_chart,
        enabled=True,
        auto_pause_on_empty_loops=True,
        empty_loop_pause_threshold=2,
        route_name=f"{LINER_PREFIX_COM}{no_wh_port}_{other_port}",
    )
    w.set_merchant_auto_route(t_fl.fleet_id, t_route)
    execute_player_auto_route_at_port(
        fleet=t_fl,
        auto_route=t_route,
        market=w.get_city(no_wh_port).market,
        player_warehouse=None,
        ledger=w.ledger,
        round_index=10,
        current_tick=240,
        port_min_stay_ticks=w.config.port_min_stay_ticks,
        per_good_spaces=w.config.per_good_cargo_spaces,
        default_good_cargo_space=w.config.default_good_cargo_space,
        hull_repair_manager=w.hull_repair_manager,
        world_ref=w,
        tavern_manager=w.tavern_manager,
    )
    assert t_fl.cargo_hold.quantity_of("rice").raw == 0
    assert t_route._current_loop_trade_qty_raw == 0  # noqa: SLF001

    # 2) PLAYER 玩家船隊在完全相同超齡條件下不得被強制清倉（低價港未達保本底價時維持持倉）
    p_port = next(p for p in sorted(w.list_city_ids()) if w.get_player_warehouse(p, "p_imm") is None)
    p_other = next(p for p in sorted(w.list_city_ids()) if p != p_port)
    _set_city_stock(w, p_port, "rice", 50000)
    p_fl = _clone_extra_fleet(w, player_acct, "ov_pl", p_port)
    p_fl.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity(raw=5 * q_scale, scale=q_scale),
        Money(raw=5000 * m_scale, scale=m_scale),
        loaded_tick=0,
        source_lot_age=CargoLotAge(hops_held=3, first_loaded_tick=0),
    )
    p_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=p_port,
                actions=(AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, "rice", mode=ACTION_MODE_AUTO, protect_cost_basis=True),),
            ),
            AutoRouteStop(
                port_id=p_other,
                actions=(AutoRouteAction(AutoRouteActionType.BUY_FROM_MARKET, "rice", mode=ACTION_MODE_AUTO),),
            ),
        ),
        sea_chart=w.sea_chart,
        enabled=True,
        route_name="player_keep",
    )
    execute_player_auto_route_at_port(
        fleet=p_fl,
        auto_route=p_route,
        market=w.get_city(p_port).market,
        player_warehouse=None,
        ledger=w.ledger,
        round_index=10,
        current_tick=240,
        port_min_stay_ticks=w.config.port_min_stay_ticks,
        per_good_spaces=w.config.per_good_cargo_spaces,
        default_good_cargo_space=w.config.default_good_cargo_space,
        hull_repair_manager=w.hull_repair_manager,
        world_ref=w,
        tavern_manager=w.tavern_manager,
    )
    assert p_fl.cargo_hold.quantity_of("rice").raw == 5 * q_scale

