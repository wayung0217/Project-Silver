"""Godot 移植專項 M4A 黃金檔產生器：港口臨時收購急單簿（buy_orders.py）。

以 Python 凍結核心（l4d-accepted）為標準答案（Oracle），產出 godot/tests/golden/m4a_buy_orders.json（緊湊 JSON，零浮點）：
- PortBuyOrder 欄位與 5 種用途／倉庫歸屬／參數驗證錯誤矩陣
- PortBuyOrderBook 單調版本號（建單、撞號跳過、qty=0 不遞增、減量歸零撤單、調價、撤單、活躍貨種快取）
- 動態隨行溢價倍率（天花板夾制）＋ 0% 免稅港＆當日低價買入 min_buy_price_today 防同城套利硬護欄＋隔日重置
- 集中填滿優先序（高有效價 -> priority_rank 住宅 0 > 工坊 1 > 造船 2 -> created_day -> order_id）
- CONSTRUCTION / SHIPBUILDING（含子回呼事件順序）/ DEFENSE / RELIEF / PLAYER_ORDER 全流程交貨與雙價檢視快照
- 四帳 100% 貿易稅進 CITY_TREASURY vs 傳統 50/50 拆稅＋ record_buy_order_delivery 全 12 欄位
- 玩家買單餘額不足原子拒絕、execute_fleet_delivery 截斷／跳過與 >64-bit 玩家餘額 BigInt 連乘防溢位壓測
"""

from __future__ import annotations

from fractions import Fraction
import json
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import _decimal, aid, load_pricing_inputs, profile_for
from scripts.godot_golden_m3a_hull_repair import acct_row
from scripts.godot_golden_m3b_fleet import (
    DEFAULT_CONSUMPTION,
    FakeFleetAccounting,
    GOODS,
    MONEY_SCALE,
    QTY_SCALE,
    SPECIALTY,
    ship_type_json,
)
from silver_sim.accounting import AccountingEngine
from silver_sim.buy_orders import (
    BuyOrderDeliveryReceipt,
    BuyOrderPurpose,
    MarketSellDisplaySnapshot,
    PortBuyOrder,
    PortBuyOrderBook,
    effective_buy_order_unit_price,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import Fleet, Ship, ShipTypeSpec, fleet_buy_from_market
from silver_sim.ledger import Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType, VoyageState
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world_data import load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4a_buy_orders.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1

ERROR_NAMES = {
    "ValueError",
    "TypeError",
    "KeyError",
    "InsufficientStockError",
    "FleetNotDockedError",
    "FleetNotDockedAtPortError",
    "InsufficientFundsError",
}


class FakeBuyOrderAccounting(FakeFleetAccounting):
    """收集市場買賣、急單交貨及造船回呼觸發事件，供 GDScript 逐欄比對。"""

    def record_buy_order_delivery(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_buy_order_delivery",
                "order_purpose_is_construction": kw["order_purpose_is_construction"],
                "order_purpose_is_shipbuilding": kw["order_purpose_is_shipbuilding"],
                "buyer_account": acct_row(kw["buyer_account"]),
                "seller_account": acct_row(kw["seller_account"]),
                "fleet_id": kw["fleet_id"],
                "city_account": acct_row(kw["city_account"]),
                "gov_account": acct_row(kw["gov_account"]),
                "gross_amount_raw": kw["gross_amount_raw"],
                "city_tax_raw": kw["city_tax_raw"],
                "gov_tax_raw": kw["gov_tax_raw"],
                "seller_cogs_raw": kw["seller_cogs_raw"],
                "construction_kind": kw["construction_kind"],
            }
        )


def _err_name(exc: BaseException) -> str:
    name = type(exc).__name__
    if name not in ERROR_NAMES:
        raise AssertionError(f"未預期的例外類別 {name}: {exc}")
    return name


def _big_pair(f: Fraction) -> list[str]:
    return [str(f.numerator), str(f.denominator)]


def _dest_wh_json(wid: WarehouseId | None) -> dict[str, Any] | None:
    if wid is None:
        return None
    return {
        "owner_type": wid.owner_type.value,
        "city_id": wid.city_id,
        "owner_id": wid.owner_id,
    }


def _order_json(order: PortBuyOrder) -> dict[str, Any]:
    return {
        "order_id": order.order_id,
        "city_id": order.city_id,
        "owner_account": acct_row(order.owner_account),
        "purpose": order.purpose.value,
        "target_id": order.target_id,
        "good_id": order.good_id,
        "remaining_qty_raw": order.remaining_qty.raw,
        "max_unit_price": _big_pair(order.max_unit_price),
        "priority_rank": order.priority_rank,
        "created_day": order.created_day,
        "destination_warehouse_id": _dest_wh_json(order.destination_warehouse_id),
        "market_premium_multiplier": (
            None
            if order.market_premium_multiplier is None
            else _big_pair(order.market_premium_multiplier)
        ),
        "construction_kind": order.construction_kind,
    }


def _delivery_receipt_json(r: BuyOrderDeliveryReceipt) -> dict[str, Any]:
    q = r.quote
    return {
        "round_index": r.round_index,
        "fleet_id": r.fleet_id,
        "seller_account": acct_row(r.seller_account),
        "order_closed": r.order_closed,
        "quote": {
            "order_id": q.order_id,
            "city_id": q.city_id,
            "owner_account": acct_row(q.owner_account),
            "purpose": q.purpose.value,
            "target_id": q.target_id,
            "good_id": q.good_id,
            "qty_raw": q.quantity.raw,
            "effective_unit_price": _big_pair(q.effective_unit_price),
            "gross_amount_raw": q.gross_amount.raw,
            "tax_amount_raw": q.tax_amount.raw,
            "city_tax_raw": q.city_tax_amount.raw,
            "gov_tax_raw": q.gov_tax_amount.raw,
            "seller_net_cash_delta_raw": q.seller_net_cash_delta.raw,
        },
    }


def _display_json(d: MarketSellDisplaySnapshot) -> dict[str, Any]:
    return {
        "city_id": d.city_id,
        "good_id": d.good_id,
        "normal_market_price": _big_pair(d.normal_market_price),
        "urgent_remaining_qty_raw": d.urgent_remaining_qty.raw,
        "urgent_top_unit_price": (
            None if d.urgent_top_unit_price is None else _big_pair(d.urgent_top_unit_price)
        ),
    }


def _load_sample_ship_spec() -> ShipTypeSpec:
    bundle = load_world_data(REPO_ROOT / "data", validate=True)
    rules = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))
    sailor_wage = _decimal(rules["shipping"]["sailor_wage_per_day"])
    assert sailor_wage is not None
    specs = sorted(
        (
            st_data.to_spec(sailor_wage_per_day=sailor_wage)
            for st_data in bundle.ship_types
        ),
        key=lambda s: s.ship_type_id,
    )
    for sp in specs:
        if sp.is_ai_trade_ship and not sp.is_deep_draft:
            return sp
    raise AssertionError("data/ships.json 找不到淺吃水商船")


def _make_chart() -> SeaChart:
    return SeaChart(
        nodes=(
            SeaNode(node_id="quanzhou", node_type=SeaNodeType.PORT),
            SeaNode(node_id="naha", node_type=SeaNodeType.PORT),
        ),
        lanes=(
            SeaLane(from_node_id="quanzhou", to_node_id="naha", distance_cells=Fraction(24)),
            SeaLane(from_node_id="naha", to_node_id="quanzhou", distance_cells=Fraction(24)),
        ),
    )


def _make_price_model() -> FiveBandPriceModel:
    rules, goods_list = load_pricing_inputs()
    goods_by_id = {g["good_id"]: g for g in goods_list}
    return FiveBandPriceModel({g: profile_for(goods_by_id[g], rules) for g in GOODS})


def _make_market(
    *,
    city_id: str = "quanzhou",
    trade_tax_rate: Fraction = Fraction(1, 20),
    city_share: Fraction = Fraction(1, 2),
    use_treasury: bool = False,
    rice_stock_whole: int = 500,
    salt_stock_whole: int = 300,
    tea_stock_whole: int = 100,
) -> tuple[Ledger, CityMarket, Warehouse, FakeBuyOrderAccounting]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    city_acct = aid("city", city_id)
    tax_acct = aid("city_treasury", f"{city_id}_treasury") if use_treasury else city_acct
    gov_acct = aid("gov", "ming")
    lord_acct = aid("city_lord", f"{city_id}_lord")
    dock_acct = aid("dockyard", f"{city_id}_dockyard")
    player1 = aid("player", "p1")
    player2 = aid("player", "p2")
    trader1 = aid("trader", "t1")

    for acct, init_w in (
        (city_acct, 50_000),
        (gov_acct, 0),
        (lord_acct, 50_000),
        (dock_acct, 50_000),
        (player1, 20_000),
        (player2, 500),
        (trader1, 20_000),
    ):
        ledger.register_account(acct, Money.from_whole(init_w, MONEY_SCALE))
    if use_treasury:
        ledger.register_account(tax_acct, Money.from_whole(10_000, MONEY_SCALE))

    wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, city_id, city_id),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    if rice_stock_whole > 0:
        wh.initialize_cold_start(
            "rice",
            Quantity.from_whole(rice_stock_whole, QTY_SCALE),
            Money.from_whole(100, MONEY_SCALE),
        )
    if salt_stock_whole > 0:
        wh.initialize_cold_start(
            "salt",
            Quantity.from_whole(salt_stock_whole, QTY_SCALE),
            Money.from_whole(250, MONEY_SCALE),
        )
    if tea_stock_whole > 0:
        wh.initialize_cold_start(
            "tea",
            Quantity.from_whole(tea_stock_whole, QTY_SCALE),
            Money.from_whole(600, MONEY_SCALE),
        )

    fake_acct = FakeBuyOrderAccounting()
    market = CityMarket(
        city_id=city_id,
        ledger=ledger,
        city_account=city_acct,
        city_tax_account=tax_acct,
        gov_account=gov_acct,
        city_warehouse=wh,
        price_model=_make_price_model(),
        trade_tax_rate=trade_tax_rate,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(DEFAULT_CONSUMPTION),
        specialty_goods=frozenset(SPECIALTY),
        city_trade_tax_share=city_share,
    )
    market.set_accounting_engine(cast(AccountingEngine, fake_acct))
    return ledger, market, wh, fake_acct


def _build_validation_errors(spec: ShipTypeSpec) -> dict[str, str]:
    errors: dict[str, str] = {}
    q1 = Quantity.from_whole(1, QTY_SCALE)
    city_acct = aid("city", "quanzhou")
    player_acct = aid("player", "p1")
    trader_acct = aid("trader", "t1")
    dest_wh = WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1")
    other_wh = WarehouseId(WarehouseOwnerType.PLAYER, "naha", "p1")

    def _cap(fn: Any) -> str:
        try:
            fn()
        except Exception as exc:  # noqa: BLE001
            return _err_name(exc)
        raise AssertionError("預期應拋出例外")

    errors["make_empty_order_id"] = _cap(
        lambda: PortBuyOrder(
            order_id="",
            city_id="quanzhou",
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
        )
    )
    errors["make_bad_owner_lighterage"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=aid("lighterage", "lg1"),
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
        )
    )
    errors["make_bad_construction_kind"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
            construction_kind="palace",
        )
    )
    errors["make_zero_qty"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="rice",
            remaining_qty=Quantity.zero(QTY_SCALE),
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
        )
    )
    errors["make_nonpositive_price"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(0),
            priority_rank=0,
            created_day=0,
        )
    )
    errors["make_nonpositive_dyn_mult"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
            market_premium_multiplier=Fraction(0),
        )
    )
    errors["make_construction_with_wh"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=city_acct,
            purpose=BuyOrderPurpose.CONSTRUCTION,
            target_id="proj_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
            destination_warehouse_id=dest_wh,
        )
    )
    errors["make_player_order_no_wh"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=player_acct,
            purpose=BuyOrderPurpose.PLAYER_ORDER,
            target_id="po_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
            destination_warehouse_id=None,
        )
    )
    errors["make_player_order_wrong_city_wh"] = _cap(
        lambda: PortBuyOrder(
            order_id="o1",
            city_id="quanzhou",
            owner_account=player_acct,
            purpose=BuyOrderPurpose.PLAYER_ORDER,
            target_id="po_1",
            good_id="rice",
            remaining_qty=q1,
            max_unit_price=Fraction(100),
            priority_rank=0,
            created_day=0,
            destination_warehouse_id=other_wh,
        )
    )

    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    o_city = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="proj_1",
        good_id="rice",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        max_unit_price=Fraction(150),
        priority_rank=0,
        created_day=1,
        construction_kind="housing",
    )
    errors["duplicate_order_id"] = _cap(lambda: book.add_order(o_city))
    o_other_city = PortBuyOrder(
        order_id="o_naha",
        city_id="naha",
        owner_account=aid("city", "naha"),
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="proj_naha",
        good_id="rice",
        remaining_qty=q1,
        max_unit_price=Fraction(150),
        priority_rank=0,
        created_day=1,
    )
    errors["wrong_city_add"] = _cap(lambda: book.add_order(o_other_city))
    errors["missing_get_order"] = _cap(lambda: book.get_order("no_such"))
    errors["reduce_negative"] = _cap(
        lambda: book.reduce_order(o_city.order_id, Quantity(raw=-1, scale=QTY_SCALE))
    )
    errors["reduce_exceeds"] = _cap(
        lambda: book.reduce_order(o_city.order_id, Quantity.from_whole(11, QTY_SCALE))
    )

    _, market, _, _ = _make_market(city_id="quanzhou")
    _, mkt_naha, _, _ = _make_market(city_id="naha")
    chart = _make_chart()
    sh_p1 = Ship(ship_id="sh_p1", ship_type=spec, hull_scale=100)
    fl_p1 = Fleet(
        fleet_id="fl_p1",
        owner_account=player_acct,
        port_id="quanzhou",
        ships=(sh_p1,),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fl_p1.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(20, QTY_SCALE),
        Money.from_whole(2000, MONEY_SCALE),
        loaded_tick=0,
    )
    o_player = book.create_order(
        owner_account=player_acct,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="po_1",
        good_id="rice",
        quantity=Quantity.from_whole(5, QTY_SCALE),
        max_unit_price=Fraction(140),
        priority_rank=2,
        created_day=1,
        destination_warehouse_id=dest_wh,
    )
    o_ship = book.create_order(
        owner_account=aid("dockyard", "quanzhou_dockyard"),
        purpose=BuyOrderPurpose.SHIPBUILDING,
        target_id="sb_1",
        good_id="rice",
        quantity=Quantity.from_whole(5, QTY_SCALE),
        max_unit_price=Fraction(140),
        priority_rank=2,
        created_day=1,
    )
    errors["effective_price_wrong_city"] = _cap(
        lambda: effective_buy_order_unit_price(o_city, mkt_naha)
    )
    errors["execute_market_wrong_city"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_city.order_id,
            fleet=fl_p1,
            market=mkt_naha,
            round_index=1,
            quantity=q1,
            on_construction_delivery=lambda *a: None,
        )
    )
    errors["execute_self_delivery"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_player.order_id,
            fleet=fl_p1,
            market=market,
            round_index=1,
            quantity=q1,
            warehouses={dest_wh: Warehouse(dest_wh, qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)},
        )
    )
    errors["execute_missing_construction_cb"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_city.order_id,
            fleet=fl_p1,
            market=market,
            round_index=1,
            quantity=q1,
        )
    )
    errors["execute_missing_shipbuilding_cb"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_ship.order_id,
            fleet=fl_p1,
            market=market,
            round_index=1,
            quantity=q1,
        )
    )
    fl_t1 = Fleet(
        fleet_id="fl_t1",
        owner_account=trader_acct,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_t1", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fl_t1.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(3, QTY_SCALE),
        Money.from_whole(300, MONEY_SCALE),
        loaded_tick=0,
    )
    errors["execute_missing_dest_warehouse"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_player.order_id,
            fleet=fl_t1,
            market=market,
            round_index=1,
            quantity=q1,
        )
    )
    errors["execute_insufficient_hold_stock"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_city.order_id,
            fleet=fl_t1,
            market=market,
            round_index=1,
            quantity=Quantity.from_whole(5, QTY_SCALE),
            on_construction_delivery=lambda *a: None,
        )
    )
    errors["execute_exceeds_remaining"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_city.order_id,
            fleet=fl_p1,
            market=market,
            round_index=1,
            quantity=Quantity.from_whole(11, QTY_SCALE),
            on_construction_delivery=lambda *a: None,
        )
    )
    fl_naha = Fleet(
        fleet_id="fl_nh",
        owner_account=trader_acct,
        port_id="naha",
        ships=(Ship(ship_id="sh_nh", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    errors["execute_wrong_port_fleet"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_city.order_id,
            fleet=fl_naha,
            market=market,
            round_index=1,
            quantity=q1,
            on_construction_delivery=lambda *a: None,
        )
    )
    route = chart.shortest_route("quanzhou", "naha")
    voyage = VoyageState.start(
        route,
        departed_tick=1,
        speed_cells_per_tick=fl_p1.speed_cells_per_tick,
        min_voyage_ticks=1,
    )
    fl_p1.start_voyage(voyage)
    errors["execute_sailing_fleet"] = _cap(
        lambda: book.execute_fleet_delivery_to_order(
            order_id=o_city.order_id,
            fleet=fl_p1,
            market=market,
            round_index=1,
            quantity=q1,
            on_construction_delivery=lambda *a: None,
        )
    )
    return errors


def _build_version_and_cache_trace() -> list[dict[str, Any]]:
    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    city_acct = aid("city", "quanzhou")
    snapshots: list[dict[str, Any]] = []

    def _snap(step: str, order_obj: PortBuyOrder | None = None) -> None:
        snapshots.append(
            {
                "step": step,
                "version": book.version,
                "is_empty": book.is_empty(),
                "sorted_active_good_ids": list(book.sorted_active_good_ids()),
                "active_good_ids_sorted": sorted(book.active_good_ids()),
                "has_rice": book.has_orders_for_good("rice"),
                "has_salt": book.has_orders_for_good("salt"),
                "order": None if order_obj is None else _order_json(order_obj),
            }
        )

    _snap("init")
    o1 = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="p1",
        good_id="salt",
        quantity=Quantity.from_whole(5, QTY_SCALE),
        max_unit_price=Fraction(280),
        priority_rank=1,
        created_day=2,
        construction_kind="workshop",
    )
    _snap("create_auto_1", o1)

    o2 = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="p2",
        good_id="rice",
        quantity=Quantity.from_whole(4, QTY_SCALE),
        max_unit_price=Fraction(130),
        priority_rank=0,
        created_day=2,
        order_id="pbo_quanzhou_000002",
        construction_kind="housing",
    )
    _snap("create_manual_colliding", o2)

    o3 = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="p3",
        good_id="rice",
        quantity=Quantity.from_whole(8, QTY_SCALE),
        max_unit_price=Fraction(120),
        priority_rank=0,
        created_day=3,
        construction_kind="housing",
    )
    _snap("create_auto_skip_000002", o3)

    r0 = book.reduce_order(o3.order_id, Quantity.zero(QTY_SCALE))
    _snap("reduce_zero_no_bump", r0)

    r1 = book.reduce_order(o3.order_id, Quantity.from_whole(3, QTY_SCALE))
    _snap("reduce_partial", r1)

    u1 = book.update_order_max_unit_price(o3.order_id, Fraction(145))
    _snap("update_price", u1)

    c_miss = book.cancel_order("no_such")
    _snap("cancel_miss_no_bump", c_miss)

    c_hit = book.cancel_order("pbo_quanzhou_000002")
    _snap("cancel_hit", c_hit)

    r_done = book.reduce_order(o3.order_id, Quantity.from_whole(5, QTY_SCALE))
    _snap("reduce_to_zero_auto_close", r_done)

    c_salt = book.cancel_order(o1.order_id)
    _snap("cancel_last_to_empty", c_salt)
    return snapshots


def _build_dynamic_and_anti_arbitrage(spec: ShipTypeSpec) -> dict[str, Any]:
    _, market, wh, fake_acct = _make_market(
        city_id="quanzhou",
        trade_tax_rate=Fraction(0),
        city_share=Fraction(1),
        use_treasury=True,
        rice_stock_whole=12,
        salt_stock_whole=20,
        tea_stock_whole=0,
    )
    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    city_lord = aid("city_lord", "quanzhou_lord")
    p1 = aid("player", "p1")
    dockyard = aid("dockyard", "quanzhou_dockyard")

    o_dyn_rice = book.create_order(
        owner_account=city_lord,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="h_dyn",
        good_id="rice",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        max_unit_price=Fraction(115),
        priority_rank=0,
        created_day=1,
        market_premium_multiplier=Fraction(105, 100),
        construction_kind="housing",
    )
    o_ceil_rice = book.create_order(
        owner_account=dockyard,
        purpose=BuyOrderPurpose.SHIPBUILDING,
        target_id="sb_ceil",
        good_id="rice",
        quantity=Quantity.from_whole(5, QTY_SCALE),
        max_unit_price=Fraction(150),
        priority_rank=2,
        created_day=1,
        market_premium_multiplier=Fraction(2),
    )
    o_fixed_tea = book.create_order(
        owner_account=city_lord,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="w_tea",
        good_id="tea",
        quantity=Quantity.from_whole(4, QTY_SCALE),
        max_unit_price=Fraction(950),
        priority_rank=1,
        created_day=1,
        market_premium_multiplier=Fraction(105, 100),
        construction_kind="workshop",
    )

    eff_a = {
        "dyn_rice": _big_pair(effective_buy_order_unit_price(o_dyn_rice, market)),
        "ceil_rice": _big_pair(effective_buy_order_unit_price(o_ceil_rice, market)),
        "fixed_tea_empty_stock": _big_pair(effective_buy_order_unit_price(o_fixed_tea, market)),
        "display_rice": _display_json(book.inspect_market_sell_display("rice", market)),
        "display_tea": _display_json(book.inspect_market_sell_display("tea", market)),
    }

    fl = Fleet(
        fleet_id="fl_arb",
        owner_account=p1,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_arb", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    buy_rcpt = fleet_buy_from_market(
        fleet=fl,
        market=market,
        round_index=1,
        current_tick=5,
        good_id="rice",
        quantity=Quantity.from_whole(12, QTY_SCALE),
        default_good_cargo_space=Fraction(1),
    )
    fake_acct.pop_events()

    min_today = market.min_buy_price_today("rice")
    assert min_today is not None
    eff_b = {
        "bought_trade_raw": buy_rcpt.quote.trade_amount.raw,
        "stock_after_buy_raw": wh.quantity_of("rice").raw,
        "min_buy_price_today": _big_pair(min_today),
        "dyn_rice_after_buyout": _big_pair(effective_buy_order_unit_price(o_dyn_rice, market)),
        "ceil_rice_after_buyout": _big_pair(effective_buy_order_unit_price(o_ceil_rice, market)),
        "display_rice_after_buyout": _display_json(book.inspect_market_sell_display("rice", market)),
    }

    market.update_daily_consumption(
        DailyConsumptionSnapshot.from_mapping(DEFAULT_CONSUMPTION)
    )
    eff_c = {
        "dyn_rice_next_day_empty": _big_pair(effective_buy_order_unit_price(o_dyn_rice, market)),
        "ceil_rice_next_day_empty": _big_pair(effective_buy_order_unit_price(o_ceil_rice, market)),
        "display_rice_next_day_empty": _display_json(book.inspect_market_sell_display("rice", market)),
    }

    return {
        "orders": [_order_json(o_dyn_rice), _order_json(o_ceil_rice), _order_json(o_fixed_tea)],
        "phase_a_with_stock": eff_a,
        "phase_b_after_buyout": eff_b,
        "phase_c_next_day_empty": eff_c,
    }


def _build_priority_and_deliveries(spec: ShipTypeSpec) -> dict[str, Any]:
    ledger, market, _, fake_acct = _make_market(
        city_id="quanzhou",
        trade_tax_rate=Fraction(1, 20),
        city_share=Fraction(1),
        use_treasury=True,
        rice_stock_whole=0,
        salt_stock_whole=0,
        tea_stock_whole=0,
    )
    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    city_lord = aid("city_lord", "quanzhou_lord")
    city_treasury = aid("city_treasury", "quanzhou_treasury")
    dockyard = aid("dockyard", "quanzhou_dockyard")
    p1 = aid("player", "p1")
    t1 = aid("trader", "t1")
    wh_p1_id = WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1")
    wh_p1 = Warehouse(wh_p1_id, qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)

    o_ws = book.create_order(
        owner_account=city_lord,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws_1",
        good_id="rice",
        quantity=Quantity.from_whole(4, QTY_SCALE),
        max_unit_price=Fraction(180),
        priority_rank=1,
        created_day=1,
        order_id="ord_ws",
        construction_kind="workshop",
    )
    o_sb = book.create_order(
        owner_account=dockyard,
        purpose=BuyOrderPurpose.SHIPBUILDING,
        target_id="sb_1",
        good_id="rice",
        quantity=Quantity.from_whole(5, QTY_SCALE),
        max_unit_price=Fraction(220),
        priority_rank=2,
        created_day=2,
        order_id="ord_sb",
    )
    o_hs_late = book.create_order(
        owner_account=city_treasury,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="hs_late",
        good_id="rice",
        quantity=Quantity.from_whole(3, QTY_SCALE),
        max_unit_price=Fraction(180),
        priority_rank=0,
        created_day=3,
        order_id="ord_hs_b",
        construction_kind="housing",
    )
    o_hs_early = book.create_order(
        owner_account=city_lord,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="hs_early",
        good_id="rice",
        quantity=Quantity.from_whole(3, QTY_SCALE),
        max_unit_price=Fraction(180),
        priority_rank=0,
        created_day=1,
        order_id="ord_hs_a",
        construction_kind="housing",
    )
    o_p1_def = book.create_order(
        owner_account=p1,
        purpose=BuyOrderPurpose.DEFENSE,
        target_id="def_1",
        good_id="rice",
        quantity=Quantity.from_whole(6, QTY_SCALE),
        max_unit_price=Fraction(160),
        priority_rank=3,
        created_day=1,
        destination_warehouse_id=wh_p1_id,
        order_id="ord_p1_def",
    )

    fl_t1 = Fleet(
        fleet_id="fl_deliv",
        owner_account=t1,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_deliv", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fl_t1.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(25, QTY_SCALE),
        Money.from_whole(2000, MONEY_SCALE),
        loaded_tick=0,
        ex_tax_cost_raw=Money.from_whole(1900, MONEY_SCALE).raw,
    )

    base_order_ids = [o.order_id for o in book.list_active_orders()]
    for_good_ids = [o.order_id for o in book.active_orders_for_good("rice", market)]
    excl_p1_ids = [
        o.order_id for o in book.active_orders_for_good("rice", market, exclude_owner=p1)
    ]
    display_before = _display_json(book.inspect_market_sell_display("rice", market))

    const_deliveries: list[list[Any]] = []
    sb_deliveries: list[list[Any]] = []

    def _on_const(target_id: str, good_id: str, qty: Quantity) -> None:
        const_deliveries.append([target_id, good_id, qty.raw])

    def _on_sb(target_id: str, good_id: str, qty: Quantity, gross_raw: int) -> None:
        sb_deliveries.append([target_id, good_id, qty.raw, gross_raw])
        fake_acct.events.append(
            {
                "kind": "record_shipbuilding_ordnance_cost",
                "dockyard_account": ["dockyard", "quanzhou_dockyard"],
                "cost_raw": 1234,
            }
        )

    batch_receipts = book.execute_fleet_delivery(
        fleet=fl_t1,
        market=market,
        round_index=4,
        good_id="rice",
        max_quantity=Quantity.from_whole(18, QTY_SCALE),
        warehouses={wh_p1_id: wh_p1},
        on_construction_delivery=_on_const,
        on_shipbuilding_delivery=_on_sb,
    )
    events_four_acct = fake_acct.pop_events()
    display_after = _display_json(book.inspect_market_sell_display("rice", market))

    ledger2, mkt2, _, fake2 = _make_market(
        city_id="naha",
        trade_tax_rate=Fraction(1, 10),
        city_share=Fraction(1, 2),
        use_treasury=False,
        rice_stock_whole=0,
    )
    book2 = PortBuyOrderBook(city_id="naha", qty_scale=QTY_SCALE)
    wh_p1_naha_id = WarehouseId(WarehouseOwnerType.PLAYER, "naha", "p1")
    wh_p1_naha = Warehouse(wh_p1_naha_id, qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    o_rel = book2.create_order(
        owner_account=aid("city", "naha"),
        purpose=BuyOrderPurpose.RELIEF,
        target_id="relief_1",
        good_id="rice",
        quantity=Quantity.from_whole(5, QTY_SCALE),
        max_unit_price=Fraction(123),
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=wh_p1_naha_id,
    )
    fl2 = Fleet(
        fleet_id="fl_5050",
        owner_account=aid("trader", "t1"),
        port_id="naha",
        ships=(Ship(ship_id="sh_5050", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fl2.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(5, QTY_SCALE),
        Money.from_whole(400, MONEY_SCALE),
        loaded_tick=0,
        ex_tax_cost_raw=Money.from_whole(360, MONEY_SCALE).raw,
    )
    rcpt_5050 = book2.execute_fleet_delivery_to_order(
        order_id=o_rel.order_id,
        fleet=fl2,
        market=mkt2,
        round_index=2,
        quantity=Quantity.from_whole(3, QTY_SCALE),
        warehouses={wh_p1_naha_id: wh_p1_naha},
    )
    events_5050 = fake2.pop_events()

    return {
        "four_account_case": {
            "orders_input": [
                _order_json(o_ws),
                _order_json(o_sb),
                _order_json(o_hs_late),
                _order_json(o_hs_early),
                _order_json(o_p1_def),
            ],
            "list_active_order_ids": base_order_ids,
            "active_for_rice_ids": for_good_ids,
            "active_for_rice_excl_p1_ids": excl_p1_ids,
            "display_before": display_before,
            "display_after": display_after,
            "receipts": [_delivery_receipt_json(r) for r in batch_receipts],
            "accounting_events": events_four_acct,
            "const_deliveries": const_deliveries,
            "sb_deliveries": sb_deliveries,
            "wh_p1_rice": [
                wh_p1.quantity_of("rice").raw,
                wh_p1.total_cost_of("rice").raw,
                wh_p1.accounting_cost_raw_of("rice"),
            ],
            "fleet_hold_rice_after": [
                fl_t1.cargo_hold.quantity_of("rice").raw,
                fl_t1.cargo_hold.total_cost_of("rice").raw,
                fl_t1.cargo_hold.ex_tax_cost_raw_of("rice"),
            ],
            "balances_after": {
                "city_treasury": ledger.balance_of(aid("city_treasury", "quanzhou_treasury")).raw,
                "city_lord": ledger.balance_of(city_lord).raw,
                "dockyard": ledger.balance_of(dockyard).raw,
                "player_p1": ledger.balance_of(p1).raw,
                "trader_t1": ledger.balance_of(t1).raw,
                "gov_ming": ledger.balance_of(aid("gov", "ming")).raw,
            },
        },
        "split_5050_case": {
            "order": _order_json(o_rel),
            "receipt": _delivery_receipt_json(rcpt_5050),
            "accounting_events": events_5050,
            "wh_naha_rice": [
                wh_p1_naha.quantity_of("rice").raw,
                wh_p1_naha.total_cost_of("rice").raw,
                wh_p1_naha.accounting_cost_raw_of("rice"),
            ],
            "balances_after": {
                "city": ledger2.balance_of(aid("city", "naha")).raw,
                "gov_ming": ledger2.balance_of(aid("gov", "ming")).raw,
                "trader_t1": ledger2.balance_of(aid("trader", "t1")).raw,
            },
        },
    }


def _build_cash_gate_and_bigint(spec: ShipTypeSpec) -> dict[str, Any]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    city_acct = aid("city", "quanzhou")
    gov_acct = aid("gov", "ming")
    p_broke = aid("player", "p_broke")
    p_poor = aid("player", "p_poor")
    p_rich = aid("player", "p_rich")
    t1 = aid("trader", "t1")
    for acct, raw_val in (
        (city_acct, 1_000_000),
        (gov_acct, 0),
        (p_broke, 0),
        (p_poor, 35_000),
        (p_rich, 9_000_000_000_000_000_000),
        (t1, 100_000),
    ):
        ledger.register_account(acct, Money(raw=raw_val, scale=MONEY_SCALE))

    wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "quanzhou", "quanzhou"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fake_acct = FakeBuyOrderAccounting()
    market = CityMarket(
        city_id="quanzhou",
        ledger=ledger,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=wh,
        price_model=_make_price_model(),
        trade_tax_rate=Fraction(1, 20),
        daily_consumption=DailyConsumptionSnapshot.from_mapping(DEFAULT_CONSUMPTION),
        specialty_goods=frozenset(SPECIALTY),
    )
    market.set_accounting_engine(cast(AccountingEngine, fake_acct))
    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    wh_broke_id = WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p_broke")
    wh_poor_id = WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p_poor")
    wh_rich_id = WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p_rich")
    wh_broke = Warehouse(wh_broke_id, qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_poor = Warehouse(wh_poor_id, qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_rich = Warehouse(wh_rich_id, qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_map = {wh_broke_id: wh_broke, wh_poor_id: wh_poor, wh_rich_id: wh_rich}

    o_broke = book.create_order(
        owner_account=p_broke,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="po_broke",
        good_id="rice",
        quantity=Quantity.from_whole(5, QTY_SCALE),
        max_unit_price=Fraction(150),
        priority_rank=0,
        created_day=1,
        destination_warehouse_id=wh_broke_id,
    )
    o_poor = book.create_order(
        owner_account=p_poor,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="po_poor",
        good_id="rice",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        max_unit_price=Fraction(100),
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=wh_poor_id,
    )
    o_city = book.create_order(
        owner_account=city_acct,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="c_fallback",
        good_id="rice",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        max_unit_price=Fraction(90),
        priority_rank=2,
        created_day=1,
        construction_kind="housing",
    )

    fl_t1 = Fleet(
        fleet_id="fl_gate",
        owner_account=t1,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_gate", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fl_t1.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(8, QTY_SCALE),
        Money.from_whole(640, MONEY_SCALE),
        loaded_tick=0,
        ex_tax_cost_raw=Money.from_whole(600, MONEY_SCALE).raw,
    )

    atomic_err = ""
    try:
        book.execute_fleet_delivery_to_order(
            order_id=o_broke.order_id,
            fleet=fl_t1,
            market=market,
            round_index=1,
            quantity=Quantity.from_whole(1, QTY_SCALE),
            warehouses=wh_map,
        )
    except Exception as exc:  # noqa: BLE001
        atomic_err = _err_name(exc)
    atomic_post_version = book.version
    atomic_post_hold = fl_t1.cargo_hold.quantity_of("rice").raw

    const_log: list[list[Any]] = []
    batch_rcpts = book.execute_fleet_delivery(
        fleet=fl_t1,
        market=market,
        round_index=1,
        good_id="rice",
        max_quantity=Quantity.from_whole(6, QTY_SCALE),
        warehouses=wh_map,
        on_construction_delivery=lambda tid, g, q: const_log.append([tid, g, q.raw]),
    )
    batch_events = fake_acct.pop_events()

    big_book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    weird_price = Fraction(1_234_567_890_123, 987_654_321)
    o_big = big_book.create_order(
        owner_account=p_rich,
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="po_rich",
        good_id="salt",
        quantity=Quantity.from_whole(500, QTY_SCALE),
        max_unit_price=weird_price,
        priority_rank=0,
        created_day=1,
        destination_warehouse_id=wh_rich_id,
    )
    fl_big = Fleet(
        fleet_id="fl_big",
        owner_account=t1,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_big", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fl_big.cargo_hold.deposit_with_total_cost(
        "salt",
        Quantity.from_whole(400, QTY_SCALE),
        Money.from_whole(100_000, MONEY_SCALE),
        loaded_tick=0,
    )
    big_rcpts = big_book.execute_fleet_delivery(
        fleet=fl_big,
        market=market,
        round_index=2,
        good_id="salt",
        max_quantity=Quantity.from_whole(300, QTY_SCALE),
        warehouses=wh_map,
    )
    big_events = fake_acct.pop_events()

    return {
        "orders_gate": [_order_json(o_broke), _order_json(o_poor), _order_json(o_city)],
        "atomic_reject_error": atomic_err,
        "atomic_post_version": atomic_post_version,
        "atomic_post_hold": atomic_post_hold,
        "batch_receipts": [_delivery_receipt_json(r) for r in batch_rcpts],
        "batch_events": batch_events,
        "batch_const_log": const_log,
        "poor_wh_rice": [
            wh_poor.quantity_of("rice").raw,
            wh_poor.total_cost_of("rice").raw,
            wh_poor.accounting_cost_raw_of("rice"),
        ],
        "balances_after_gate": {
            "p_broke": ledger.balance_of(p_broke).raw,
            "p_poor": ledger.balance_of(p_poor).raw,
            "city": ledger.balance_of(city_acct).raw,
            "t1": ledger.balance_of(t1).raw,
        },
        "bigint_order": _order_json(o_big),
        "bigint_receipts": [_delivery_receipt_json(r) for r in big_rcpts],
        "bigint_events": big_events,
        "rich_wh_salt": [
            wh_rich.quantity_of("salt").raw,
            wh_rich.total_cost_of("salt").raw,
            wh_rich.accounting_cost_raw_of("salt"),
        ],
        "p_rich_balance_after": ledger.balance_of(p_rich).raw,
    }


def build() -> dict[str, Any]:
    spec = _load_sample_ship_spec()
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "money_scale": MONEY_SCALE,
        "qty_scale": QTY_SCALE,
        "ship_spec": ship_type_json(spec),
        "validation_errors": _build_validation_errors(spec),
        "version_and_caches": _build_version_and_cache_trace(),
        "dynamic_and_anti_arbitrage": _build_dynamic_and_anti_arbitrage(spec),
        "priority_and_deliveries": _build_priority_and_deliveries(spec),
        "cash_gate_and_bigint": _build_cash_gate_and_bigint(spec),
    }
