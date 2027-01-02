"""G43-P8 第二批 Python 核心專項測試（經濟供需與官船漕運、AI 巨商智慧、海戰海盜兩階段戰術）。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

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
from silver_sim.naval_combat import (
    MOTIVE_CONVOY,
    MOTIVE_RAIDER,
    AmmoType,
    CombatOrder,
    CombatShipStatus,
)
from silver_sim.rival_tycoon_director import (
    DOCTRINE_GOOD_AFFINITY,
    LINER_MAX_ONE_WAY_HOLD_DEN,
    LINER_MAX_ONE_WAY_HOLD_NUM,
    PRIORITY_T2_T3_GOODS,
)
from silver_sim.world_data import build_world_from_data, load_world_data

ROOT_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT_DIR / "data"


def _make_world(seed: int = 42):
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=seed)
    return built.world, bundle, built


def _fund_account(world, acct: AccountId, taels: int, day_index: int = 0) -> None:
    try:
        world.ledger.balance_of(acct)
    except KeyError:
        world.ledger.register_account(acct, initial_balance=Money.zero(world.config.money_scale))
    ms = world.config.money_scale
    world.ledger.transfer(
        day_index,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=acct,
            amount=Money(raw=taels * ms, scale=ms),
            nature=ExpenseNature.PASSIVE,
            memo=f"g43_p8_b2_fund:{acct.entity_id}",
        ),
    )


def test_rice_rebalance_and_official_staple_tier3_cooldown_bypass() -> None:
    """任務 A: 稻米產能 1.05~1.10x、官船 Tier 3 洩洪不受商業冷卻阻擋且特產 > 24 天觸發、純洩洪不觸發冷卻。"""
    world, bundle, built = _make_world(seed=42)
    oss = world.official_staple_service
    assert oss is not None
    assert oss.config.high_glut_specialty_trigger_days == Fraction(24, 1)

    # 驗證 official_staple_21 已改為 yuegang <-> melaka 且全圖維持 21 條
    assert len(oss.official_trader_ids) == 21
    assert oss.route_ports_of("official_staple_21") == ("yuegang", "melaka")

    # 驗證 scatter trader band4_glut_export_priority_mult == 1.35 與 triangle_neighbor_pool_size == 12
    assert built.trader_ai.config.band4_glut_export_priority_mult == Fraction("1.35")
    assert built.trader_ai.advisor_config.triangle_neighbor_pool_size == 12

    # 模擬 yuegang <-> melaka，讓 melaka 的特產 tools 達 26 天（> 24 天且 < 舊 33 天）、yuegang 工具偏少（6 天）
    tid = "official_staple_21"
    fid = "official_staple_21_fleet"
    fleet = world.fleet_registry.get_fleet(fid)
    qs = world.config.qty_scale
    ms = world.config.money_scale

    orig_city = world.get_city("melaka")
    dest_city = world.get_city("yuegang")
    orig_ref = oss._stock_bundle(world, "melaka", "tools")[2]  # noqa: SLF001
    dest_ref = oss._stock_bundle(world, "yuegang", "tools")[2]  # noqa: SLF001
    assert orig_city.market.is_specialty("tools")

    # 將 melaka tools 設為 26 天、yuegang tools 設為 6 天
    target_orig_qty = Quantity.from_whole(int(orig_ref * 26) + 2, qs)
    cur_orig = orig_city.city_warehouse.quantity_of("tools")
    if cur_orig.raw > 0:
        orig_city.city_warehouse.withdraw("tools", cur_orig)
    orig_city.city_warehouse.deposit(
        "tools",
        target_orig_qty,
        unit_cost=Money.from_fraction(orig_city.market.price_model.profile_of("tools").base_price, ms, rounding=MoneyRounding.CITY_PAYS),
    )

    target_dest_qty = Quantity.from_whole(max(1, int(dest_ref * 6)), qs)
    cur_dest = dest_city.city_warehouse.quantity_of("tools")
    if cur_dest.raw > 0:
        dest_city.city_warehouse.withdraw("tools", cur_dest)
    dest_city.city_warehouse.deposit(
        "tools",
        target_dest_qty,
        unit_cost=Money.from_fraction(dest_city.market.price_model.profile_of("tools").base_price, ms, rounding=MoneyRounding.CITY_PAYS),
    )

    # 人工設定商業冷卻有效中（tick 100 < cooldown_until 200）
    cd_key = f"{tid}|yuegang"
    oss._commercial_cooldown_until[cd_key] = 200  # noqa: SLF001

    picks, is_emg = oss._plan_loads(world, "melaka", "yuegang", fleet, tick_idx=100)  # noqa: SLF001
    picked_goods = {g: u for g, u in picks}
    assert "tools" in picked_goods, f"商業冷卻期間，>24天特產 tools 仍須觸發 Tier 3 洩洪，實際: {picks}"
    assert "tools" not in oss._last_plan_tier1_goods, "Tier 3 tools 不應被標記為 Tier 1 商業救急"  # noqa: SLF001

    # 驗證純運載 Tier 3 洩洪貨（無其他商業急缺）時，handle_docked_fleet 不應更新/延長商業冷卻
    oss._commercial_cooldown_until.pop(cd_key, None)  # noqa: SLF001
    fleet._current_port_id = "melaka"  # noqa: SLF001
    oss._next_action_tick.pop(fid, None)  # noqa: SLF001
    for gid in oss.config.allowed_goods:
        if gid in oss.config.staple_relay_goods or gid == "tools":
            continue
        dr = dest_city.market.daily_consumption.consumption_of(gid)
        if dr > 0:
            dq = dest_city.city_warehouse.quantity_of(gid)
            if dq.to_fraction() < dr * 12:
                dest_city.city_warehouse.deposit(
                    gid,
                    Quantity.from_whole(int(dr * 12) + 2, qs),
                    unit_cost=Money.from_fraction(dest_city.market.price_model.profile_of(gid).base_price, ms, rounding=MoneyRounding.CITY_PAYS),
                )
    oss.handle_docked_fleet(world, fleet, "melaka", tick_idx=100)
    assert cd_key not in oss._commercial_cooldown_until, "純 Tier 3 洩洪出發不應觸發商業冷卻"  # noqa: SLF001


def test_rival_director_g43_goods_and_template_b_profit_per_space() -> None:
    """任務 B: meat/spices/raw_silk 權重、Template B 跨圈上限 2/3 與高單艙淨毛利額選貨。"""
    assert "meat" in PRIORITY_T2_T3_GOODS
    assert {"meat", "raw_silk"}.issubset(DOCTRINE_GOOD_AFFINITY["industrial_monopolist"])
    assert {"spices", "meat"}.issubset(DOCTRINE_GOOD_AFFINITY["ocean_galleon"])
    assert {"spices", "raw_silk"}.issubset(DOCTRINE_GOOD_AFFINITY["speculative_clipper"])
    assert "meat" in DOCTRINE_GOOD_AFFINITY["bulk_lifeline"]
    assert (LINER_MAX_ONE_WAY_HOLD_NUM, LINER_MAX_ONE_WAY_HOLD_DEN) == (2, 3)

    world, _, _ = _make_world(seed=42)
    rtd = world.rival_tycoon_director
    assert rtd is not None
    # 確認 standard / steady 檔位新數值
    assert rtd.config.trade_fleet_profiles["standard"].port_dwell_min_ticks == 24
    assert rtd.config.trade_fleet_profiles["standard"].port_dwell_max_ticks == 36
    assert rtd.config.trade_fleet_profiles["standard"].max_goods_per_dispatch == 3
    assert rtd.config.industry_profiles["steady"].industrial_review_interval_days == 45
    assert rtd.config.industry_profiles["steady"].greenfield_max_workshops_per_city == 2

    # 測試 Template B 評分：在兩港間同時讓 rice（低價高百分比）與 tools（高單艙淨利額）可貿易，
    # 確認 AI 優先挑選 tools 而非 rice，且過濾目的港 <= 0.50x base_price 之貨品。
    trader_id = next(iter(sorted(rtd.active_rival_ids)))
    fl = next(f for f in world.fleet_registry.list_fleets() if f.owner_account.entity_id == trader_id)
    pa, pb = "hongkong", "yuegang"
    qs = world.config.qty_scale
    ms = world.config.money_scale
    city_a = world.get_city(pa)
    city_b = world.get_city(pb)

    # 先將兩港的 rice 設成高百分比（pa=4兩 -> pb=12兩，+200%，但每件毛利僅 8 兩）
    # 將 tools 設成較低百分比但高毛利（pa=40兩 -> pb=80兩，+100%，每件毛利 40 兩）
    # 將其他商品價格壓平（兩港相同），並利用 fake snap_by_port 隔離測試 Template B 評分
    snap_a = {"goods": {}, "tick": 1}
    snap_b = {"goods": {}, "tick": 1}
    base_porcelain = city_a.market.price_model.profile_of("porcelain").base_price
    snap_a["goods"]["rice"] = {"price": Fraction(4, 1), "stock_raw": 500 * qs}
    snap_b["goods"]["rice"] = {"price": Fraction(12, 1), "stock_raw": 500 * qs}
    snap_a["goods"]["tools"] = {"price": Fraction(40, 1), "stock_raw": 500 * qs}
    snap_b["goods"]["tools"] = {"price": Fraction(80, 1), "stock_raw": 500 * qs}
    # porcelain 雖然絕對價差大，但目的港價格 <= 0.50 * base_px -> 必須被地板價過濾
    snap_a["goods"]["porcelain"] = {"price": base_porcelain * Fraction(1, 10), "stock_raw": 500 * qs}
    snap_b["goods"]["porcelain"] = {"price": base_porcelain * Fraction(2, 5), "stock_raw": 500 * qs}
    # meat 出發港庫存為 0 -> 必須被無貨過濾
    snap_a["goods"]["meat"] = {"price": Fraction(10, 1), "stock_raw": 0}
    snap_b["goods"]["meat"] = {"price": Fraction(90, 1), "stock_raw": 500 * qs}

    orig_tradable = rtd._known_port_tradable_goods  # noqa: SLF001
    orig_price = rtd._known_port_price  # noqa: SLF001
    orig_stock = rtd._known_port_stock_raw  # noqa: SLF001
    try:
        rtd._known_port_tradable_goods = lambda w, lp, sp, pid: ["rice", "tools", "porcelain", "meat"]  # noqa: SLF001
        rtd._known_port_price = lambda w, lp, sp, pid, gid: sp[pid]["goods"][gid]["price"]  # noqa: SLF001
        rtd._known_port_stock_raw = lambda w, lp, sp, pid, gid: sp[pid]["goods"][gid]["stock_raw"]  # noqa: SLF001
        route = rtd._build_template_b_route(  # noqa: SLF001
            world=world,
            trader_id=trader_id,
            cat=None,
            known_ports={pa, pb},
            live_ports=set(),
            snap_by_port={pa: snap_a, pb: snap_b},
            pair_counts={},
            avoid_pairs=set(),
            empty_thresh=2,
            fl=fl,
        )
    finally:
        rtd._known_port_tradable_goods = orig_tradable  # noqa: SLF001
        rtd._known_port_price = orig_price  # noqa: SLF001
        rtd._known_port_stock_raw = orig_stock  # noqa: SLF001

    assert route is not None
    buy_goods_at_a = [a.good_id for a in route.stops[0].actions if a.action_type.name == "BUY_FROM_MARKET"]
    assert buy_goods_at_a == ["tools"], f"應選高單艙淨毛利額的 tools，而非 rice/porcelain/meat，實際: {buy_goods_at_a}"


def test_naval_combat_raider_two_stage_ai_and_ambush_distance() -> None:
    """任務 C: 伏擊開戰距離 51 海丈、快船航速、單船鳥船受鏈彈攔截接舷、遇帶炮護航艦控距游鬥。"""
    world, _, built = _make_world(seed=42)
    nc = world.naval_combat
    assert nc is not None
    assert nc.config.raider_open_dist_range_mult_bps == 8500
    assert nc.config.retreat_axis_pad == 120
    assert built.ship_types["lancaran"].speed_cells_per_tick == Fraction("1.65")
    assert built.ship_types["sekibune"].speed_cells_per_tick == Fraction("1.70")

    # 情境 1：單艘無炮鳥船遇 lancaran 伏擊
    player_acct = AccountId(AccountType.PLAYER, "test_p_b2")
    _fund_account(world, player_acct, 50000)
    niao_spec = built.ship_types["niaochuan"]
    lanc_spec = built.ship_types["lancaran"]
    seki_spec = built.ship_types["sekibune"]
    guang_spec = built.ship_types["guangchuan"]

    m_ship = Ship(ship_id="m_niao_1", ship_type=niao_spec, crew_count=niao_spec.min_crew)
    m_fleet = world.fleet_registry.create_fleet(
        "fl_niao_test",
        owner_account=player_acct,
        port_id="hongkong",
        ships=(m_ship,),
        sea_chart=world.sea_chart,
    )
    p_ship = Ship(ship_id="p_lanc_1", ship_type=lanc_spec, crew_count=lanc_spec.max_crew)

    b1 = nc.start_battle(
        merchant_fleet=m_fleet,
        pirate_band_id="band_test",
        pirate_name_zh="測試海寇",
        pirate_ships=[p_ship],
        pirate_armory_pts=0,
        circle_gov_id="gov_ming",
        location_label="測試海域",
        bucket_id=0,
        current_tick=1,
        auto_delegate=True,
        attacker_motive=MOTIVE_RAIDER,
        defender_motive=MOTIVE_CONVOY,
    )
    assert b1.open_dist == 51, f"raider 伏擊開戰距離應為 60*0.85=51，實際 {b1.open_dist}"
    assert b1.axis_limit == 51 // 2 + 120

    # 第 1 回合即改以鏈彈射擊
    nc.step_battle_round(b1.battle_id, world, 1)
    ps1 = b1.pirate_ships[0]
    assert ps1.ammo is AmmoType.CHAIN, f"第 1 回合海盜應打鏈彈削帆，實際 {ps1.ammo}"
    assert any("改以鏈彈截帆追擊" in ln for ln in b1.logs), f"戰報應含截帆提示，實際: {b1.logs}"

    # 推進至戰鬥結束或敵帆受創切入接舷衝鋒
    saw_board_log = False
    for t in range(2, 60):
        rep = nc.step_battle_round(b1.battle_id, world, t)
        if any("見敵帆受創，發起接舷衝鋒" in ln for ln in b1.logs):
            saw_board_log = True
        if b1.resolved or rep is not None:
            break
    ms1 = b1.merchant_ships[0]
    assert ms1.sail_hp < nc.config.sail_max_hp or saw_board_log or b1.resolved, "單艘鳥船應受到鏈彈削帆或接舷攔截"
    for ln in b1.logs:
        assert "/" not in ln and "／" not in ln and "|" not in ln and "｜" not in ln

    # 情境 2：單艘 sekibune（接舷戰力弱於廣船）遇帶炮護航廣船時，應控距游鬥（SKIRMISH + CHAIN），不無腦直衝
    g_ship = Ship(ship_id="m_guang_1", ship_type=guang_spec, crew_count=guang_spec.max_crew)
    m_ship2 = Ship(ship_id="m_niao_2", ship_type=niao_spec, crew_count=niao_spec.min_crew)
    m_fleet2 = world.fleet_registry.create_fleet(
        "fl_convoy_test",
        owner_account=player_acct,
        port_id="hongkong",
        ships=(g_ship, m_ship2),
        sea_chart=world.sea_chart,
    )
    p_ship2 = Ship(ship_id="p_seki_1", ship_type=seki_spec, crew_count=max(1, seki_spec.min_crew))
    b2 = nc.start_battle(
        merchant_fleet=m_fleet2,
        pirate_band_id="band_test_2",
        pirate_name_zh="測試倭寇",
        pirate_ships=[p_ship2],
        pirate_armory_pts=0,
        circle_gov_id="gov_ming",
        location_label="測試外海",
        bucket_id=0,
        current_tick=10,
        auto_delegate=True,
        attacker_motive=MOTIVE_RAIDER,
        defender_motive=MOTIVE_CONVOY,
    )
    # 鎖定廣船為目標並驗證海盜在接舷戰力劣勢時採 SKIRMISH 控距削帆
    b2.pirate_ships[0].x = Fraction(25, 1)
    b2.pirate_ships[0].crew = 5
    b2.merchant_ships[0].x = Fraction(-25, 1)  # dist = 50 > 25
    b2.merchant_ships[0].crew = guang_spec.max_crew
    b2.merchant_ships[1].status = CombatShipStatus.ESCAPED_STANDBY
    nc._apply_motive_ai_for_ship(  # noqa: SLF001
        b2.pirate_ships[0],
        MOTIVE_RAIDER,
        [b2.merchant_ships[0]],
        Fraction(4, 1),
        Fraction(12, 1),
        0,
        0,
        b2.logs,
    )
    assert b2.pirate_ships[0].order is CombatOrder.SKIRMISH, "海盜遇帶炮強敵且接舷劣勢應採 SKIRMISH"
    assert b2.pirate_ships[0].ammo is AmmoType.CHAIN
    assert any("控距游鬥，改以鏈彈削帆" in ln for ln in b2.logs)
