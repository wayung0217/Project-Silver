"""G28 商首四大特權世界層閉環與零魔術數字 AI 商首（連任不等式／養套殺／拉弗曲線）專項測試。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path

import pytest

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.shipbuilding import ShipbuildingStatus, ShipyardTier
from silver_sim.simulation import WorkshopState
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _make_world(seed: int = 42):
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=seed)
    return built


def _fund_account(world, acct: AccountId, taels: int, day_index: int = 1) -> None:
    m_scale = world.world_config.money_scale if hasattr(world, "world_config") else world.config.money_scale
    raw = taels * m_scale
    world.ledger.transfer(
        day_index,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=acct,
            amount=Money(raw=raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo=f"test_fund:{acct.entity_id}",
        ),
    )
    if world.accounting_engine is not None:
        world.accounting_engine._acct_bucket(acct).rent_income_raw += raw  # noqa: SLF001


def _appoint_governor(built, city_id: str, acct: AccountId, day_index: int = 180) -> None:
    pg = built.polity_governance
    w = built.world
    m_scale = built.world_config.money_scale
    city = w.get_city(city_id)
    if acct.account_type is AccountType.PLAYER:
        wid = WarehouseId(WarehouseOwnerType.PLAYER, city_id, acct.entity_id)
        try:
            city.warehouse_registry.get_warehouse(wid)
        except Exception:
            city.warehouse_registry.create_warehouse(wid)
    pg.record_contribution(city_id, acct, 50000 * m_scale, "market_trade")
    pg.run_governor_review(w, day_index)
    assert pg.governor_of_city(city_id) == acct


def _add_private_workshop(city, ws_id: str, owner: AccountId, tier: int = 1) -> WorkshopState:
    from silver_sim.settlement import ResidentClass

    wid = WarehouseId(
        WarehouseOwnerType.PLAYER if owner.account_type is AccountType.PLAYER else WarehouseOwnerType.TRADER,
        city.city_id,
        owner.entity_id,
    )
    ws = WorkshopState(
        workshop_id=ws_id,
        owner_account=owner,
        warehouse_id=wid,
        worker_class=ResidentClass.POOR,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="salt",
        full_output_qty=Quantity.from_whole(10, city.config.qty_scale),
        tier=tier,
    )
    city._workshops.append(ws)  # noqa: SLF001
    return ws


def test_g28_config_loaded_with_zero_double_discount() -> None:
    built = _make_world()
    pg = built.polity_governance
    cfg = pg.config
    assert cfg.tier_thresholds_points[3] == 700
    assert cfg.governor_local_tax_multiplier == Fraction(0, 1)
    assert cfg.governor_local_land_rent_multiplier == Fraction(1, 1)
    assert cfg.governor_dividend_rate == Fraction(12, 100)
    assert cfg.governor_shipyard_fee_multiplier == Fraction(85, 100)
    assert cfg.governor_self_land_rent_multiplier == Fraction(50, 100)
    assert cfg.governor_tariff_options == (
        Fraction(1, 100),
        Fraction(2, 100),
        Fraction(4, 100),
    )
    assert cfg.governor_workshop_land_rent_options == (
        Fraction(80, 100),
        Fraction(1, 1),
        Fraction(3, 1),
    )
    assert cfg.governor_policy_review_interval_days == 15
    assert cfg.ai_governor_upgrade_safety_mult == Fraction(125, 100)


def test_g28_privilege_1_dividend_and_reserve_floor_cap() -> None:
    built = _make_world()
    w = built.world
    pg = built.polity_governance
    m_scale = built.world_config.money_scale
    city_id = "ningbo"
    city = w.get_city(city_id)
    treasury = city.municipal_treasury_account
    player = AccountId(AccountType.PLAYER, "p_div")
    built.ledger.register_account(player, Money.from_whole(10000, m_scale))
    _appoint_governor(built, city_id, player, day_index=180)

    floor_raw = Money.from_fraction(
        pg.config.governor_dividend_treasury_floor,
        m_scale,
        rounding=MoneyRounding.CITY_RECEIVES,
    ).raw
    assert floor_raw == 5000 * m_scale

    # 情況 A：公庫不高於商首分紅安全底線（5,000 兩）時分紅為 0，不得掏空公庫
    _fund_account(w, treasury, 5000, day_index=181)
    pg.record_daily_city_tax(city_id, 5000 * m_scale)
    pg.record_daily_land_rent(city_id, 5000 * m_scale)
    p_before = built.ledger.balance_of(player).raw
    payouts = pg.settle_daily_governor_dividends(w, 181)
    assert payouts == ()
    assert built.ledger.balance_of(player).raw == p_before

    # 情況 B：公庫僅高於底線 500 兩（5,500 兩），應發 12% * 10,000 = 1,200 兩，但須被截斷為 500 兩
    _fund_account(w, treasury, 500, day_index=182)
    assert built.ledger.balance_of(treasury).raw == floor_raw + 500 * m_scale
    pg.record_daily_city_tax(city_id, 6000 * m_scale)
    pg.record_daily_land_rent(city_id, 4000 * m_scale)
    payouts_cap = pg.settle_daily_governor_dividends(w, 182)
    assert len(payouts_cap) == 1
    assert payouts_cap[0]["payout_raw"] == 500 * m_scale
    assert built.ledger.balance_of(treasury).raw == floor_raw
    assert built.ledger.balance_of(player).raw == p_before + 500 * m_scale

    # 情況 C：公庫充裕時實發完整 floor(inflow * 12%)
    _fund_account(w, treasury, 20000, day_index=183)
    pg.record_daily_city_tax(city_id, 3000 * m_scale)
    pg.record_daily_land_rent(city_id, 2000 * m_scale)
    payouts_full = pg.settle_daily_governor_dividends(w, 183)
    assert payouts_full[0]["payout_raw"] == 600 * m_scale
    stats = pg.governor_dividend_stats(city_id, player)
    assert stats["term_dividend_raw"] == 1100 * m_scale
    assert stats["city_total_dividend_raw"] == 1100 * m_scale
    assert stats["account_total_dividend_raw"] == 1100 * m_scale

    # 會計調節誤差必須為 0 raw
    assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0
    gb = built.accounting_engine.account_bucket_of(player)
    assert gb.governor_dividend_income_raw == 1100 * m_scale
    assert gb.total_revenue_raw == 0


def test_g28_privilege_2_3_4_tax_exempt_shipyard_discount_and_no_double_discount() -> None:
    built = _make_world()
    w = built.world
    pg = built.polity_governance
    sb = w.shipbuilding_manager
    m_scale = built.world_config.money_scale
    city_id = "yuegang"
    city = w.get_city(city_id)
    player = AccountId(AccountType.PLAYER, "p_priv")
    built.ledger.register_account(player, Money.from_whole(500000, m_scale))
    _appoint_governor(built, city_id, player, day_index=180)

    # 特權 ②：轄港免稅 0% 且買賣不發 market_trade 貢獻（防零成本刷分）
    assert pg.tax_multiplier(city_id, player) == Fraction(0, 1)
    assert city.market.effective_trade_tax_rate(player) == Fraction(0, 1)
    contrib_before = pg.port_contribution_raw(player, city_id)
    q_buy = city.market.quote_buy("rice", Quantity.from_whole(5, city.config.qty_scale), counterparty=player)
    assert q_buy.tax_amount.raw == 0
    city.market.buy_from_city(
        round_index=180,
        buyer_account=player,
        good_id="rice",
        quantity=Quantity.from_whole(5, city.config.qty_scale),
    )
    assert pg.port_contribution_raw(player, city_id) == contrib_before

    # 特權 ④：商首自繳地租必須精確為 0.50x，絕不可雙重打折成 0.25x
    w.set_governor_port_policy(
        actor_account=player,
        city_id=city_id,
        tariff_rate=Fraction(4, 100),
        non_gov_workshop_land_rent_mult=Fraction(3, 1),
        day_index=180,
    )
    assert city._effective_housing_land_rent_multiplier(player) == Fraction(1, 2)  # noqa: SLF001
    assert city._effective_workshop_land_rent_multiplier(player) == Fraction(1, 2)  # noqa: SLF001
    rival = AccountId(AccountType.TRADER, "t_other")
    assert city._effective_housing_land_rent_multiplier(rival) == Fraction(1, 1)  # noqa: SLF001
    assert city._effective_workshop_land_rent_multiplier(rival) == Fraction(3, 1)  # noqa: SLF001

    # 政策冷卻與非商首禁令
    with pytest.raises(PermissionError):
        w.set_governor_port_policy(
            actor_account=rival,
            city_id=city_id,
            tariff_rate=Fraction(2, 100),
            non_gov_workshop_land_rent_mult=Fraction(1, 1),
            day_index=181,
        )
    with pytest.raises(ValueError, match="cooldown"):
        w.set_governor_port_policy(
            actor_account=player,
            city_id=city_id,
            tariff_rate=Fraction(2, 100),
            non_gov_workshop_land_rent_mult=Fraction(1, 1),
            day_index=185,
        )
    w.set_governor_port_policy(
        actor_account=player,
        city_id=city_id,
        tariff_rate=Fraction(2, 100),
        non_gov_workshop_land_rent_mult=Fraction(1, 1),
        day_index=195,
    )
    assert city.market.trade_tax_rate == Fraction(2, 100)

    # 特權 ③：船塢報價與下單 85 折＋優先插隊（玩家商首與宿敵商首平權）
    q_normal = w.quote_shipbuilding_order(city_id, "shachuan", buyer_account=rival)
    q_gov = w.quote_shipbuilding_order(city_id, "shachuan", buyer_account=player)
    assert q_gov.prepaid_price.raw < q_normal.prepaid_price.raw
    expected_85 = (q_normal.prepaid_price.raw * 85) // 100
    assert abs(q_gov.prepaid_price.raw - expected_85) <= 1

    ord_gov = w.player_order_ship(player_account=player, port_id=city_id, ship_type_id="shachuan")
    assert ord_gov.is_governor_priority is True
    assert ord_gov.prepaid_price_raw == q_gov.prepaid_price.raw

    # 懸缺時自動重設回基準稅率與 1.00x 地租
    w.set_governor_port_policy(
        actor_account=player,
        city_id=city_id,
        tariff_rate=Fraction(4, 100),
        non_gov_workshop_land_rent_mult=Fraction(3, 1),
        day_index=210,
    )
    pg._port_contribution_raw.clear()  # noqa: SLF001
    pg.run_governor_review(w, 360)
    assert pg.governor_of_city(city_id) is None
    assert city.non_governor_workshop_land_rent_mult == Fraction(1, 1)
    assert city.governor_self_land_rent_mult == Fraction(1, 1)


def test_g28_ai_governor_nurture_harvest_retreat_famine_and_laffer() -> None:
    built = _make_world()
    w = built.world
    pg = built.polity_governance
    m_scale = built.world_config.money_scale
    city_id = "hongkong"
    city = w.get_city(city_id)
    ai_gov = AccountId(AccountType.TRADER, "tr_ai_gov")
    player = AccountId(AccountType.PLAYER, "p_rival")
    built.ledger.register_account(ai_gov, Money.from_whole(100000, m_scale))
    built.ledger.register_account(player, Money.from_whole(100000, m_scale))

    # 確保米鹽不缺貨、平民滿意度高於門檻，避免干擾養套殺測試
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
    from silver_sim.settlement import ResidentClass

    mig_thr = city.config.satisfaction_config.migration_threshold
    city._satisfactions[ResidentClass.POOR] = mig_thr + Fraction(20, 1)  # noqa: SLF001

    # 移除預設私家工坊（純測試 AI 養→殺→退邏輯）
    city._workshops = [  # noqa: SLF001
        ws for ws in city._workshops if ws.owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER)
    ]

    # ① 養：城內無任何外商工坊 -> 自動開 0.80x 寬政
    _appoint_governor(built, city_id, ai_gov, day_index=180)
    decs1 = pg.run_ai_governor_policy_review(w, 180, politics_profile="ruthless")
    d1 = next(d for d in decs1 if d["city_id"] == city_id)
    assert d1["non_gov_workshop_land_rent_mult"] == Fraction(80, 100)
    assert city.non_governor_workshop_land_rent_mult == Fraction(80, 100)

    # ② 殺：玩家建廠且 AI 領先穩固 -> 自動切 3.00x 重課收割分紅
    city.warehouse_registry.create_warehouse(WarehouseId(WarehouseOwnerType.PLAYER, city_id, "p_rival"))
    _add_private_workshop(city, "ws_p_test_1", player, tier=2)
    pg.record_contribution(city_id, ai_gov, 200000 * m_scale, "market_trade")
    pg._policy_cooldown_exempt[city_id] = True  # noqa: SLF001
    pg._last_policy_change_day.pop(city_id, None)  # noqa: SLF001
    decs2 = pg.run_ai_governor_policy_review(w, 195, politics_profile="ruthless")
    d2 = next(d for d in decs2 if d["city_id"] == city_id)
    assert d2["non_gov_workshop_land_rent_mult"] == Fraction(3, 1)
    assert city.non_governor_workshop_land_rent_mult == Fraction(3, 1)

    # ③ 退：玩家貢獻逼近 AI，重課 3.00x 會幫玩家灌貢獻反殺 AI -> 不等式自動退回較低檔
    gov_c = pg.port_contribution_raw(ai_gov, city_id)
    pg._port_contribution_raw[(player, city_id)] = gov_c - 10 * m_scale  # noqa: SLF001
    pg._policy_cooldown_exempt[city_id] = False  # noqa: SLF001
    pg._window_contrib_delta_raw.clear()  # noqa: SLF001
    decs3 = pg.run_ai_governor_policy_review(w, 210, politics_profile="ruthless")
    d3 = next(d for d in decs3 if d["city_id"] == city_id)
    assert d3["non_gov_workshop_land_rent_mult"] < Fraction(3, 1)

    # ④ 缺糧救市關：米價處於缺貨區間 -> 強制鎖定最低關稅 1%
    pg.record_contribution(city_id, ai_gov, 500000 * m_scale, "market_trade")
    city.market.set_trade_tax_rate(Fraction(4, 100))
    cur_rice = city.city_warehouse.quantity_of("rice")
    if cur_rice.raw > 0:
        city.city_warehouse.withdraw("rice", cur_rice)
    decs4 = pg.run_ai_governor_policy_review(w, 225)
    d4 = next(d for d in decs4 if d["city_id"] == city_id)
    assert d4["force_min_tariff"] is True
    assert d4["tariff_rate"] == Fraction(1, 100)
    assert city.market.trade_tax_rate == Fraction(1, 100)

    # ⑤ 實績拉弗曲線回退：補回米糧後模擬由 2% 升至 4% 但實收商稅下滑 -> 退回 2% 並冷卻 1 週期
    city.city_warehouse.deposit(
        "rice",
        Quantity.from_whole(50000, city.config.qty_scale),
        Money.from_whole(1, m_scale),
    )
    city.market.set_trade_tax_rate(Fraction(4, 100))
    pg._prev_tariff_rate[city_id] = Fraction(2, 100)  # noqa: SLF001
    pg._prev_window_city_tax_raw[city_id] = 10000 * m_scale  # noqa: SLF001
    pg._window_city_tax_raw[city_id] = 6000 * m_scale  # noqa: SLF001
    pg._laffer_cooldown_windows[city_id] = 0  # noqa: SLF001
    decs5 = pg.run_ai_governor_policy_review(w, 240)
    d5 = next(d for d in decs5 if d["city_id"] == city_id)
    assert d5["laffer_rollback"] is True
    assert d5["tariff_rate"] == Fraction(2, 100)
    assert pg._laffer_cooldown_windows[city_id] == 1  # noqa: SLF001

    # 冷卻週期內暫停繼續試探升稅
    pg._window_city_tax_raw[city_id] = 12000 * m_scale  # noqa: SLF001
    decs6 = pg.run_ai_governor_policy_review(w, 255)
    d6 = next(d for d in decs6 if d["city_id"] == city_id)
    assert d6["laffer_rollback"] is False
    assert d6["tariff_rate"] == Fraction(2, 100)
    assert pg._laffer_cooldown_windows[city_id] == 0  # noqa: SLF001

    # 存讀檔往返不失狀態
    snap = pg.export_save_state()
    pg.restore_save_state(snap)
    assert pg._prev_tariff_rate[city_id] == Fraction(2, 100)  # noqa: SLF001


def test_g28_ai_governor_upgrade_125x_and_priority() -> None:
    built = _make_world()
    w = built.world
    pg = built.polity_governance
    m_scale = built.world_config.money_scale
    city_id = "ningbo"
    city = w.get_city(city_id)
    ai_gov = AccountId(AccountType.TRADER, "tr_upg")
    built.ledger.register_account(ai_gov, Money.from_whole(100000, m_scale))
    _appoint_governor(built, city_id, ai_gov, day_index=180)

    # 寧波開局為淺水小船廠：驗證「疏浚深水港」優先於「船塢擴建」且門檻為 1.25x
    assert w.harbor_lighterage_manager.harbor_depth_of(city_id) is HarborDepth.SHALLOW
    dredge_spec = pg.config.port_projects["harbor_dredge"]
    fee_raw = Money.from_fraction(
        dredge_spec.cash_fee, m_scale, rounding=MoneyRounding.CITY_RECEIVES
    ).raw
    req_125 = (fee_raw * 125) // 100
    _fund_account(w, city.municipal_treasury_account, (req_125 // m_scale) - 1, day_index=180)
    assert pg.run_ai_governor_upgrades(w, 180) == ()
    _fund_account(w, city.municipal_treasury_account, 2, day_index=181)
    started = pg.run_ai_governor_upgrades(w, 181)
    assert len(started) == 1
    assert started[0].project_id == "harbor_dredge"
    assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0
