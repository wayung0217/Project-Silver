"""五大通商圈雙層制度、商引階梯、特許商首委任與官辦港務工程單元測試（Stage 1 / G9A）。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

import pytest

from silver_sim.fixed_point import Money
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import AccountId, AccountType
from silver_sim.shipbuilding import ShipyardTier
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def test_five_trade_circles_and_standing_tiers_tax_multipliers() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    pg = built.polity_governance
    assert len(pg.circle_ids) == 5

    player = AccountId(AccountType.PLAYER, "p1")
    built.ledger.register_account(player, Money.from_whole(500000, built.world_config.money_scale))
    pg.initialize_starting_standing(player, "hongkong")

    # 母圈大明開局 Tier 1（50 分），他圈 Tier 0（0 分）
    assert pg.standing_tier(player, "circle_ming") == 1
    assert pg.standing_points(player, "circle_ming") == 50
    assert pg.standing_tier(player, "circle_japan") == 0
    assert pg.tax_multiplier("hongkong", player) == Fraction(4, 5)
    assert pg.tax_multiplier("nagasaki", player) == Fraction(1, 1)

    # 無損 raw 累加：小額 0.5 兩（500 raw）不截斷，累積至 350 分達 Tier 2
    m_scale = built.world_config.money_scale
    pg.record_contribution("hongkong", player, 500, "market_trade")
    pg.record_contribution("hongkong", player, 500, "market_trade")
    assert pg.standing_raw(player, "circle_ming") == 50 * pg.divisor_raw + 1000

    # 2.0x 官方常態採辦 + 4.0x 應急權重驗證
    base_100 = 100 * m_scale
    before_raw = pg.standing_raw(player, "circle_ming")
    pg.record_contribution("hongkong", player, base_100, "buy_order_official_routine")
    assert pg.standing_raw(player, "circle_ming") - before_raw == 200 * m_scale
    pg.record_contribution("hongkong", player, base_100, "buy_order_official_emergency")
    assert pg.standing_raw(player, "circle_ming") - before_raw == 600 * m_scale

    # 推升至 Tier 2 -> 0.50 折扣；Tier 3 -> 0.30 折扣
    pg.record_contribution("hongkong", player, 3000 * m_scale, "market_trade")
    assert pg.standing_tier(player, "circle_ming") == 2
    assert pg.tax_multiplier("hongkong", player) == Fraction(1, 2)
    pg.record_contribution("hongkong", player, 9000 * m_scale, "market_trade")
    assert pg.standing_tier(player, "circle_ming") == 3
    assert pg.tax_multiplier("hongkong", player) == Fraction(3, 10)

    # 地租乘數預留接口全為 1.00
    assert pg.land_rent_multiplier("hongkong", player) == Fraction(1, 1)


def test_building_and_warship_hard_gates() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    pg = built.polity_governance

    player = AccountId(AccountType.PLAYER, "p_gate")
    pg.initialize_starting_standing(player, "hongkong")

    # 設棧前置：有駐船 + Tier 1
    assert pg.can_build_warehouse("hongkong", player, has_docked_fleet=False)[0] is False
    assert pg.can_build_warehouse("hongkong", player, has_docked_fleet=True)[0] is True
    assert pg.can_build_warehouse("nagasaki", player, has_docked_fleet=True)[0] is False

    # 置產前置：自家商棧 + Tier 2
    assert pg.can_build_property("hongkong", player, has_warehouse=False)[0] is False
    assert pg.can_build_property("hongkong", player, has_warehouse=True)[0] is False
    assert pg.can_commission_warship("hongkong", player)[0] is False

    pg.record_contribution("hongkong", player, 3500 * built.world_config.money_scale, "market_trade")
    assert pg.standing_tier(player, "circle_ming") == 2
    assert pg.can_build_property("hongkong", player, has_warehouse=False)[0] is False
    assert pg.can_build_property("hongkong", player, has_warehouse=True)[0] is True
    assert pg.can_commission_warship("hongkong", player)[0] is True


def test_governor_appointment_decay_and_isolated_public_project() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    pg = built.polity_governance
    w = built.world
    m_scale = built.world_config.money_scale

    player = AccountId(AccountType.PLAYER, "p_gov")
    built.ledger.register_account(player, Money.from_whole(100000, m_scale))
    pg.initialize_starting_standing(player, "ningbo")

    # 為玩家在寧波設商棧，並推高貢獻成為 Tier 3 第一名
    nb = w.get_city("ningbo")
    nb.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "ningbo", "p_gov")
    )
    pg.record_contribution("ningbo", player, 15000 * m_scale, "market_trade")
    assert pg.standing_tier(player, "circle_ming") == 3

    before_decay = pg.port_contribution_raw(player, "ningbo")
    recs = pg.run_governor_review(w, 180)
    nb_rec = next(r for r in recs if r.city_id == "ningbo")
    assert nb_rec.appointed_governor == player
    assert pg.governor_of_city("ningbo") == player
    assert nb.governor_account == player
    # 主政單港享 1 折商稅（0.10），同圈他港維持 3 折（0.30）
    assert pg.tax_multiplier("ningbo", player) == Fraction(1, 10)
    assert pg.tax_multiplier("hongkong", player) == Fraction(3, 10)
    # 貢獻衰減 0.50
    assert pg.port_contribution_raw(player, "ningbo") == before_decay // 2

    # 商首授權擴建寧波官辦船廠（小->中）：公庫為 0 時必須拒絕（絕不動用商首私庫），注資後僅扣 CITY_TREASURY
    from silver_sim.fixed_point import Quantity
    from silver_sim.ledger import MARS_POOL_ACCOUNT, ExpenseNature, MoneyFlowCategory, TransferSpec

    built2 = build_world_from_data(bundle, seed_override=42)
    pg2 = built2.polity_governance
    w2 = built2.world
    p2 = AccountId(AccountType.PLAYER, "p_gov2")
    built2.ledger.register_account(p2, Money.from_whole(100000, m_scale))
    nb2 = w2.get_city("ningbo")
    nb2.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "ningbo", "p_gov2")
    )
    pg2.record_contribution("ningbo", p2, 15000 * m_scale, "market_trade")
    pg2.run_governor_review(w2, 180)
    treasury2 = nb2.municipal_treasury_account
    assert built2.ledger.balance_of(treasury2).raw == 0
    with pytest.raises(ValueError, match="insufficient"):
        pg2.authorize_governor_port_project(w2, "ningbo", p2, "shipyard_to_medium", 180)

    # 合法注資寧波公庫 100,000 兩並同步記帳（模擬累計地租收入）
    fund_raw = 100000 * m_scale
    built2.ledger.transfer(
        180,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=treasury2,
            amount=Money(raw=fund_raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo="test_fund_treasury",
        ),
    )
    assert built2.accounting_engine is not None
    built2.accounting_engine._acct_bucket(treasury2).rent_income_raw += fund_raw

    p2_before = built2.ledger.balance_of(p2).raw
    t2_before = built2.ledger.balance_of(treasury2).raw
    proj = pg2.authorize_governor_port_project(w2, "ningbo", p2, "shipyard_to_medium", 180)
    assert proj.status == "gathering"
    assert built2.ledger.balance_of(p2).raw == p2_before
    assert built2.ledger.balance_of(treasury2).raw == t2_before - 50000 * m_scale

    # 補齊材料並跑完 20 天工期，驗證船廠升至 medium 且會計總帳 0 誤差
    for gid, req_raw in proj.required_raw.items():
        pg2.on_construction_delivery(
            "ningbo", proj.target_id, gid, Quantity(raw=req_raw, scale=built2.world_config.qty_scale)
        )
    for d in range(181, 201):
        pg2.advance_port_projects_day(w2, d)
    assert built2.shipbuilding_manager is not None
    assert built2.harbor_lighterage_manager is not None
    assert built2.accounting_engine is not None
    assert built2.shipbuilding_manager.facility_of("ningbo").tier is ShipyardTier.MEDIUM
    assert built2.harbor_lighterage_manager.harbor_depth_of("ningbo") is HarborDepth.SHALLOW
    assert built2.accounting_engine.verify_cash_reconciliation(w2).max_abs_diff_raw == 0
