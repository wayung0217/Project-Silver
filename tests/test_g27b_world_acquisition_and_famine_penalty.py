"""G27B 專項驗收測試：世界層 M&A 產權收購接線、宿敵併購決策與飢荒問責聲望扣減。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

import silver_sim as ss
from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, ExpenseNature, MoneyFlowCategory, TransferSpec
from silver_sim.property_acquisition import (
    REJECT_GOVERNOR_ASSET_PROTECTED,
    REJECT_STANDING_TIER_TOO_LOW,
    REJECT_TARGET_OWNED_BY_PLAYER,
    VALUATION_BASIS_NAV_FLOOR,
)
from silver_sim.settlement import ResidentClass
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


def test_economy_rules_property_acquisition_config_and_exports() -> None:
    bundle = load_world_data(DATA_DIR)
    raw_pa = bundle.rules.property_acquisition_raw
    assert raw_pa is not None
    cfg = ss.parse_property_acquisition_config(raw_pa)
    assert cfg.days_per_year == 360
    assert cfg.rolling_window_days == 30
    assert cfg.protection_cooldown_days == 90
    assert cfg.zone_multipliers["inner_core"] == Fraction("1.50")
    assert cfg.zone_multipliers["city_outer"] == Fraction("1.25")
    assert cfg.zone_multipliers["suburb"] == Fraction("1.10")
    assert cfg.workshop_shell_multipliers_by_tier[1] == Fraction("2.50")
    assert cfg.workshop_shell_multipliers_by_tier[2] == Fraction("3.00")
    assert cfg.workshop_shell_multipliers_by_tier[3] == Fraction("3.50")
    assert cfg.workshop_ebitda_years_multiple == Fraction("1.00")
    assert cfg.housing_noi_years_multiple == Fraction("3.00")
    assert cfg.public_control_premium == Fraction("1.00")
    assert cfg.hostile_rival_control_premium == Fraction("1.30")
    assert cfg.protect_incumbent_governor_assets is True
    assert hasattr(ss, "quote_workshop_acquisition")
    assert hasattr(ss, "execute_housing_acquisition")


def test_world_ma_standing_gate_governor_protection_and_grid_owner_sync() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    pg = built.polity_governance
    city_id = "hongkong"
    sim = w.get_city(city_id)
    grid = w.city_grid_of(city_id)
    assert grid is not None

    rival_ids = list(w.rival_tycoon_director.active_rival_ids)
    buyer_id = rival_ids[0]
    rival2_id = rival_ids[1]
    buyer_acct = built.trader_accounts[buyer_id]
    rival2_acct = built.trader_accounts[rival2_id]

    _top_up_account(w, buyer_acct, 500000)
    _top_up_account(w, rival2_acct, 500000)
    assert w.establish_trader_warehouse(trader_id=buyer_id, city_id=city_id, fee_raw=0)
    assert w.establish_trader_warehouse(trader_id=rival2_id, city_id=city_id, fee_raw=0)

    # 先確認未達二階商引時會被 standing_tier_too_low 攔截
    ws_target = next(ws for ws in sim.workshops if ws.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY))
    # 清零商引確保低於二階
    c_key = (buyer_acct, pg.circle_of_city(city_id))
    pg._circle_standing_raw[c_key] = 0  # noqa: SLF001
    q_low = w.quote_workshop_acquisition(buyer_acct, city_id, ws_target.workshop_id)
    assert not q_low.can_acquire
    assert q_low.reject_reason == REJECT_STANDING_TIER_TOO_LOW

    # 賦予二階商引並驗證地段從 city_grid 讀取
    _grant_standing_tier(pg, buyer_acct, city_id, 2)
    expected_zone = grid.zone_ring_of_building(ws_target.workshop_id, "city_outer")
    q_ok = w.quote_workshop_acquisition(buyer_acct, city_id, ws_target.workshop_id)
    assert q_ok.can_acquire, f"Expected acquirable, got {q_ok.reject_reason}"
    assert q_ok.zone_ring == expected_zone

    bal_before = w.ledger.balance_of(buyer_acct).raw
    res = w.execute_workshop_acquisition(buyer_acct, city_id, ws_target.workshop_id)
    assert res.ok
    assert w.ledger.balance_of(buyer_acct).raw == bal_before - q_ok.final_price_raw
    assert grid.buildings[ws_target.workshop_id].owner_id == buyer_id

    # 驗證過戶後設 buyer_acct 為現任商首時，受保護不可被 rival2 敵意收購
    _grant_standing_tier(pg, rival2_acct, city_id, 2)
    pg.set_governor(city_id, buyer_acct)
    # 跳過 90 天冷卻後仍因商首保護被拒絕
    w._current_day += 100  # noqa: SLF001
    q_gov = w.quote_workshop_acquisition(rival2_acct, city_id, ws_target.workshop_id)
    assert not q_gov.can_acquire
    assert q_gov.reject_reason == REJECT_GOVERNOR_ASSET_PROTECTED

    # 驗證民宅雙軌收購與 city_grid owner 同步
    hb_target = next(
        hb for hb in sim.housing_buildings
        if hb.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
    )
    q_h = w.quote_housing_acquisition(buyer_acct, city_id, hb_target.building_id)
    assert q_h.can_acquire
    res_h = w.execute_housing_acquisition(buyer_acct, city_id, hb_target.building_id)
    assert res_h.ok
    assert grid.buildings[hb_target.building_id].owner_id == buyer_id

    # 驗證絕不可收購玩家 PLAYER 資產
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    w.ledger.register_account(player_acct, Money(raw=100000 * w.config.money_scale, scale=w.config.money_scale))
    sim.transfer_housing_ownership(
        building_id=hb_target.building_id,
        new_owner_account=player_acct,
        acquired_day=0,
    )
    q_player = w.quote_housing_acquisition(rival2_acct, city_id, hb_target.building_id)
    assert not q_player.can_acquire
    assert q_player.reject_reason == REJECT_TARGET_OWNED_BY_PLAYER

    # 驗證會計與金錢守恆 0 raw
    assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0
    assert built.accounting_engine.verify_fleet_to_owner_reconciliation(w).max_abs_diff_raw == 0
    assert built.accounting_engine.verify_city_lord_division_reconciliation(w).max_abs_diff_raw == 0


def test_rival_director_distressed_snipe_and_full_grid_acquisition() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    pg = built.polity_governance
    rtd = w.rival_tycoon_director
    assert rtd is not None

    rival_ids = list(rtd.active_rival_ids)
    assert rival_ids
    tid = rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    city_id = "hongkong"
    sim = w.get_city(city_id)

    _top_up_account(w, acct, 1000000)
    assert w.establish_trader_warehouse(trader_id=tid, city_id=city_id, fee_raw=0)
    _grant_standing_tier(pg, acct, city_id, 2)

    # 製造一座已過保護期、停工虧損觸發 nav_floor 之同行工坊（非 PLAYER）
    other_tid = next(x for x in rival_ids if x != tid)
    other_acct = AccountId(AccountType.TRADER, other_tid)
    other_wh = w.establish_trader_warehouse(trader_id=other_tid, city_id=city_id, fee_raw=0)
    assert other_wh
    target_ws = next(
        ws for ws in sim.workshops
        if ws.output_good_id in ("cloth", "tools", "liquor", "silk", "porcelain", "salt", "tea")
        and ws.owner_account.account_type in (AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY)
    )
    sim.transfer_workshop_ownership(
        workshop_id=target_ws.workshop_id,
        new_owner_account=other_acct,
        new_warehouse_id=w.get_trader_warehouse(city_id, other_tid).warehouse_id,
        acquired_day=0,
    )
    sim.mothball_workshop(target_ws.workshop_id, day=1)
    # 推過 90 天冷卻期
    w._current_day = 100  # noqa: SLF001
    q = w.quote_workshop_acquisition(acct, city_id, target_ws.workshop_id)
    assert q.can_acquire
    assert q.valuation_basis == VALUATION_BASIS_NAV_FLOOR

    from dataclasses import replace as _dc_replace
    rtd._config = _dc_replace(rtd._config, property_acquisition_enabled=True)  # noqa: SLF001
    ok = rtd._try_acquire_property(  # noqa: SLF001
        w, tid, [city_id], Fraction(900000, 1), distressed_only=True
    )
    assert ok
    assert rtd.telemetry["properties_acquired"] >= 1
    assert rtd.telemetry["workshops_acquired"] >= 1
    assert any(
        b.kind == "workshop" and b.owner_id == tid
        for b in w.city_grid_of(city_id).buildings.values()
    )
    assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0


def test_famine_accountability_penalizes_governor_and_mothballed_staple_owners() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    pg = built.polity_governance
    city_id = "hongkong"
    sim = w.get_city(city_id)

    rival_ids = list(w.rival_tycoon_director.active_rival_ids)
    gov_acct = built.trader_accounts[rival_ids[0]]
    hoarder_acct = built.trader_accounts[rival_ids[1]]
    _grant_standing_tier(pg, gov_acct, city_id, 3)
    _grant_standing_tier(pg, hoarder_acct, city_id, 2)
    pg.set_governor(city_id, gov_acct)

    # 讓該港擁有 hoarder 封存的糧鹽坊
    staple_ws = next((ws for ws in sim.workshops if ws.output_good_id in ("rice", "salt")), None)
    assert staple_ws is not None
    assert w.establish_trader_warehouse(trader_id=rival_ids[1], city_id=city_id, fee_raw=0)
    sim.transfer_workshop_ownership(
        workshop_id=staple_ws.workshop_id,
        new_owner_account=hoarder_acct,
        new_warehouse_id=w.get_trader_warehouse(city_id, rival_ids[1]).warehouse_id,
        acquired_day=1,
    )
    sim.mothball_workshop(staple_ws.workshop_id, day=1)

    # 製造饑荒：平民滿意度 < leave_threshold 且 rice 嚴重缺貨 (清空市倉糧食)
    sim._satisfactions[ResidentClass.POOR] = Fraction(15, 1)  # noqa: SLF001
    rice_have = sim.city_warehouse.quantity_of("rice")
    if rice_have.raw > 0:
        sim.city_warehouse.withdraw("rice", rice_have)
    salt_have = sim.city_warehouse.quantity_of("salt")
    if salt_have.raw > 0:
        sim.city_warehouse.withdraw("salt", salt_have)

    circle_id = pg.circle_of_city(city_id)
    gov_pts_before = pg.standing_points(gov_acct, circle_id)
    hoarder_pts_before = pg.standing_points(hoarder_acct, circle_id)

    events = pg.run_famine_accountability_check(w, day_index=10)
    assert any(e["reason"] == "famine_governor" and e["city_id"] == city_id for e in events)
    assert any(e["reason"] == "famine_mothballed_staple_workshop" and e["workshop_id"] == staple_ws.workshop_id for e in events)

    assert pg.standing_points(gov_acct, circle_id) == max(0, gov_pts_before - pg.config.famine_governor_daily_standing_penalty_points)
    assert pg.standing_points(hoarder_acct, circle_id) == max(0, hoarder_pts_before - pg.config.famine_mothball_daily_standing_penalty_points)

    # 連續扣減不變負
    for _ in range(500):
        pg.penalize_standing_points(city_id, gov_acct, 100)
    assert pg.standing_points(gov_acct, circle_id) == 0
    assert pg.port_contribution_raw(gov_acct, city_id) == 0
