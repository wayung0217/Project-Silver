"""《白銀世紀》G32A 宿敵三維難度設定、確定性停泊 FNV-1a、AI 併購總開關與永久玩家產權保護紅線測試。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path

from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import Ship
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.property_acquisition import (
    REJECT_TARGET_OWNED_BY_PLAYER,
    execute_housing_acquisition,
    execute_workshop_acquisition,
    quote_housing_acquisition,
    quote_workshop_acquisition,
)
from silver_sim.rival_fleet_evolver import (
    RivalFleetEvolver,
    compute_rival_capital_guard,
    parse_rival_tycoon_config,
    resolve_rival_profile,
)
from silver_sim.rival_tycoon_director import (
    RivalTycoonDirector,
    compute_deterministic_dwell_ticks,
)
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import HousingBuildingSpec, WorkshopState
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _load_rt_raw() -> dict:
    return json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))[
        "rival_tycoon"
    ]


def _make_world(seed: int = 42, rival_count: int = 4, preset_id: str = "steady"):
    bundle = load_world_data(DATA_DIR)
    return build_world_from_data(
        bundle,
        seed_override=seed,
        rival_count=rival_count,
        rival_starting_preset_id=preset_id,
    )


def _fund_account(world, acct: AccountId, taels: int, day_index: int = 1) -> None:
    m_scale = world.config.money_scale
    raw = taels * m_scale
    world.ledger.transfer(
        day_index,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=acct,
            amount=Money(raw=raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo=f"g32a_fund:{acct.entity_id}",
        ),
    )
    if world.accounting_engine is not None:
        world.accounting_engine._acct_bucket(acct).rent_income_raw += raw  # noqa: SLF001
        nf = world.accounting_engine._fleet_or_non_fleet_bucket(acct, None)  # noqa: SLF001
        if nf is not None:
            nf.rent_income_raw += raw


def test_g32a_difficulty_presets_and_custom_3d_combinations() -> None:
    raw = _load_rt_raw()
    cfg = parse_rival_tycoon_config(raw)
    assert cfg.property_acquisition_enabled is False
    assert cfg.forbid_acquiring_player_properties is True
    assert cfg.default_difficulty_preset == "standard"

    relaxed = resolve_rival_profile(cfg, difficulty_preset="relaxed")
    assert (relaxed.trade_fleet_id, relaxed.industry_id, relaxed.politics_id) == (
        "relaxed",
        "maritime_only",
        "benevolent",
    )
    assert relaxed.trade_fleet.port_dwell_min_ticks == 54
    assert relaxed.trade_fleet.port_dwell_max_ticks == 66
    assert relaxed.trade_fleet.max_goods_per_dispatch == 1
    assert relaxed.trade_fleet.initial_fleet_review_min_day_min == 120
    assert relaxed.trade_fleet.initial_fleet_review_min_day_max == 150
    assert relaxed.trade_fleet.max_fleets_general == 20
    assert relaxed.trade_fleet.max_fleets_wealthy == 20
    assert relaxed.trade_fleet.max_tramp_fleets == 1
    assert relaxed.industry.industrial_expansion_enabled is False
    assert relaxed.politics.ai_governor_allow_tariff_hike is False
    assert relaxed.politics.ai_governor_max_workshop_land_rent_mult == Fraction(1, 1)
    assert relaxed.politics.ai_governor_anti_rival_defense_enabled is False

    standard = resolve_rival_profile(cfg, difficulty_preset="standard")
    assert (standard.trade_fleet_id, standard.industry_id, standard.politics_id) == (
        "standard",
        "steady",
        "pragmatic",
    )
    assert standard.trade_fleet.port_dwell_min_ticks == 24
    assert standard.trade_fleet.port_dwell_max_ticks == 34
    assert standard.trade_fleet.max_goods_per_dispatch == 2
    assert standard.trade_fleet.initial_fleet_review_min_day_min == 60
    assert standard.trade_fleet.initial_fleet_review_min_day_max == 80
    assert standard.trade_fleet.max_fleets_general == 20
    assert standard.trade_fleet.max_fleets_wealthy == 20
    assert standard.trade_fleet.max_tramp_fleets == 2
    assert standard.industry.industrial_expansion_enabled is True
    assert standard.industry.max_warehouses_general == 2
    assert standard.politics.ai_governor_max_workshop_land_rent_mult == Fraction(5, 4)

    cutthroat = resolve_rival_profile(cfg, difficulty_preset="cutthroat")
    assert (cutthroat.trade_fleet_id, cutthroat.industry_id, cutthroat.politics_id) == (
        "cutthroat",
        "tycoon",
        "ruthless",
    )
    assert cutthroat.trade_fleet.port_dwell_min_ticks == 8
    assert cutthroat.trade_fleet.port_dwell_max_ticks == 14
    assert cutthroat.trade_fleet.max_goods_per_dispatch == 4
    assert cutthroat.trade_fleet.initial_fleet_review_min_day_min == 25
    assert cutthroat.trade_fleet.initial_fleet_review_min_day_max == 35
    assert cutthroat.trade_fleet.max_fleets_general == 20
    assert cutthroat.trade_fleet.max_fleets_wealthy == 20
    assert cutthroat.trade_fleet.max_tramp_fleets == 3
    assert cutthroat.politics.ai_governor_max_workshop_land_rent_mult is None
    assert cutthroat.politics.ai_governor_anti_rival_defense_enabled is True

    # 自訂三維混搭：休閒船運 + 實業巨擘 + 溫和政商
    custom = resolve_rival_profile(
        cfg,
        difficulty_preset="standard",
        trade_fleet="relaxed",
        industry="tycoon",
        politics="benevolent",
    )
    assert (custom.trade_fleet_id, custom.industry_id, custom.politics_id) == (
        "relaxed",
        "tycoon",
        "benevolent",
    )
    assert custom.trade_fleet.max_ships_per_fleet == 2
    assert custom.industry.max_warehouses_wealthy == 8
    assert custom.politics.ai_governor_allow_tariff_hike is False

    # Save/load 往返 + 舊存檔缺欄位向後相容
    d = RivalTycoonDirector(
        cfg,
        rival_doctrines={"t1": "bulk_lifeline"},
        rival_home_ports={"t1": "ningbo"},
        trade_fleet_profile="cutthroat",
        industry_profile="maritime_only",
        politics_profile="ruthless",
    )
    assert d.get_port_dwell_range() == (8, 14)
    saved = d.to_save_dict()
    assert saved["trade_fleet_profile"] == "cutthroat"
    assert saved["industry_profile"] == "maritime_only"
    assert saved["politics_profile"] == "ruthless"

    d2 = RivalTycoonDirector(
        cfg,
        rival_doctrines={"t1": "bulk_lifeline"},
        rival_home_ports={"t1": "ningbo"},
        difficulty_preset="relaxed",
    )
    d2.restore_save_dict(saved)
    assert d2.trade_fleet_profile == "cutthroat"
    assert d2.industry_profile == "maritime_only"
    assert d2.politics_profile == "ruthless"

    # 舊存檔缺少 3D key 時保留預設且不報錯
    legacy_state = {"starting_preset_id": "steady", "warehouses_established": 2}
    d2.restore_save_dict(legacy_state)
    assert d2.trade_fleet_profile == "cutthroat"

    ev = RivalFleetEvolver(
        cfg,
        rival_doctrines={"t1": "bulk_lifeline"},
        rival_home_ports={"t1": "ningbo"},
        difficulty_preset="relaxed",
    )
    assert ev.get_port_dwell_range() == (54, 66)
    ev_saved = ev.to_save_dict()
    assert ev_saved["trade_fleet_profile"] == "relaxed"
    ev2 = RivalFleetEvolver(
        cfg,
        rival_doctrines={"t1": "bulk_lifeline"},
        rival_home_ports={"t1": "ningbo"},
        difficulty_preset="cutthroat",
    )
    ev2.restore_save_dict(ev_saved)
    assert ev2.trade_fleet_profile == "relaxed"


def test_g32a_maritime_only_blocks_industry_but_keeps_zombie_heal_active() -> None:
    built = _make_world(rival_count=4, preset_id="wealthy")
    w = built.world
    cfg = parse_rival_tycoon_config(_load_rt_raw())
    tid = w.rival_tycoon_director.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = w.rival_tycoon_director._rival_home_ports[tid]  # noqa: SLF001

    _fund_account(w, acct, 300000, day_index=1)
    d = RivalTycoonDirector(
        cfg,
        rival_doctrines={tid: "industrial_monopolist"},
        rival_home_ports={tid: home},
        rival_starting_preset_id="wealthy",
        build_catalog=w.rival_build_catalog,
        difficulty_preset="relaxed",
    )
    assert d.industry_profile == "maritime_only"
    assert d.resolved_industry_profile().industrial_expansion_enabled is False

    # 1) 實業擴張方法一律阻擋
    cash, _, avail = compute_rival_capital_guard(w, tid, cfg)
    all_ports = set(w.list_city_ids())
    assert d._try_establish_branch_warehouse(w, tid, w.rival_build_catalog, all_ports, cash, avail, 15) is False  # noqa: SLF001
    assert d._try_start_housing(w, tid, w.rival_build_catalog, [home], cash, avail, 15) is False  # noqa: SLF001
    assert d._try_start_workshop(w, tid, w.rival_build_catalog, [home], cash, avail, 15) is False  # noqa: SLF001
    assert d._try_acquire_property(w, tid, [home], avail, distressed_only=False, cash=cash) is False  # noqa: SLF001

    # 2) on_day_end 仍必須執行防僵屍自癒（合併兩支同港長期閒置空艙船隊）
    base_fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    sh_proto = base_fl.ships[0]
    extra_sh = Ship(
        ship_id=f"{tid}_g32a_extra_ship",
        ship_type=sh_proto.ship_type,
        crew_count=sh_proto.crew_count,
        hull_scale=sh_proto.hull_scale,
        current_hull_raw=sh_proto.current_hull_raw,
    )
    extra_fl = w.fleet_registry.create_fleet(
        f"{tid}_g32a_idle_2",
        owner_account=acct,
        port_id=home,
        ships=(extra_sh,),
        sea_chart=w.sea_chart,
        home_port_id=home,
    )
    d._fleet_idle_days[base_fl.fleet_id] = cfg.zombie_idle_days_threshold + 2  # noqa: SLF001
    d._fleet_idle_days[extra_fl.fleet_id] = cfg.zombie_idle_days_threshold + 2  # noqa: SLF001
    d._fleet_last_state[base_fl.fleet_id] = (home, False, 0)  # noqa: SLF001
    d._fleet_last_state[extra_fl.fleet_id] = (home, False, 0)  # noqa: SLF001

    d.on_day_end(w, 30, 720)
    assert d.telemetry["fleets_consolidated"] >= 1
    assert d.telemetry["warehouses_established"] == 0
    assert d.telemetry["workshops_started"] == 0
    assert d.telemetry["housings_started"] == 0
    assert d.telemetry["properties_acquired"] == 0
    remaining = [f for f in w.fleet_registry.list_fleets() if f.owner_account == acct]
    assert len(remaining) == 1
    assert len(remaining[0].ships) == 2


def test_g32a_fnv1a_dwell_ticks_edge_cases_and_vectors() -> None:
    # 邊界條件
    assert compute_deterministic_dwell_ticks(42, 0, "f1", 4, 8) == 0
    assert compute_deterministic_dwell_ticks(42, -5, "f1", 4, 8) == 0
    assert compute_deterministic_dwell_ticks(42, 10, "f1", 0, 0) == 0
    assert compute_deterministic_dwell_ticks(42, 10, "f1", 4, -1) == 0
    assert compute_deterministic_dwell_ticks(42, 10, "f1", 5, 5) == 5
    assert compute_deterministic_dwell_ticks(42, 10, "f1", -3, 2) in range(0, 3)

    # 3 組跨語言黃金向量（供 Phase 2 GDScript 斷言逐位元一致）
    vectors = [
        (42, 120, "trader_east_fleet_1", 4, 8),
        (20260401, 576, "trader_he_fleet_2", 8, 12),
        (7, 1, "ming_海商_1", 0, 15),
    ]
    results = []
    for seed, tick, fid, mn, mx in vectors:
        v1 = compute_deterministic_dwell_ticks(seed, tick, fid, mn, mx)
        v2 = compute_deterministic_dwell_ticks(seed, tick, fid, mn, mx)
        assert v1 == v2
        assert mn <= v1 <= mx
        results.append((seed, tick, fid, mn, mx, v1))
    print(f"G32A_FNV1A_VECTORS={results}")


def test_g32a_mna_master_switch_and_permanent_player_guard() -> None:
    built = _make_world(rival_count=4, preset_id="wealthy")
    w = built.world
    raw = _load_rt_raw()
    tid = w.rival_tycoon_director.active_rival_ids[0]
    ai_acct = AccountId(AccountType.TRADER, tid)
    player = AccountId(AccountType.PLAYER, "p_mna_guard")
    city_id = w.rival_tycoon_director._rival_home_ports[tid]  # noqa: SLF001
    city = w.get_city(city_id)
    m_scale = w.config.money_scale

    w.ledger.register_account(player, Money.from_whole(500000, m_scale))
    _fund_account(w, ai_acct, 500000, day_index=1)
    # 雙方均開設私倉
    p_wh_id = WarehouseId(WarehouseOwnerType.PLAYER, city_id, player.entity_id)
    city.warehouse_registry.create_warehouse(p_wh_id)
    fee_raw = 5000 * m_scale
    w.establish_trader_warehouse(trader_id=tid, city_id=city_id, fee_raw=fee_raw)
    ai_wh_id = WarehouseId(WarehouseOwnerType.TRADER, city_id, tid)

    # 在該城放一座玩家工坊、一座玩家民宅與一座公產工坊
    p_ws = WorkshopState(
        workshop_id="ws_player_guard_1",
        owner_account=player,
        warehouse_id=p_wh_id,
        worker_class=ResidentClass.POOR,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="salt",
        full_output_qty=Quantity.from_whole(5, city.config.qty_scale),
        tier=2,
        completed_day=0,
    )
    city._workshops = (*city._workshops, p_ws)  # noqa: SLF001
    p_hb = HousingBuildingSpec(
        building_id="h_player_guard_1",
        owner_account=player,
        beds=40,
        location_score=100,
        zone_ring="inner_core",
        completed_day=0,
    )
    city._housing_buildings = (*city._housing_buildings, p_hb)  # noqa: SLF001

    pub_ws = next(
        ws for ws in city.workshops if ws.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
    )

    # 1) property_acquisition_enabled=False -> director 完全跳過 M&A
    raw_off = dict(raw)
    raw_off["property_acquisition_enabled"] = False
    d_off = RivalTycoonDirector(
        parse_rival_tycoon_config(raw_off),
        rival_doctrines={tid: "industrial_monopolist"},
        rival_home_ports={tid: city_id},
        rival_starting_preset_id="wealthy",
        build_catalog=w.rival_build_catalog,
        industry_profile="tycoon",
    )
    c, _, a = compute_rival_capital_guard(w, tid, d_off.config)
    assert d_off._try_acquire_property(w, tid, [city_id], a, distressed_only=True, cash=c) is False  # noqa: SLF001
    assert d_off._try_acquire_property(w, tid, [city_id], a, distressed_only=False, cash=c) is False  # noqa: SLF001

    # 2) 即使開啟 property_acquisition_enabled=True 且故意設 forbid_acquiring_player_properties=False，
    #    property_acquisition 仍永久拒絕 AI 對玩家工坊／民宅估值與收購（估值欄全 0）
    raw_on = dict(raw)
    raw_on["property_acquisition_enabled"] = True
    raw_on["forbid_acquiring_player_properties"] = False
    cfg_on = parse_rival_tycoon_config(raw_on)
    d_on = RivalTycoonDirector(
        cfg_on,
        rival_doctrines={tid: "industrial_monopolist"},
        rival_home_ports={tid: city_id},
        rival_starting_preset_id="wealthy",
        build_catalog=w.rival_build_catalog,
        industry_profile="tycoon",
    )
    # 提升 AI 商引至 tier 2 確保是永久紅線擋下而非商引不足
    if w.polity_governance is not None:
        w.polity_governance.record_contribution(city_id, ai_acct, 10000 * m_scale, "market_trade")
        w.polity_governance.record_contribution(city_id, player, 10000 * m_scale, "market_trade")

    mats = {"timber": Quantity.from_whole(10, city.config.qty_scale)}
    bpx = {"timber": Fraction(2, 1)}
    q_ws = quote_workshop_acquisition(
        city=city,
        workshop_id=p_ws.workshop_id,
        buyer_account=ai_acct,
        materials=mats,
        base_prices=bpx,
        cash_cost_ratio=Fraction("0.20"),
        buyer_warehouse_id=ai_wh_id,
    )
    assert q_ws.can_acquire is False
    assert q_ws.reject_reason == REJECT_TARGET_OWNED_BY_PLAYER
    assert q_ws.nav_value_raw == 0
    assert q_ws.earnings_value_raw == 0
    assert q_ws.final_price_raw == 0

    r_ws = execute_workshop_acquisition(
        city=city,
        workshop_id=p_ws.workshop_id,
        buyer_account=ai_acct,
        materials=mats,
        base_prices=bpx,
        cash_cost_ratio=Fraction("0.20"),
        buyer_warehouse_id=ai_wh_id,
    )
    assert r_ws.ok is False
    assert r_ws.error == REJECT_TARGET_OWNED_BY_PLAYER
    assert p_ws.owner_account == player

    q_hb = quote_housing_acquisition(
        city=city,
        building_id=p_hb.building_id,
        buyer_account=ai_acct,
        materials=mats,
        base_prices=bpx,
        cash_cost_ratio=Fraction("0.20"),
        buyer_warehouse_id=ai_wh_id,
    )
    assert q_hb.can_acquire is False
    assert q_hb.reject_reason == REJECT_TARGET_OWNED_BY_PLAYER
    assert q_hb.nav_value_raw == 0
    assert q_hb.earnings_value_raw == 0
    assert q_hb.final_price_raw == 0

    r_hb = execute_housing_acquisition(
        city=city,
        building_id=p_hb.building_id,
        buyer_account=ai_acct,
        materials=mats,
        base_prices=bpx,
        cash_cost_ratio=Fraction("0.20"),
        buyer_warehouse_id=ai_wh_id,
    )
    assert r_hb.ok is False
    assert r_hb.error == REJECT_TARGET_OWNED_BY_PLAYER
    assert p_hb.owner_account == player

    # Director 執行併購也不得動到玩家任何資產
    c2, _, a2 = compute_rival_capital_guard(w, tid, cfg_on)
    d_on._try_acquire_property(w, tid, [city_id], a2, distressed_only=True, cash=c2)  # noqa: SLF001
    assert p_ws.owner_account == player
    assert p_hb.owner_account == player

    # 3) 玩家依然可以正常收購公產
    r_p_buy = execute_workshop_acquisition(
        city=city,
        workshop_id=pub_ws.workshop_id,
        buyer_account=player,
        materials=mats,
        base_prices=bpx,
        cash_cost_ratio=Fraction("0.20"),
        accounting_engine=w.accounting_engine,
        buyer_warehouse_id=p_wh_id,
        current_day=100,
    )
    assert r_p_buy.ok is True
    updated_pub_ws = next(ws for ws in city.workshops if ws.workshop_id == pub_ws.workshop_id)
    assert updated_pub_ws.owner_account == player


def test_g32a_politics_profiles_gate_ai_governor_policy() -> None:
    built = _make_world(rival_count=4, preset_id="steady")
    w = built.world
    pg = built.polity_governance
    m_scale = built.world_config.money_scale
    city_id = "hongkong"
    city = w.get_city(city_id)

    ai_gov = AccountId(AccountType.TRADER, "tr_pol_gov")
    player = AccountId(AccountType.PLAYER, "p_pol_rival")
    built.ledger.register_account(ai_gov, Money.from_whole(100000, m_scale))
    built.ledger.register_account(player, Money.from_whole(100000, m_scale))

    # 確保米鹽充足且滿意度高
    for sg in ("rice", "salt"):
        if sg in city.market.price_model._profiles:  # noqa: SLF001
            target_qty = Quantity.from_whole(50000, city.config.qty_scale)
            cur_q = city.city_warehouse.quantity_of(sg)
            if target_qty.raw > cur_q.raw:
                city.city_warehouse.deposit(
                    sg,
                    Quantity(raw=target_qty.raw - cur_q.raw, scale=city.config.qty_scale),
                    Money.from_whole(1, m_scale),
                )
    mig_thr = city.config.satisfaction_config.migration_threshold
    city._satisfactions[ResidentClass.POOR] = mig_thr + Fraction(20, 1)  # noqa: SLF001
    city._workshops = [  # noqa: SLF001
        ws for ws in city._workshops if ws.owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER)
    ]

    city.warehouse_registry.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, city_id, player.entity_id))
    city._workshops = (  # noqa: SLF001
        *city._workshops,
        WorkshopState(
            workshop_id="ws_p_pol_1",
            owner_account=player,
            warehouse_id=WarehouseId(WarehouseOwnerType.PLAYER, city_id, player.entity_id),
            worker_class=ResidentClass.POOR,
            active_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="salt",
            full_output_qty=Quantity.from_whole(10, city.config.qty_scale),
            tier=2,
        ),
    )
    pg.record_contribution(city_id, ai_gov, 500000 * m_scale, "market_trade")
    pg.run_governor_review(w, 180)
    assert pg.governor_of_city(city_id) == ai_gov

    # 1) benevolent: 禁止加關稅（1% 不升到 2%）、地租上限 1.00x、關閉反對手防禦
    city.market.set_trade_tax_rate(Fraction(1, 100))
    pg._policy_cooldown_exempt[city_id] = True  # noqa: SLF001
    pg._last_policy_change_day.pop(city_id, None)  # noqa: SLF001
    decs_ben = pg.run_ai_governor_policy_review(
        w,
        180,
        politics_profile={
            "ai_governor_allow_tariff_hike": False,
            "ai_governor_max_workshop_land_rent_mult": "1.00",
            "ai_governor_anti_rival_defense_enabled": False,
        },
    )
    db = next(d for d in decs_ben if d["city_id"] == city_id)
    assert db["tariff_rate"] == Fraction(1, 100)
    assert db["non_gov_workshop_land_rent_mult"] <= Fraction(1, 1)
    assert db["politics_allow_tariff_hike"] is False

    # 2) pragmatic: 允許加稅（1% -> 2%），地租上限 1.25x（options=[0.80,1.00,3.00] -> 不會切到 3.00x）
    pg._policy_cooldown_exempt[city_id] = True  # noqa: SLF001
    pg._last_policy_change_day.pop(city_id, None)  # noqa: SLF001
    decs_prag = pg.run_ai_governor_policy_review(
        w,
        195,
        politics_profile={
            "ai_governor_allow_tariff_hike": True,
            "ai_governor_max_workshop_land_rent_mult": "1.25",
            "ai_governor_anti_rival_defense_enabled": False,
        },
    )
    dp = next(d for d in decs_prag if d["city_id"] == city_id)
    assert dp["tariff_rate"] == Fraction(2, 100)
    assert dp["non_gov_workshop_land_rent_mult"] <= Fraction(5, 4)
    assert dp["non_gov_workshop_land_rent_mult"] == Fraction(1, 1)

    # 3) ruthless: 無地租上限（直上 3.00x），啟用反對手防禦
    pg._policy_cooldown_exempt[city_id] = True  # noqa: SLF001
    pg._last_policy_change_day.pop(city_id, None)  # noqa: SLF001
    decs_ruth = pg.run_ai_governor_policy_review(
        w,
        210,
        politics_profile={
            "ai_governor_allow_tariff_hike": True,
            "ai_governor_max_workshop_land_rent_mult": "",
            "ai_governor_anti_rival_defense_enabled": True,
        },
    )
    dr = next(d for d in decs_ruth if d["city_id"] == city_id)
    assert dr["non_gov_workshop_land_rent_mult"] == Fraction(3, 1)
    assert dr["politics_anti_rival_defense_enabled"] is True

    # 4) director 預設綁定讀取（不傳 override 時讀 world.rival_tycoon_director）
    w.rival_tycoon_director.set_profiles(politics_profile="ruthless")
    pg._policy_cooldown_exempt[city_id] = True  # noqa: SLF001
    pg._last_policy_change_day.pop(city_id, None)  # noqa: SLF001
    decs_dir = pg.run_ai_governor_policy_review(w, 225)
    dd = next(d for d in decs_dir if d["city_id"] == city_id)
    assert dd["non_gov_workshop_land_rent_mult"] == Fraction(3, 1)
    assert dd["politics_anti_rival_defense_enabled"] is True
