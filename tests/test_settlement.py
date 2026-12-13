"""測試階段三：每日貨物結算、需求向上捨入、工坊分料生產次序、工資租金與雙重守恆。"""

from __future__ import annotations

from fractions import Fraction

from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.pricing import compute_city_daily_consumption
from silver_sim.settlement import (
    HousingOccupancySpec,
    ResidentClass,
    WorkshopSettlementSpec,
    aggregate_resident_entitled_demands,
    compute_resident_class_demands,
    run_daily_settlement,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

TEST_MONEY_SCALE = 100
TEST_QTY_SCALE = 1000


def _make_base_env() -> (
    tuple[Ledger, AccountId, AccountId, Warehouse, Warehouse, dict[WarehouseId, Warehouse]]
):
    ledger = Ledger(money_scale=TEST_MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, "city_a")
    player_acct = AccountId(AccountType.PLAYER, "player_1")
    ledger.register_account(city_acct, Money.zero(TEST_MONEY_SCALE))
    ledger.register_account(player_acct, Money.from_whole(10, TEST_MONEY_SCALE))

    city_wid = WarehouseId(WarehouseOwnerType.CITY, "city_a", "city_a")
    player_wid = WarehouseId(WarehouseOwnerType.PLAYER, "city_a", "player_1")
    city_wh = Warehouse(city_wid, qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE)
    player_wh = Warehouse(
        player_wid, qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
    )
    warehouses = {city_wid: city_wh, player_wid: player_wh}
    return ledger, city_acct, player_acct, city_wh, player_wh, warehouses


def test_resident_demand_ceil_rounding_shared_with_daily_consumption() -> None:
    populations = {
        ResidentClass.RICH: 0,
        ResidentClass.ELITE: 0,
        ResidentClass.MIDDLE: 1,
        ResidentClass.POOR: 1,
    }
    # 每人消耗 1/3 單位 -> ceil(1/3 * 1000) = 334 raw（0.334）
    per_capita = {
        ResidentClass.MIDDLE: {"rice": Fraction(1, 3)},
        ResidentClass.POOR: {"rice": Fraction(1, 3)},
    }
    class_demands = compute_resident_class_demands(
        populations=populations,
        per_capita_consumption=per_capita,
        qty_scale=TEST_QTY_SCALE,
    )
    assert class_demands[ResidentClass.MIDDLE]["rice"] == Quantity(raw=334, scale=TEST_QTY_SCALE)
    assert class_demands[ResidentClass.POOR]["rice"] == Quantity(raw=334, scale=TEST_QTY_SCALE)

    # 彙總後給每日消耗量使用：334 + 334 = 668 raw（0.668）
    agg = aggregate_resident_entitled_demands(class_demands, qty_scale=TEST_QTY_SCALE)
    daily = compute_city_daily_consumption(
        resident_entitled_demands=agg,
        workshops=(),
        inactive_city_workshop_weight=Fraction(1, 1),
    )
    assert agg["rice"] == Quantity(raw=668, scale=TEST_QTY_SCALE)
    assert daily.consumption_of("rice") == Fraction(668, 1000)


def test_resident_priority_partial_supply_and_locked_price_payment() -> None:
    ledger, city_acct, _, city_wh, _, warehouses = _make_base_env()
    # 城裡只有 7 單位米（冷啟動均價 10）
    city_wh.initialize_cold_start(
        "rice",
        Quantity.from_whole(7, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )

    # 富人要 4、精英要 5、中產要 3、貧民要 2
    report = run_daily_settlement(
        round_index=1,
        city_account=city_acct,
        city_warehouse=city_wh,
        warehouses=warehouses,
        ledger=ledger,
        locked_market_prices={"rice": Fraction(12, 1)},
        locked_populations={
            ResidentClass.RICH: 4,
            ResidentClass.ELITE: 5,
            ResidentClass.MIDDLE: 3,
            ResidentClass.POOR: 2,
        },
        per_capita_consumption={
            ResidentClass.RICH: {"rice": Fraction(1, 1)},
            ResidentClass.ELITE: {"rice": Fraction(1, 1)},
            ResidentClass.MIDDLE: {"rice": Fraction(1, 1)},
            ResidentClass.POOR: {"rice": Fraction(1, 1)},
        },
        workshops=(),
        housing_occupancies=(),
        wages_by_class={},
        rents_by_class={},
    )

    by_cls = {r.resident_class: r for r in report.resident_records}
    # 富人全數滿足 4 單位，付款 4 * 12 = 48.00
    assert by_cls[ResidentClass.RICH].supplied == Quantity.from_whole(4, TEST_QTY_SCALE)
    assert by_cls[ResidentClass.RICH].satisfied is True
    assert by_cls[ResidentClass.RICH].payment == Money.from_whole(48, TEST_MONEY_SCALE)

    # 精英只拿到剩餘 3 單位，照實扣庫並付款 3 * 12 = 36.00，但滿意度判定未滿足！
    assert by_cls[ResidentClass.ELITE].supplied == Quantity.from_whole(3, TEST_QTY_SCALE)
    assert by_cls[ResidentClass.ELITE].satisfied is False
    assert by_cls[ResidentClass.ELITE].payment == Money.from_whole(36, TEST_MONEY_SCALE)

    # 中產與貧民皆 0 單位、未滿足、0 付款
    assert by_cls[ResidentClass.MIDDLE].supplied == Quantity.zero(TEST_QTY_SCALE)
    assert by_cls[ResidentClass.MIDDLE].satisfied is False
    assert by_cls[ResidentClass.POOR].supplied == Quantity.zero(TEST_QTY_SCALE)
    assert by_cls[ResidentClass.POOR].satisfied is False

    assert city_wh.quantity_of("rice") == Quantity.zero(TEST_QTY_SCALE)
    assert city_wh.total_cost_of("rice") == Money.zero(TEST_MONEY_SCALE)
    assert ledger.balance_of(city_acct) == Money.from_whole(84, TEST_MONEY_SCALE)
    assert report.money_conservation.imbalance == Money.zero(TEST_MONEY_SCALE)


def test_proportional_allocation_bottleneck_and_no_material_deducted_on_zero_output() -> None:
    ledger, city_acct, _, city_wh, _, warehouses = _make_base_env()
    # 城裡有 10 單位木頭（3 間工坊各需 10 -> 每間分到 floor(10000/3) = 3333 raw，餘 1 raw 留庫）
    # 以及充足的鐵 100 單位；其中 ws_c 額外需要銅，但城裡只有 1 raw 銅導致產量向下取整為 0！
    city_wh.initialize_cold_start(
        "wood",
        Quantity.from_whole(10, TEST_QTY_SCALE),
        Money.from_whole(6, TEST_MONEY_SCALE),
    )
    city_wh.initialize_cold_start(
        "iron",
        Quantity.from_whole(100, TEST_QTY_SCALE),
        Money.from_whole(10, TEST_MONEY_SCALE),
    )
    city_wh.initialize_cold_start(
        "copper",
        Quantity(raw=1, scale=TEST_QTY_SCALE),
        Money.from_whole(20, TEST_MONEY_SCALE),
    )

    city_wid = city_wh.warehouse_id
    workshops = (
        WorkshopSettlementSpec(
            workshop_id="ws_a",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.MIDDLE,
            locked_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="tool",
            full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
            full_input_demands=(
                ("wood", Quantity.from_whole(10, TEST_QTY_SCALE)),
                ("iron", Quantity.from_whole(10, TEST_QTY_SCALE)),
            ),
        ),
        WorkshopSettlementSpec(
            workshop_id="ws_b",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.MIDDLE,
            locked_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="tool",
            full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
            full_input_demands=(
                ("wood", Quantity.from_whole(10, TEST_QTY_SCALE)),
                ("iron", Quantity.from_whole(10, TEST_QTY_SCALE)),
            ),
        ),
        WorkshopSettlementSpec(
            workshop_id="ws_c_zero_output",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.MIDDLE,
            locked_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="bell",
            # 滿編需要 10000 raw 銅才產 1000 raw 鐘；只有 1 raw 銅 -> 產出 floor(0.1) = 0 raw！
            full_output_qty=Quantity.from_whole(1, TEST_QTY_SCALE),
            full_input_demands=(
                ("wood", Quantity.from_whole(10, TEST_QTY_SCALE)),
                ("copper", Quantity.from_whole(10, TEST_QTY_SCALE)),
            ),
        ),
    )

    report = run_daily_settlement(
        round_index=1,
        city_account=city_acct,
        city_warehouse=city_wh,
        warehouses=warehouses,
        ledger=ledger,
        locked_market_prices={},
        locked_populations={},
        per_capita_consumption={},
        workshops=workshops,
        housing_occupancies=(),
        wages_by_class={ResidentClass.MIDDLE: Fraction(2, 1)},
        rents_by_class={},
    )

    by_ws = {r.workshop_id: r for r in report.workshop_records}
    # ws_a 與 ws_b 各分到 3333 raw 木頭 -> 各產 3333 raw 工具，各扣 3333 raw 木頭與 3333 raw 鐵
    assert by_ws["ws_a"].output_quantity == Quantity(raw=3333, scale=TEST_QTY_SCALE)
    assert by_ws["ws_b"].output_quantity == Quantity(raw=3333, scale=TEST_QTY_SCALE)

    # ws_c 產量向下取整為 0 -> 不得扣任何木頭或銅！但仍照付 10 * 2 = 20.00 工資
    assert by_ws["ws_c_zero_output"].output_quantity == Quantity.zero(TEST_QTY_SCALE)
    assert by_ws["ws_c_zero_output"].inputs_consumed == ()
    assert by_ws["ws_c_zero_output"].material_cost == Money.zero(TEST_MONEY_SCALE)
    assert by_ws["ws_c_zero_output"].wages_paid == Money.from_whole(20, TEST_MONEY_SCALE)

    # 倉庫餘料：ws_c 未用的 3333 raw 木頭＋未分配的 1 raw 木頭 = 3334 raw 木頭留在倉庫；1 raw 銅完好無損
    assert city_wh.quantity_of("wood") == Quantity(raw=3334, scale=TEST_QTY_SCALE)
    assert city_wh.quantity_of("copper") == Quantity(raw=1, scale=TEST_QTY_SCALE)
    assert city_wh.quantity_of("tool") == Quantity(raw=6666, scale=TEST_QTY_SCALE)
    assert city_wh.quantity_of("bell") == Quantity.zero(TEST_QTY_SCALE)
    assert report.money_conservation.imbalance == Money.zero(TEST_MONEY_SCALE)


def test_new_output_cannot_feed_same_round_residents_or_downstream_and_player_isolation() -> None:
    ledger, city_acct, player_acct, city_wh, player_wh, warehouses = _make_base_env()
    # 城市倉庫期初完全沒有小麥（0 單位），玩家倉庫也完全沒有小麥
    # 城市一級農場本輪產出 10 單位小麥（不需原料）
    # 城市二級磨坊本輪需要小麥產麵粉 -> 本輪不得用到同輪新產出的小麥，應停產但照付工資！
    # 貧民本輪需要 2 單位小麥 -> 本輪不得吃到同輪新產出的小麥，應未滿足！
    # 玩家工坊即使城裡以後有貨也不自動買；本輪停產且照付工資 20（玩家期初 10 -> 變 -10 負債）
    city_wid = city_wh.warehouse_id
    player_wid = player_wh.warehouse_id

    workshops = (
        WorkshopSettlementSpec(
            workshop_id="ws_city_farm",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.POOR,
            locked_workers=5,
            max_workers=10,  # 半編 50% -> 產 5 單位小麥
            is_mothballed=False,
            output_good_id="wheat",
            full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
            full_input_demands=(),
        ),
        WorkshopSettlementSpec(
            workshop_id="ws_city_mill",
            owner_account=city_acct,
            warehouse_id=city_wid,
            worker_class=ResidentClass.MIDDLE,
            locked_workers=5,
            max_workers=10,
            is_mothballed=False,
            output_good_id="flour",
            full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
            full_input_demands=(("wheat", Quantity.from_whole(10, TEST_QTY_SCALE)),),
        ),
        WorkshopSettlementSpec(
            workshop_id="ws_player_mill",
            owner_account=player_acct,
            warehouse_id=player_wid,
            worker_class=ResidentClass.MIDDLE,
            locked_workers=10,
            max_workers=10,
            is_mothballed=False,
            output_good_id="flour",
            full_output_qty=Quantity.from_whole(10, TEST_QTY_SCALE),
            full_input_demands=(("wheat", Quantity.from_whole(10, TEST_QTY_SCALE)),),
        ),
    )

    report = run_daily_settlement(
        round_index=1,
        city_account=city_acct,
        city_warehouse=city_wh,
        warehouses=warehouses,
        ledger=ledger,
        locked_market_prices={"wheat": Fraction(5, 1)},
        locked_populations={ResidentClass.POOR: 2},
        per_capita_consumption={ResidentClass.POOR: {"wheat": Fraction(1, 1)}},
        workshops=workshops,
        housing_occupancies=(
            HousingOccupancySpec(
                owner_account=city_acct,
                residents_by_class=((ResidentClass.POOR, 2),),
            ),
            HousingOccupancySpec(
                owner_account=player_acct,
                residents_by_class=((ResidentClass.MIDDLE, 3),),
            ),
        ),
        wages_by_class={
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(2, 1),
        },
        rents_by_class={
            ResidentClass.POOR: Fraction(1, 2),
            ResidentClass.MIDDLE: Fraction(1, 1),
        },
    )

    # 居民沒吃到同輪新產出的小麥
    assert report.resident_records[0].supplied == Quantity.zero(TEST_QTY_SCALE)
    assert report.resident_records[0].satisfied is False

    # 農場半編產出 5 單位小麥、工資 5.00 -> 結算末入城市倉庫，總成本 5.00（均價 1）
    by_ws = {r.workshop_id: r for r in report.workshop_records}
    assert by_ws["ws_city_farm"].output_quantity == Quantity.from_whole(5, TEST_QTY_SCALE)
    assert city_wh.quantity_of("wheat") == Quantity.from_whole(5, TEST_QTY_SCALE)
    assert city_wh.total_cost_of("wheat") == Money.from_whole(5, TEST_MONEY_SCALE)

    # 城市磨坊與玩家磨坊皆停產（0 產出）
    assert by_ws["ws_city_mill"].output_quantity == Quantity.zero(TEST_QTY_SCALE)
    assert by_ws["ws_player_mill"].output_quantity == Quantity.zero(TEST_QTY_SCALE)

    # 玩家期初 10.00 - 工資 20.00 + 租金(3*1=3.00) = -7.00（允許被動負債）
    assert ledger.balance_of(player_acct) == Money.from_whole(-7, TEST_MONEY_SCALE)
    # 城市期初 0 - 農場工資 5.00 - 磨坊工資 10.00 + 租金(2*0.5=1.00) = -14.00
    assert ledger.balance_of(city_acct) == Money.from_whole(-14, TEST_MONEY_SCALE)
    assert report.money_conservation.imbalance == Money.zero(TEST_MONEY_SCALE)


def test_wave3_batch_shortage_withdrawal_zero_drift_against_sequential() -> None:
    """Wave 3 防 1 分錢漂移檢核：同配方多座工坊缺料按比例領料，批次整數扣帳必須與原逐座領料 0 raw 等價。"""
    ledger, city_acct, _, city_wh, _, warehouses = _make_base_env()
    # 刻意配置無法整除之餘數庫存與雙帳面成本，放大逐座向下取整的累積邊界
    init_wheat_qty_raw = 7003
    init_wheat_cost_raw = 1397
    init_wheat_acct_raw = 1511
    init_wheat_qty = Quantity(raw=init_wheat_qty_raw, scale=TEST_QTY_SCALE)
    init_wheat_trad = Money(raw=init_wheat_cost_raw, scale=TEST_MONEY_SCALE)
    city_wh.deposit_with_total_cost(
        "wheat",
        init_wheat_qty,
        init_wheat_trad,
        accounting_cost_raw=init_wheat_acct_raw,
    )

    workshop_count = 7
    workers_each = 10
    max_workers_each = 10
    full_out = Quantity.from_whole(2, TEST_QTY_SCALE)
    full_in = Quantity.from_whole(2, TEST_QTY_SCALE)
    workshops = tuple(
        WorkshopSettlementSpec(
            workshop_id=f"ws_mill_{idx:02d}",
            owner_account=city_acct,
            warehouse_id=city_wh.warehouse_id,
            worker_class=ResidentClass.MIDDLE,
            locked_workers=workers_each,
            max_workers=max_workers_each,
            is_mothballed=False,
            output_good_id="flour",
            full_output_qty=full_out,
            full_input_demands=(("wheat", full_in),),
        )
        for idx in range(workshop_count)
    )

    report = run_daily_settlement(
        round_index=1,
        city_account=city_acct,
        city_warehouse=city_wh,
        warehouses=warehouses,
        ledger=ledger,
        locked_market_prices={"wheat": Fraction(3, 1), "flour": Fraction(5, 1)},
        locked_populations={},
        per_capita_consumption={},
        workshops=workshops,
        housing_occupancies=(),
        wages_by_class={ResidentClass.MIDDLE: Fraction(2, 1)},
        rents_by_class={},
    )

    # 對照組：在獨立倉庫上嚴格依 workshop_id 順序逐座執行原版 withdraw_with_accounting
    ref_wh = Warehouse(
        city_wh.warehouse_id, qty_scale=TEST_QTY_SCALE, money_scale=TEST_MONEY_SCALE
    )
    ref_wh.deposit_with_total_cost(
        "wheat",
        init_wheat_qty,
        init_wheat_trad,
        accounting_cost_raw=init_wheat_acct_raw,
    )
    total_wheat_needed_raw = workshop_count * full_in.raw
    seq_mat_costs: list[int] = []
    seq_acct_costs: list[int] = []
    for rec in report.workshop_records:
        # 驗證個別工坊縮放產量按比例向下取整
        assert rec.inputs_consumed[0][1].raw == (
            (full_in.raw * init_wheat_qty_raw) // total_wheat_needed_raw
        )
        w_trad_cost, w_acct_raw = ref_wh.withdraw_with_accounting(
            "wheat", rec.inputs_consumed[0][1]
        )
        seq_mat_costs.append(w_trad_cost.raw)
        seq_acct_costs.append(w_acct_raw)

    assert [r.material_cost.raw for r in report.workshop_records] == seq_mat_costs
    assert city_wh.quantity_of("wheat").raw == ref_wh.quantity_of("wheat").raw
    assert city_wh.total_cost_of("wheat").raw == ref_wh.total_cost_of("wheat").raw
    assert city_wh.accounting_cost_raw_of("wheat") == ref_wh.accounting_cost_raw_of("wheat")
    # 新產出入庫的不含工資會計成本也必等於逐座扣帳之 acct_raw 總和
    assert city_wh.accounting_cost_raw_of("flour") == sum(seq_acct_costs)

    # 群組小計必須與逐座明細彙總 0 raw 一致
    assert len(report.workshop_group_summaries) == 1
    gs = report.workshop_group_summaries[0]
    assert gs.workshop_days == workshop_count
    assert gs.producing_days == workshop_count
    assert gs.output_qty_raw == sum(r.output_quantity.raw for r in report.workshop_records)
    assert gs.material_cost_raw == sum(r.material_cost.raw for r in report.workshop_records)
    assert gs.wages_paid_raw == sum(r.wages_paid.raw for r in report.workshop_records)
    assert dict(gs.inputs_consumed_raw) == {
        "wheat": sum(r.inputs_consumed[0][1].raw for r in report.workshop_records)
    }
