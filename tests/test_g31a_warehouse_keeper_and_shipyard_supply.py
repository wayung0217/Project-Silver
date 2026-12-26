"""G31A 商棧掌櫃自動購銷與船塢自動交料引擎單元測試（零浮點，純 int / Fraction）。"""

from __future__ import annotations

import ast
from fractions import Fraction
from pathlib import Path
from typing import Any

import pytest

from silver_sim import (
    KeeperGoodRule,
    WarehouseKeeper,
    WarehouseKeeperConfig,
    parse_warehouse_keeper_config,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.settlement import ResidentClass
from silver_sim.shipbuilding import ShipbuildingStatus
from silver_sim.simulation import WorkshopState
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data

ROOT_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT_DIR / "data"
PLAYER_ID = "player"
PLAYER_ACCT = AccountId(AccountType.PLAYER, PLAYER_ID)


def _make_world(seed: int = 42):
    bundle = load_world_data(DATA_DIR)
    return build_world_from_data(bundle, seed_override=seed)


def _ensure_account(world, acct: AccountId) -> None:
    try:
        world.ledger.balance_of(acct)
    except KeyError:
        world.ledger.register_account(acct, initial_balance=Money.zero(world.config.money_scale))


def _fund_account(world, acct: AccountId, taels: int, day_index: int = 0) -> None:
    _ensure_account(world, acct)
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
            memo=f"test_fund:{acct.entity_id}",
        ),
    )


def _add_workshop(city, ws: WorkshopState) -> None:
    city._workshops = city._workshops + (ws,)  # noqa: SLF001
    if hasattr(city, "_invalidate_workshop_caches"):
        city._invalidate_workshop_caches()  # noqa: SLF001


def _ensure_player_warehouse(world, city_id: str):
    city = world.get_city(city_id)
    wid = WarehouseId(WarehouseOwnerType.PLAYER, city_id, PLAYER_ID)
    if wid not in city.warehouse_registry.list_warehouse_ids():
        return city.warehouse_registry.create_warehouse(wid)
    return city.warehouse_registry.get_warehouse(wid)


def _seed_player_goods_from_city_for_test(
    world, city_id: str, good_id: str, whole_qty: int, *, unit_cost_raw: int
) -> None:
    """從城市倉庫合法撥入玩家倉庫（維持全圖貨物守恆 0 誤差）。"""
    city = world.get_city(city_id)
    q_scale = world.config.qty_scale
    m_scale = world.config.money_scale
    wh = _ensure_player_warehouse(world, city_id)
    qty = Quantity.from_whole(whole_qty, q_scale)
    if city.city_warehouse.quantity_of(good_id).raw < qty.raw:
        short = qty.raw - city.city_warehouse.quantity_of(good_id).raw
        base_px = city.market.price_model.profile_of(good_id).base_price
        city.city_warehouse.deposit(
            good_id,
            Quantity(raw=short, scale=q_scale),
            base_px,
        )
        # 同步重置當日起始貨物快照（模擬開局既有庫存）
        world._day_start_goods = world.snapshot_all_goods()  # noqa: SLF001
    city.city_warehouse.withdraw_with_accounting(good_id, qty)
    total_cost = Money(raw=whole_qty * unit_cost_raw, scale=m_scale)
    wh.deposit_with_total_cost(
        good_id, qty, total_cost, accounting_cost_raw=total_cost.raw
    )


def _assert_no_floats_in_obj(obj: Any) -> None:
    assert not isinstance(obj, float), f"Found unexpected float: {obj!r}"
    if isinstance(obj, dict):
        for k, v in obj.items():
            assert not isinstance(k, float)
            _assert_no_floats_in_obj(v)
    elif isinstance(obj, (list, tuple)):
        for item in obj:
            _assert_no_floats_in_obj(item)


def test_g31a_config_loaded_and_zero_float_source() -> None:
    built = _make_world()
    wk = built.world.warehouse_keeper
    assert isinstance(wk, WarehouseKeeper)
    assert wk.enabled is True
    assert wk.config.default_cash_reserve_floor == Fraction(5000, 1)
    assert wk.config.auto_input_buffer_days == 2
    assert wk.config.include_local_build_shortfall_in_auto_qty is True
    assert wk.config.auto_buy_workshop_max_base_ratio == Fraction("1.35")
    assert wk.config.auto_buy_construction_max_base_ratio == Fraction("1.20")
    assert wk.config.auto_buy_stockpile_max_base_ratio == Fraction("0.85")
    assert wk.config.auto_sell_consignment_min_margin_ratio == Fraction("0.05")
    assert wk.config.auto_enable_on_player_workshop_start is True
    assert wk.config.auto_supply_local_shipbuilding_from_warehouse is True
    assert wk.cash_reserve_floor_raw == 5000 * built.world.config.money_scale

    # 嚴格拒絕 float
    with pytest.raises(ValueError, match="禁止浮點"):
        parse_warehouse_keeper_config({"auto_buy_stockpile_max_base_ratio": 0.85})
    with pytest.raises(ValueError, match="禁止布林"):
        parse_warehouse_keeper_config({"auto_input_buffer_days": True})

    # 原始碼 AST 確認零浮點常數與零 float() 呼叫
    src = (ROOT_DIR / "src" / "silver_sim" / "warehouse_keeper.py").read_text(
        encoding="utf-8"
    )
    tree = ast.parse(src)
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, float):
            raise AssertionError(f"Float literal found in warehouse_keeper.py: {node.value}")
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "float":
            raise AssertionError("float() call found in warehouse_keeper.py")


def test_g31a_hongkong_salt_floor_price_auto_stops_selling() -> None:
    built = _make_world()
    w = built.world
    city_id = "hongkong"
    city = w.get_city(city_id)
    q_scale = w.config.qty_scale
    m_scale = w.config.money_scale
    wh = _ensure_player_warehouse(w, city_id)
    wk = w.warehouse_keeper
    assert wk is not None

    # 建立一座玩家香港鹽田（1 級貧民 30 人，日產 12 鹽，無原料，日工資 30 + 地租 8 = 38）
    ws = WorkshopState(
        workshop_id="player_hk_salt_test",
        owner_account=PLAYER_ACCT,
        warehouse_id=wh.warehouse_id,
        worker_class=ResidentClass.POOR,
        active_workers=30,
        max_workers=30,
        is_mothballed=False,
        output_good_id="salt",
        full_output_qty=Quantity.from_whole(12, q_scale),
        full_input_demands=(),
        tier=1,
    )
    _add_workshop(city, ws)

    # 將香港鹽庫存拉到極高，使市價跌停至地板價 2.40
    city.city_warehouse.deposit(
        "salt",
        Quantity.from_whole(50000, q_scale),
        city.market.price_model.profile_of("salt").base_price,
    )
    spot_px = city.market.current_price("salt")
    assert spot_px == Fraction("2.40")

    # 撥入 20 件鹽到玩家商棧（直接原料成本為 0，因鹽場無原料投入）
    city.city_warehouse.withdraw_with_accounting("salt", Quantity.from_whole(20, q_scale))
    wh.deposit_production(
        "salt",
        Quantity.from_whole(20, q_scale),
        material_cost=Money.zero(m_scale),
        wages_paid=Money.from_fraction(Fraction(50, 1), m_scale, rounding=MoneyRounding.CITY_PAYS),
        accounting_material_cost_raw=0,
    )
    w._day_start_goods = w.snapshot_all_goods()  # noqa: SLF001

    metrics = wk.compute_city_good_metrics(w, city_id, "salt")
    # 含稅損益兩平：(30 + 8) / 12 / (1 - 0.02) = 950 / 294 -> 向上取整 3.24 兩 > 2.40 跌停價
    assert metrics["daily_output_raw"] == 12 * q_scale
    assert metrics["auto_min_sell_price"] == Fraction("3.24")
    assert spot_px < Fraction("2.76") < metrics["auto_min_sell_price"]

    wk.set_rule(city_id, "salt", {"sell_enabled": True})
    before_qty = wh.quantity_of("salt").raw
    wk.on_day_end(w, 1, 24)
    # 跌停價低於最低賣價 -> 自動停售不賤賣，庫存紋絲不動
    assert wh.quantity_of("salt").raw == before_qty


def test_g31a_high_margin_workshop_auto_buy_sell_and_cash_reserve_floor() -> None:
    built = _make_world()
    w = built.world
    city_id = "hongkong"
    city = w.get_city(city_id)
    q_scale = w.config.qty_scale
    m_scale = w.config.money_scale
    wh = _ensure_player_warehouse(w, city_id)
    wk = w.warehouse_keeper
    assert wk is not None

    # 建立高利潤加工坊：消耗 salt -> 產出 meat（每日 10 鹽 -> 10 肉）
    ws = WorkshopState(
        workshop_id="player_hk_meat_test",
        owner_account=PLAYER_ACCT,
        warehouse_id=wh.warehouse_id,
        worker_class=ResidentClass.MIDDLE,
        active_workers=10,
        max_workers=10,
        is_mothballed=False,
        output_good_id="meat",
        full_output_qty=Quantity.from_whole(10, q_scale),
        full_input_demands=(("salt", Quantity.from_whole(10, q_scale)),),
        tier=2,
    )
    _add_workshop(city, ws)

    # 讓城市鹽貨充裕、便宜，肉價高企
    salt_base = city.market.price_model.profile_of("salt").base_price
    city.city_warehouse.deposit("salt", Quantity.from_whole(20000, q_scale), salt_base)
    city_meat = city.city_warehouse.quantity_of("meat").raw
    if city_meat > 0:
        city.city_warehouse.withdraw_with_accounting("meat", Quantity(raw=city_meat, scale=q_scale))
    # 給玩家商棧 10 件成品肉，直接原料帳面成本設為 5 元/件
    wh.deposit_production(
        "meat",
        Quantity.from_whole(10, q_scale),
        material_cost=Money.from_fraction(Fraction(50, 1), m_scale, rounding=MoneyRounding.CITY_PAYS),
        wages_paid=Money.from_fraction(Fraction(20, 1), m_scale, rounding=MoneyRounding.CITY_PAYS),
        accounting_material_cost_raw=50 * m_scale,
    )
    w._day_start_goods = w.snapshot_all_goods()  # noqa: SLF001

    # 啟用自動買原料 salt、自動賣成品 meat
    wk.on_player_workshop_acquired_or_started(w, city_id, ["salt"], "meat")
    assert wk.get_rule(city_id, "salt").buy_enabled is True
    assert wk.get_rule(city_id, "meat").sell_enabled is True

    # 1) 庫銀底線攔截：玩家現金僅 4,900 < 底線 5,000 -> 不自動買入
    _fund_account(w, PLAYER_ACCT, 4900)
    wk.set_cash_reserve_floor_raw(5000 * m_scale)
    wk.on_day_end(w, 1, 24)
    assert wh.quantity_of("salt").raw == 0
    # 成品肉高毛利不受庫銀底線阻擋 -> 應已售出
    assert wh.quantity_of("meat").raw == 0

    # 2) 補資至高於底線，並將底線設為「當前餘額 - 10 元」（僅夠買部分 salt）
    _fund_account(w, PLAYER_ACCT, 5100)
    cur_bal_raw = w.ledger.balance_of(PLAYER_ACCT).raw
    wk.set_cash_reserve_floor_raw(cur_bal_raw - 10 * m_scale)
    salt_price_before = city.market.current_price("salt")
    wk.on_day_end(w, 2, 48)
    bought_partial = wh.quantity_of("salt").raw
    assert 0 < bought_partial < 20 * q_scale
    assert w.ledger.balance_of(PLAYER_ACCT).raw >= wk.cash_reserve_floor_raw
    assert salt_price_before > 0

    # 3) 放寬底線至 5,000 -> 補滿 20 件備貨目標
    wk.set_cash_reserve_floor_raw(5000 * m_scale)
    wk.on_day_end(w, 3, 72)
    assert wh.quantity_of("salt").raw == 20 * q_scale
    assert w.ledger.balance_of(PLAYER_ACCT).raw >= 5000 * m_scale
    w.ledger.assert_conservation()


def test_g31a_auto_supply_local_shipbuilding_atomic_and_conservation() -> None:
    built = _make_world()
    w = built.world
    city_id = "hongkong"
    city = w.get_city(city_id)
    q_scale = w.config.qty_scale
    m_scale = w.config.money_scale
    wh = _ensure_player_warehouse(w, city_id)
    wk = w.warehouse_keeper
    pg = built.polity_governance
    sb_mgr = w.shipbuilding_manager
    assert wk is not None and sb_mgr is not None

    # 給玩家充足現金（造船廠為被動帳戶，依預付船款與 passive 規則結算）
    _fund_account(w, PLAYER_ACCT, 200000)
    fac = sb_mgr.facility_of(city_id)

    # 先清空城市造船建材，確保下單啟動後必進入 GATHERING_MATERIALS 並掛出 SHIPBUILDING 收購單
    for gid in sb_mgr.physical_material_good_ids:
        have = city.city_warehouse.quantity_of(gid).raw
        if have > 0:
            city.city_warehouse.withdraw_with_accounting(
                gid, Quantity(raw=have, scale=q_scale)
            )
    w._day_start_goods = w.snapshot_all_goods()  # noqa: SLF001

    order = w.player_order_ship(
        player_account=PLAYER_ACCT, port_id=city_id, ship_type_id="shachuan"
    )
    sb_mgr.activate_pending_orders(w, current_day=0, current_tick=0)
    order = sb_mgr.get_order(order.order_id)
    assert order.status is ShipbuildingStatus.GATHERING_MATERIALS

    # 按造船單尚缺量，由合法撥入補進玩家商棧（精確整數件向上進位以涵蓋餘額）
    for gid, req_raw in sorted(order.physical_required_raw.items()):
        rem_raw = order.remaining_material_raw(gid)
        if rem_raw <= 0:
            continue
        need_whole = (rem_raw + q_scale - 1) // q_scale
        base_px_raw = int(city.market.price_model.profile_of(gid).base_price * m_scale)
        _seed_player_goods_from_city_for_test(
            w, city_id, gid, need_whole, unit_cost_raw=base_px_raw
        )

    player_cash_before = w.ledger.balance_of(PLAYER_ACCT).raw
    dockyard_cash_before = w.ledger.balance_of(fac.owner_account).raw
    contrib_before = (
        pg.port_contribution_raw(PLAYER_ACCT, city_id)
        if pg is not None and pg.enabled
        else 0
    )

    # 執行完整世界日結算：觸發 warehouse_keeper.on_day_end 步驟 A + 金錢與全圖貨物五大守恆核對
    day_report = w._run_world_daily_settlement(day_index=1)  # noqa: SLF001

    updated_order = sb_mgr.get_order(order.order_id)
    assert updated_order.status in (
        ShipbuildingStatus.WAITING_SLIPWAY,
        ShipbuildingStatus.BUILDING,
    )
    assert updated_order.is_physical_complete() is True

    # 嚴禁無償扣料：造船廠付款給玩家
    player_cash_after = w.ledger.balance_of(PLAYER_ACCT).raw
    dockyard_cash_after = w.ledger.balance_of(fac.owner_account).raw
    assert player_cash_after > player_cash_before
    assert dockyard_cash_after < dockyard_cash_before

    # 商引 1.5x 加權確認（buy_order_city_or_ship）
    if pg is not None and pg.enabled:
        contrib_after = pg.port_contribution_raw(PLAYER_ACCT, city_id)
        assert contrib_after > contrib_before
        expected_mult = pg.config.contribution_weights.get("buy_order_city_or_ship")
        assert expected_mult == Fraction("1.50")

    # 五大守恆 0 raw 誤差
    assert day_report.money_conservation.imbalance.raw == 0
    assert all(
        rec.imbalance.raw == 0
        for rec in day_report.global_goods_conservation.records
    )
    assert any(
        rec.shipbuilding_consumed.raw > 0
        for rec in day_report.global_goods_conservation.records
    )


def test_g31a_save_restore_roundtrip_and_user_touched_guard() -> None:
    built = _make_world()
    w = built.world
    wk = w.warehouse_keeper
    assert wk is not None
    m_scale = w.config.money_scale
    q_scale = w.config.qty_scale

    wk.set_cash_reserve_floor_raw(12345 * m_scale)
    wk.set_rule(
        "hongkong",
        "salt",
        {
            "buy_enabled": True,
            "buy_qty_mode": "custom",
            "buy_custom_target_raw": 15 * q_scale,
            "buy_price_mode": "custom",
            "buy_custom_max_price_raw": 1450,
            "sell_enabled": False,
            "sell_keep_mode": "custom",
            "sell_custom_keep_raw": 4 * q_scale,
            "sell_price_mode": "custom",
            "sell_custom_min_price_raw": 1990,
        },
        mark_user_touched=True,
    )
    wk.set_rule(
        "ningbo",
        "tea",
        {"sell_enabled": True},
        mark_user_touched=False,
    )

    # on_player_workshop_acquired_or_started 不得覆蓋 user_touched == True 之規則
    wk.on_player_workshop_acquired_or_started(w, "hongkong", ["salt", "hemp"], "salt")
    hk_salt = wk.get_rule("hongkong", "salt")
    assert hk_salt.user_touched is True
    assert hk_salt.sell_enabled is False
    assert hk_salt.buy_custom_target_raw == 15 * q_scale
    # 未被手動編輯過之 hemp 則自動開啟買入
    assert wk.get_rule("hongkong", "hemp").buy_enabled is True
    assert wk.get_rule("hongkong", "hemp").user_touched is False
    assert wk.active_rule_count("hongkong") == 2

    # 存讀檔往返無損且不含 float
    saved = wk.to_save_dict()
    _assert_no_floats_in_obj(saved)

    wk2 = WarehouseKeeper(WarehouseKeeperConfig(), money_scale=m_scale)
    wk2.restore_save_dict(saved)
    assert wk2.cash_reserve_floor_raw == 12345 * m_scale
    assert wk2.to_save_dict() == saved
    assert wk2.get_rule("hongkong", "salt") == KeeperGoodRule(
        buy_enabled=True,
        buy_qty_mode="custom",
        buy_custom_target_raw=15 * q_scale,
        buy_price_mode="custom",
        buy_custom_max_price_raw=1450,
        sell_enabled=False,
        sell_keep_mode="custom",
        sell_custom_keep_raw=4 * q_scale,
        sell_price_mode="custom",
        sell_custom_min_price_raw=1990,
        user_touched=True,
    )
    assert wk2.get_rule("ningbo", "tea").sell_enabled is True
    assert wk2.get_rule("ningbo", "tea").user_touched is False
