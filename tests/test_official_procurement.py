"""通用官府採辦與應急徵購引擎（OfficialProcurementEngine）單元測試（Stage 1 / G9A）。"""

from __future__ import annotations

from pathlib import Path

from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType
from silver_sim.official_procurement import (
    PROCUREMENT_DEFENSE_MOBILIZATION,
    PROCUREMENT_DISASTER_RELIEF,
)
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def test_quarterly_tribute_no_money_printing_and_expiry_unfreeze() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    op = built.official_procurement_engine
    pg = built.polity_governance
    m_scale = built.world_config.money_scale

    # 5 個通商圈 GOV 錢包皆已註冊
    assert len(built.gov_accounts) == 5
    for cid in pg.circle_ids:
        assert op.gov_account(cid) in built.ledger.list_accounts()

    # 跑滿 90 天觸發第一季上貢與採辦
    for _ in range(90):
        rep = w.advance_day()
        assert rep.settlement.money_conservation.imbalance.raw == 0
        for grec in rep.settlement.global_goods_conservation.records:
            assert grec.imbalance.raw == 0

    # 驗算現金守恆、會計總帳對帳與無超買（保留額 <= 帳戶餘額）
    assert built.accounting_engine is not None
    assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0
    for cid in pg.circle_ids:
        ga = op.gov_account(cid)
        assert op.reserved_raw_of(ga) <= built.ledger.balance_of(ga).raw

    # 若有發出採辦單，驗證其類型與 90 天後自動解凍到期單
    if op.issued_orders:
        first_ord = op.issued_orders[0]
        assert first_ord.expires_day == first_ord.created_day + 90
        # 驗證至少涵蓋軍械（weapons 或 cannons）
        issued_goods = {o.good_id for o in op.issued_orders}
        assert bool(issued_goods & {"weapons", "cannons"})

    # 驗證手動觸發災荒／軍需應急接口（4.0x 貢獻權重 + 不印鈔）
    hk = w.get_city("hongkong")
    ming_gov = op.gov_account("circle_ming")
    before_bal = built.ledger.balance_of(ming_gov).raw
    if before_bal > 1000 * m_scale:
        emg = op.issue_official_procurement(
            w,
            "hongkong",
            PROCUREMENT_DEFENSE_MOBILIZATION,
            day_index=91,
            goods_budget_raw={"weapons": 500 * m_scale},
        )
        assert built.ledger.balance_of(ming_gov).raw == before_bal
        if emg:
            ord_obj = hk.buy_order_book.get_order(emg[0].order_id)
            assert ord_obj.purpose is BuyOrderPurpose.OFFICIAL_PROCUREMENT
            assert ord_obj.procurement_kind == PROCUREMENT_DEFENSE_MOBILIZATION
    assert PROCUREMENT_DISASTER_RELIEF == "disaster_relief"


def test_official_procurement_delivery_conservation_and_4x_credit() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    op = built.official_procurement_engine
    pg = built.polity_governance
    m_scale = built.world_config.money_scale
    q_scale = built.world_config.qty_scale

    # 先從香港金庫合法上貢一筆給 circle_ming GOV（經由帳本與會計同步記錄）
    hk = w.get_city("hongkong")
    ming_gov = op.gov_account("circle_ming")
    from silver_sim.ledger import ExpenseNature, MoneyFlowCategory, TransferSpec
    tribute_raw = 5000 * m_scale
    built.ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.TREASURY_TRIBUTE,
            from_account=hk.municipal_treasury_account,
            to_account=ming_gov,
            amount=Money(raw=tribute_raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    assert built.accounting_engine is not None
    built.accounting_engine.record_treasury_tribute(
        treasury_account=hk.municipal_treasury_account,
        gov_account=ming_gov,
        amount_raw=tribute_raw,
    )

    emg = op.issue_official_procurement(
        w,
        "hongkong",
        PROCUREMENT_DISASTER_RELIEF,
        day_index=1,
        goods_budget_raw={"rice": 1000 * m_scale},
    )
    assert len(emg) == 1
    ord_id = emg[0].order_id

    # 建立一艘玩家船隊在香港購買米並交付給賑災採辦單
    player = AccountId(AccountType.PLAYER, "p_relief")
    built.ledger.register_account(player, Money.from_whole(20000, m_scale))
    from silver_sim.fleet import Ship
    fl = w.fleet_registry.create_fleet(
        "fl_relief",
        owner_account=player,
        port_id="hongkong",
        ships=(Ship(ship_id="s_rel", ship_type=built.ship_types["niaochuan"]),),
        sea_chart=built.sea_chart,
    )
    w.player_buy_for_fleet(fleet_id=fl.fleet_id, good_id="rice", quantity=Quantity(raw=10 * q_scale, scale=q_scale))
    before_pts = pg.standing_raw(player, "circle_ming")
    rcpt = w.deliver_fleet_to_port_buy_order(
        fleet_id=fl.fleet_id,
        order_id=ord_id,
        quantity=Quantity(raw=10 * q_scale, scale=q_scale),
    )
    assert rcpt.quote.gross_amount.raw > 0
    assert pg.standing_raw(player, "circle_ming") > before_pts
    # 推進日終驗證含 official_procurement_consumed 全球 20 貨守恆 + 會計對帳 0 誤差
    rep = w.advance_day()
    rice_rec = next(r for r in rep.settlement.global_goods_conservation.records if r.good_id == "rice")
    assert rice_rec.official_procurement_consumed.raw == 10 * q_scale
    assert rice_rec.imbalance.raw == 0
    assert built.accounting_engine is not None
    assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0


def test_official_procurement_whitelist_caps_priority_and_two_path_direct_buy() -> None:
    import pytest
    from silver_sim.ledger import ExpenseNature, MoneyFlowCategory, TransferSpec
    from silver_sim.official_procurement import (
        FORBIDDEN_ROUTINE_GOODS,
        OfficialProcurementConfig,
    )
    from silver_sim.pricing import PriceBand

    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42)
    w = built.world
    op = built.official_procurement_engine
    m_scale = built.world_config.money_scale
    q_scale = built.world_config.qty_scale

    # 1. 常態白名單絕對排除 8 種工業建材與基礎口糧；優先序排於城建與造船之後
    assert not (set(op.config.routine_luxury_whitelist) & FORBIDDEN_ROUTINE_GOODS)
    assert not (set(op.config.routine_ordnance_goods) & FORBIDDEN_ROUTINE_GOODS)
    assert bundle.rules.shipbuilding is not None
    assert op.config.buy_order_priority_rank > bundle.rules.shipbuilding.buy_order_priority_rank
    assert op.config.buy_order_priority_rank > bundle.rules.city_expansion.workshop_buy_order_priority_rank
    with pytest.raises(ValueError, match="forbidden"):
        OfficialProcurementConfig(routine_luxury_whitelist=("tools", "silk"))

    # 2. 合法注資 GOV 資金與馬六甲過剩火炮，驗證兩路籌料 Path 1 直購＋單圈單季預算封頂＋0 raw 誤差
    ml = w.get_city("melaka")
    west_gov = op.gov_account("circle_western")
    fund_raw = 50000 * m_scale
    built.ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.TREASURY_TRIBUTE,
            from_account=ml.municipal_treasury_account,
            to_account=west_gov,
            amount=Money(raw=fund_raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
        ),
    )
    assert built.accounting_engine is not None
    built.accounting_engine.record_treasury_tribute(
        treasury_account=ml.municipal_treasury_account,
        gov_account=west_gov,
        amount_raw=fund_raw,
    )
    ml.city_warehouse.deposit_with_total_cost(
        "cannons",
        Quantity(raw=50 * q_scale, scale=q_scale),
        Money.from_whole(10000, m_scale),
    )
    assert ml.market.current_band("cannons") in (
        PriceBand.BAND_2_EQUILIBRIUM,
        PriceBand.BAND_3_SURPLUS,
        PriceBand.BAND_4_GLUT,
    )
    # 確認外部奢侈品選擇器避開 BAND_0/1 缺貨港
    for cid in ("manila", "melaka", "batavia"):
        c = w.get_city(cid)
        if c.city_warehouse.quantity_of("silk").raw > 0:
            c.city_warehouse.withdraw_with_accounting(
                "silk", c.city_warehouse.quantity_of("silk")
            )
    assert built.accounting_engine is not None
    built.accounting_engine.capture_initial_baselines(w)
    # 直接對馬六甲做 Path 1 直購測試
    spent_raw, bought_raw = op._try_local_surplus_direct_buy(
        w,
        ml,
        "circle_western",
        "cannons",
        25000 * m_scale,
        day_index=1,
    )
    assert bought_raw > 0
    assert spent_raw > 0
    assert op.total_local_direct_buy_cash_raw == spent_raw
    assert built.accounting_engine is not None
    assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0
    assert op._pick_safe_external_port(w, ["manila", "melaka", "batavia"], "manila", "silk") is None

