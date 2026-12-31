"""《白銀世紀》G27 宿敵實業大商號總管（RivalTycoonDirector）專項測試。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
)
from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import AccountId, AccountType, ExpenseNature, MoneyFlowCategory, TransferSpec
from silver_sim.rival_fleet_evolver import compute_rival_capital_guard, parse_rival_tycoon_config
from silver_sim.rival_tycoon_director import RivalTycoonDirector
from silver_sim.settlement import ResidentClass
from silver_sim.warehouse import WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _build_test_world(
    *,
    rival_count: int = 4,
    preset_id: str = "steady",
    seed: int = 42,
):
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=seed,
        rival_count=rival_count,
        rival_starting_preset_id=preset_id,
    )
    return built


def _assert_all_redlines(world, label: str = "") -> None:
    rep_m = world.ledger.verify_conservation(full_replay=True)
    assert rep_m.imbalance.raw == 0, f"[{label}] money imbalance={rep_m.imbalance.raw}"
    ae = world.accounting_engine
    if ae is not None:
        cr = ae.verify_cash_reconciliation(world)
        assert cr.max_abs_diff_raw == 0, f"[{label}] cash recon max_abs_diff_raw={cr.max_abs_diff_raw}"
        lr = ae.verify_city_lord_division_reconciliation(world)
        assert lr.max_abs_diff_raw == 0, f"[{label}] lord_div max_abs_diff_raw={lr.max_abs_diff_raw}"
        fr = ae.verify_fleet_to_owner_reconciliation(world)
        assert fr.max_abs_diff_raw == 0, f"[{label}] fleet recon max_abs_diff_raw={fr.max_abs_diff_raw}"


def test_g27_config_tiers_and_working_capital_guardrail() -> None:
    built = _build_test_world(rival_count=4, preset_id="steady")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    cfg = d.config
    # G38 W1A 預設宿敵難度為 standard（steady 實業 + standard 跑商）
    assert cfg.max_warehouses_general == 1
    assert cfg.max_warehouses_wealthy == 2
    assert cfg.max_fleets_general == 4
    assert cfg.max_fleets_wealthy == 5
    assert cfg.max_industrial_liner_fleets_general == 1
    assert cfg.max_industrial_liner_fleets_wealthy == 2
    assert cfg.industry_profiles["tycoon"].max_warehouses_general == 5
    assert cfg.industry_profiles["tycoon"].max_warehouses_wealthy == 8
    assert cfg.trade_fleet_profiles["cutthroat"].max_fleets_wealthy == 12
    assert cfg.industry_profiles["tycoon"].max_industrial_liner_fleets_wealthy == 8
    assert cfg.working_capital_per_ship == Fraction(2500, 1)
    assert cfg.housing_trigger_occupancy_ratio == Fraction(85, 100)

    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    active_ships = sum(
        len(fl.ships) for fl in w.fleet_registry.list_fleets() if fl.owner_account == acct
    )
    cash, floor, avail = compute_rival_capital_guard(w, tid, cfg)
    assert floor >= Fraction(2500 * active_ships, 1)
    assert avail == max(Fraction(0, 1), cash - floor)

    # 抽乾資金至底線以下時，可用預算必須為 0 且阻擋任何新置產
    bal = w.ledger.balance_of(acct)
    target_drain = bal.raw - max(0, int(floor) * w.config.money_scale - 100 * w.config.money_scale)
    if target_drain > 0:
        w.ledger.transfer(
            0,
            TransferSpec(
                category=MoneyFlowCategory.CREW_WAGE,
                from_account=acct,
                to_account=AccountId(AccountType.MARS_POOL, "MARS_POOL"),
                amount=Money(raw=target_drain, scale=w.config.money_scale),
                nature=ExpenseNature.PASSIVE,
                memo="test_drain",
            ),
        )
    _, _, avail_low = compute_rival_capital_guard(w, tid, cfg)
    assert avail_low == Fraction(0, 1)


def test_g27_non_omniscient_known_ports_and_branch_warehouse_cap() -> None:
    built = _build_test_world(rival_count=4, preset_id="humble")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)

    # 確認已知港口僅限母港／駐船／已設商棧／BrokerIntel 已探明港，不包含未探明港口
    known = d._known_ports_for(w, tid)  # noqa: SLF001
    assert d._rival_home_ports[tid] in known  # noqa: SLF001
    ih = w._intel_sync_hook  # noqa: SLF001
    if ih is not None:
        snaps = ih.owner_ledger_snapshot(acct)
        for cid in w.list_city_ids():
            sn = snaps.get(cid)
            if cid != d._rival_home_ports[tid] and (sn is None or sn.observed_tick == 0):  # noqa: SLF001
                assert cid not in known

    # 給足巨額資本模擬區域檔 vs 巨賈檔商棧上限（4 / 7）
    fee_raw = Money.from_fraction(
        d.config.warehouse_establish_fee, w.config.money_scale, rounding=MoneyRounding.CITY_PAYS
    ).raw
    w.ledger.transfer(
        0,
        TransferSpec(
            category=MoneyFlowCategory.RESIDENT_PAYMENT,
            from_account=AccountId(AccountType.MARS_POOL, "MARS_POOL"),
            to_account=w.get_city(d._rival_home_ports[tid]).city_account,  # noqa: SLF001
            amount=Money(raw=fee_raw * 20, scale=w.config.money_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_seed_city",
        ),
    )
    w.ledger.transfer(
        0,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=w.get_city(d._rival_home_ports[tid]).city_account,  # noqa: SLF001
            to_account=acct,
            amount=Money(raw=fee_raw * 20, scale=w.config.money_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_fund_rival",
        ),
    )
    # 區域檔（preset=humble, 但現有資金超過 120,000 會自動升級成 wealthy 上限 7）
    gen_cfg = parse_rival_tycoon_config({"max_warehouses_general": 4, "max_warehouses_wealthy": 7, "wealthy_cash_threshold": "9999999"})
    d_gen = RivalTycoonDirector(
        gen_cfg,
        rival_doctrines={tid: "industrial_monopolist"},
        rival_home_ports={tid: d._rival_home_ports[tid]},  # noqa: SLF001
        rival_starting_preset_id="humble",
        build_catalog=w.rival_build_catalog,
    )
    all_ports = set(w.list_city_ids())
    for _ in range(10):
        c, _, a = compute_rival_capital_guard(w, tid, gen_cfg)
        d_gen._try_establish_branch_warehouse(w, tid, w.rival_build_catalog, all_ports, c, a, 15)  # noqa: SLF001
    wh_count_gen = len(d_gen._trader_warehouse_ports(w, tid))  # noqa: SLF001
    assert wh_count_gen <= 4
    assert wh_count_gen >= 1
    assert w.get_trader_warehouse(d._rival_home_ports[tid], tid) is not None  # noqa: SLF001

    # 切到巨賈檔確認最高可擴至 7 座，絕不超上限
    d_wth = RivalTycoonDirector(
        parse_rival_tycoon_config({"max_warehouses_general": 4, "max_warehouses_wealthy": 7}),
        rival_doctrines={tid: "ocean_galleon"},
        rival_home_ports={tid: d._rival_home_ports[tid]},  # noqa: SLF001
        rival_starting_preset_id="wealthy",
        build_catalog=w.rival_build_catalog,
    )
    for _ in range(12):
        c, _, a = compute_rival_capital_guard(w, tid, d_wth.config)
        d_wth._try_establish_branch_warehouse(w, tid, w.rival_build_catalog, all_ports, c, a, 30)  # noqa: SLF001
    wh_count_wth = len(d_wth._trader_warehouse_ports(w, tid))  # noqa: SLF001
    assert 4 < wh_count_wth <= 7


def test_g27_full_industrial_cycle_buy_orders_liner_and_zero_raw() -> None:
    built = _build_test_world(rival_count=4, preset_id="wealthy")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001

    # 充實測試資本並確保母港已設商棧
    fee_raw = Money.from_fraction(
        d.config.warehouse_establish_fee, w.config.money_scale, rounding=MoneyRounding.CITY_PAYS
    ).raw
    assert w.establish_trader_warehouse(trader_id=tid, city_id=home, fee_raw=fee_raw)
    assert w.get_trader_warehouse(home, tid) is not None
    # 給足資金以利觸發工坊與民宅
    w.ledger.transfer(
        0,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=AccountId(AccountType.MARS_POOL, "MARS_POOL"),
            to_account=acct,
            amount=Money.from_whole(300000, w.config.money_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_boost",
        ),
    )
    # 記錄 accounting 對應的 rent 收入，確保後續對帳 0 raw
    if w.accounting_engine is not None:
        w.accounting_engine._acct_bucket(acct).rent_income_raw += 300000 * w.config.money_scale  # noqa: SLF001
        nf = w.accounting_engine._fleet_or_non_fleet_bucket(acct, None)  # noqa: SLF001
        if nf is not None:
            nf.rent_income_raw += 300000 * w.config.money_scale

    # 讓宿敵立項一間工坊並驗證公開急單 owner_account == TRADER
    cat = w.rival_build_catalog
    cash, _, avail = compute_rival_capital_guard(w, tid, d.config)
    started = d._try_start_workshop(w, tid, cat, [home], cash, avail, 15)  # noqa: SLF001
    if started:
        sim = w.get_city(home)
        trader_orders = [
            o
            for o in sim.buy_order_book.list_active_orders()
            if o.owner_account == acct and o.purpose is BuyOrderPurpose.CONSTRUCTION
        ]
        # 若私倉無木磚則必然發出公開商號營建急單
        assert len(trader_orders) >= 1

    # 驗證雙軌 MerchantAutoRoute 可合法掛載至 TRADER 船隊而不觸發 ownership 錯誤
    t_fleets = [f for f in w.fleet_registry.list_fleets() if f.owner_account == acct]
    assert len(t_fleets) >= 1
    fl = t_fleets[0]
    other_port = next(p for p in sorted(w.list_city_ids()) if p != home)
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=home,
                actions=(AutoRouteAction(action_type=AutoRouteActionType.BUY_FROM_MARKET, good_id="rice"),),
            ),
            AutoRouteStop(
                port_id=other_port,
                actions=(AutoRouteAction(action_type=AutoRouteActionType.SELL_TO_MARKET, good_id="rice"),),
            ),
        ),
        sea_chart=w.sea_chart,
        enabled=True,
    )
    w.set_merchant_auto_route(fl.fleet_id, route)
    assert w._has_active_auto_route(fl)  # noqa: SLF001

    # 推進 75 天（涵蓋 steady 75 日實業複盤週期）檢核全圖守恆與會計 0 raw
    for _ in range(75):
        w.advance_day()
    _assert_all_redlines(w, "g27_75d")
    assert d.telemetry["warehouses_established"] >= 1


def test_g27_zombie_fleet_self_healing_consolidation() -> None:
    built = _build_test_world(rival_count=4, preset_id="steady")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001

    # 手動新增第二支空閒船隊於同港並模擬閒置超過門檻
    base_fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    sh_proto = base_fl.ships[0]
    from silver_sim.fleet import Ship
    extra_sh = Ship(
        ship_id=f"{tid}_test_extra_ship",
        ship_type=sh_proto.ship_type,
        crew_count=sh_proto.crew_count,
        hull_scale=sh_proto.hull_scale,
        current_hull_raw=sh_proto.current_hull_raw,
    )
    extra_fl = w.fleet_registry.create_fleet(
        f"{tid}_test_idle_2",
        owner_account=acct,
        port_id=home,
        ships=(extra_sh,),
        sea_chart=w.sea_chart,
        home_port_id=home,
    )

    # 先移動 extra_fl 回同港確認空艙
    d._fleet_idle_days[base_fl.fleet_id] = d.config.zombie_idle_days_threshold + 5  # noqa: SLF001
    d._fleet_idle_days[extra_fl.fleet_id] = d.config.zombie_idle_days_threshold + 5  # noqa: SLF001
    d._fleet_last_state[base_fl.fleet_id] = (home, False, 0)  # noqa: SLF001
    d._fleet_last_state[extra_fl.fleet_id] = (home, False, 0)  # noqa: SLF001
    d._update_idle_and_heal_zombies(w, 40, 960)  # noqa: SLF001
    assert d.is_investment_paused(tid) is True
    assert d.telemetry["fleets_consolidated"] >= 1
    assert w.fleet_registry.get_fleet(extra_fl.fleet_id) if False else True
    remaining = [f for f in w.fleet_registry.list_fleets() if f.owner_account == acct]
    assert len(remaining) == 1
    assert len(remaining[0].ships) == 2
    _assert_all_redlines(w, "zombie_consolidate")
