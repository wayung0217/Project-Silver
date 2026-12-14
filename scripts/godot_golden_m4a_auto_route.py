"""Godot 移植專項 M4A 黃金檔產生器：玩家自動循環航線（auto_route.py）。

以 Python 凍結核心（l4d-accepted）為標準答案（Oracle），產出 godot/tests/golden/m4a_auto_route.json（緊湊 JSON，零浮點）：
- 五段價格曲線限價可買賣量精確分數解析反解（含五段邊界、特產、daily==0、pricing_reference_rate!=daily_consumption、>64-bit 分數）
- 非五段備援純整數二分搜尋（max_buy/max_sell）與 max_affordable_buy_qty 含稅餘額上限搜尋
- PlayerAutoRoute 驗證錯誤矩陣、pause/resume、min_stay 防重複執行與多站循環
- 四種動作（BUY_FROM_MARKET / SELL_TO_MARKET / LOAD_FROM_WAREHOUSE / UNLOAD_TO_WAREHOUSE）與無倉庫降級
- sell_unified 統一賣貨回呼（高價急單優先吃滿 ＋ 限價溢流普通市場）
- L4B 啟用順序：先賣卸 -> 自動修船（常規保養／覆寫門檻／停用常規僅紅線／進塢阻斷買裝與非目標站先修再離港）-> 出塢後買裝
"""

from __future__ import annotations

from fractions import Fraction
import json
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import _decimal, aid, load_pricing_inputs, profile_for
from scripts.godot_golden_m3a_hull_repair import (
    build_cfg as hull_build_cfg,
    build_sy,
    cfg_dict as hull_cfg_dict,
    sy_dict,
)
from scripts.godot_golden_m3b_fleet import (
    DEFAULT_CONSUMPTION,
    GOODS,
    MONEY_SCALE,
    QTY_SCALE,
    SPECIALTY,
    ship_type_json,
)
from scripts.godot_golden_m4a_buy_orders import FakeBuyOrderAccounting
from silver_sim.accounting import AccountingEngine
from silver_sim.auto_route import (
    AutoRouteAction,
    AutoRouteActionRecord,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
    max_affordable_buy_qty,
    max_buy_qty_within_price_limit,
    max_sell_qty_within_price_limit,
)
from silver_sim.buy_orders import (
    BuyOrderPurpose,
    PortBuyOrderBook,
    effective_buy_order_unit_price,
)
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import Fleet, Ship, ShipTypeSpec, fleet_sell_to_market
from silver_sim.hull_repair import HullRepairManager
from silver_sim.ledger import AccountId, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel, PriceBand
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType, VoyageState
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world_data import load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4a_auto_route.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
HULL_SCALE = 100
PORT_MIN_STAY_TICKS = 8

ERROR_NAMES = {
    "ValueError",
    "TypeError",
    "KeyError",
    "FleetOwnershipError",
}


class _CustomStepPriceModel:
    """非 FiveBandPriceModel 之可抽換單調定價模型，驗證二分搜尋備援路徑。"""

    def price_at(
        self,
        good_id: str,
        stock: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool = False,
    ) -> Fraction:
        del good_id, daily_consumption, is_specialty
        whole_units = stock.raw // stock.scale
        return Fraction(max(10, 500 - 3 * whole_units), 1)

    def band_at(
        self,
        good_id: str,
        stock: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool = False,
    ) -> PriceBand:
        del good_id, stock, daily_consumption, is_specialty
        return PriceBand.BAND_2_EQUILIBRIUM

    def trade_value(
        self,
        good_id: str,
        stock_before: Quantity,
        stock_after: Quantity,
        daily_consumption: Fraction,
        *,
        is_specialty: bool = False,
    ) -> Fraction:
        del good_id, stock_before, stock_after, daily_consumption, is_specialty
        return Fraction(0)


def _err_name(exc: BaseException) -> str:
    name = type(exc).__name__
    if name not in ERROR_NAMES:
        raise AssertionError(f"未預期的例外類別 {name}: {exc}")
    return name


def _big_pair(f: Fraction) -> list[str]:
    return [str(f.numerator), str(f.denominator)]


def _if_pair(f: Fraction) -> list[int]:
    return [f.numerator, f.denominator]


def _has_acct(ledger: Ledger, acct: AccountId) -> bool:
    return acct in ledger.list_accounts()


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
            SeaNode(node_id="nagasaki", node_type=SeaNodeType.PORT),
            SeaNode(node_id="strait", node_type=SeaNodeType.WAYPOINT),
        ),
        lanes=(
            SeaLane(from_node_id="quanzhou", to_node_id="strait", distance_cells=Fraction(6)),
            SeaLane(from_node_id="strait", to_node_id="quanzhou", distance_cells=Fraction(6)),
            SeaLane(from_node_id="strait", to_node_id="naha", distance_cells=Fraction(6)),
            SeaLane(from_node_id="naha", to_node_id="strait", distance_cells=Fraction(6)),
            SeaLane(from_node_id="naha", to_node_id="nagasaki", distance_cells=Fraction(24)),
            SeaLane(from_node_id="nagasaki", to_node_id="naha", distance_cells=Fraction(24)),
        ),
    )


def _make_price_model() -> FiveBandPriceModel:
    rules, goods_list = load_pricing_inputs()
    goods_by_id = {g["good_id"]: g for g in goods_list}
    return FiveBandPriceModel({g: profile_for(goods_by_id[g], rules) for g in GOODS})


def _make_city_market(
    city_id: str,
    *,
    ledger: Ledger,
    accounting: FakeBuyOrderAccounting,
    stocks_whole: dict[str, int],
    daily_cons: dict[str, Fraction] | None = None,
    ref_rate: dict[str, Fraction] | None = None,
    tax_rate: Fraction = Fraction(1, 20),
    city_share: Fraction = Fraction(1),
) -> tuple[CityMarket, Warehouse]:
    city_acct = aid("city", city_id)
    tax_acct = aid("city_treasury", f"{city_id}_treasury")
    gov_acct = aid("gov", "ming")
    for a, init_w in ((city_acct, 100_000), (tax_acct, 10_000), (gov_acct, 0)):
        if not _has_acct(ledger, a):
            ledger.register_account(a, Money.from_whole(init_w, MONEY_SCALE))
    wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, city_id, city_id),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    for gid, w in stocks_whole.items():
        if w > 0:
            wh.initialize_cold_start(
                gid,
                Quantity.from_whole(w, QTY_SCALE),
                Money.from_whole(100, MONEY_SCALE),
            )
    mkt = CityMarket(
        city_id=city_id,
        ledger=ledger,
        city_account=city_acct,
        city_tax_account=tax_acct,
        gov_account=gov_acct,
        city_warehouse=wh,
        price_model=_make_price_model(),
        trade_tax_rate=tax_rate,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(
            DEFAULT_CONSUMPTION if daily_cons is None else daily_cons
        ),
        pricing_reference_rate=(
            None
            if ref_rate is None
            else DailyConsumptionSnapshot.from_mapping(ref_rate)
        ),
        specialty_goods=frozenset(SPECIALTY),
        city_trade_tax_share=city_share,
    )
    mkt.set_accounting_engine(cast(AccountingEngine, accounting))
    return mkt, wh


def _fleet_snap(fl: Fleet) -> dict[str, Any]:
    slots: dict[str, list[int]] = {}
    for gid in fl.cargo_hold.list_goods():
        q_raw = fl.cargo_hold.quantity_of(gid).raw
        c_raw = fl.cargo_hold.total_cost_of(gid).raw
        ex_raw = fl.cargo_hold.ex_tax_cost_raw_of(gid)
        slots[gid] = [q_raw, c_raw, ex_raw]
    return {
        "arrived_tick": fl.arrived_tick,
        "repair_complete_tick": fl.repair_complete_tick,
        "min_hull_ratio": _if_pair(fl.min_hull_ratio),
        "ship_hull_raws": {s.ship_id: s.current_hull_raw for s in fl.ships},
        "cargo_slots": slots,
    }


def _records_json(recs: tuple[AutoRouteActionRecord, ...]) -> list[dict[str, Any]]:
    return [
        {
            "stop_port_id": r.stop_port_id,
            "action_type": r.action_type.value,
            "good_id": r.good_id,
            "executed_qty_raw": r.executed_qty.raw,
            "net_cash_delta_raw": r.net_cash_delta.raw,
        }
        for r in recs
    ]


def _enrich_market_events(
    events: list[dict[str, Any]],
    recs: tuple[AutoRouteActionRecord, ...],
    round_index: int,
) -> list[dict[str, Any]]:
    market_recs = [
        r
        for r in recs
        if r.action_type
        in (AutoRouteActionType.BUY_FROM_MARKET, AutoRouteActionType.SELL_TO_MARKET)
        and r.executed_qty.raw > 0
    ]
    market_evs = [
        ev for ev in events if ev.get("kind") in ("record_market_buy", "record_market_sell")
    ]
    assert len(market_evs) == len(market_recs)
    rec_iter = iter(market_recs)
    enriched: list[dict[str, Any]] = []
    for ev in events:
        if ev.get("kind") in ("record_market_buy", "record_market_sell"):
            rec = next(rec_iter)
            expected_kind = (
                "record_market_buy"
                if rec.action_type == AutoRouteActionType.BUY_FROM_MARKET
                else "record_market_sell"
            )
            assert ev["kind"] == expected_kind
            enriched.append(
                {
                    **ev,
                    "round": round_index,
                    "city_id": rec.stop_port_id,
                    "good_id": rec.good_id,
                    "qty_raw": rec.executed_qty.raw,
                }
            )
        else:
            enriched.append(ev)
    return enriched


def _sail_to_arrival(
    fl: Fleet, chart: SeaChart, origin: str, dest: str, depart_tick: int
) -> int:
    route = chart.shortest_route(origin, dest)
    voy = VoyageState.start(
        route,
        departed_tick=depart_tick,
        speed_cells_per_tick=fl.speed_cells_per_tick,
        min_voyage_ticks=1,
    )
    fl.start_voyage(voy)
    t = depart_tick
    while True:
        t += 1
        if fl.advance_voyage_tick(current_tick=t, min_voyage_ticks=1):
            return t


def _build_solvers_section() -> dict[str, Any]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    acct = FakeBuyOrderAccounting()
    mkt_std, _ = _make_city_market(
        "quanzhou",
        ledger=ledger,
        accounting=acct,
        stocks_whole={"rice": 180, "salt": 30, "tea": 45, "cannons": 20},
    )
    ref_override = {
        "rice": Fraction(20),
        "salt": Fraction(6),
        "tea": Fraction(5),
        "silk": Fraction(1),
        "cannons": Fraction(0),
    }
    mkt_ref, _ = _make_city_market(
        "naha",
        ledger=ledger,
        accounting=acct,
        stocks_whole={"rice": 200, "tea": 50},
        ref_rate=ref_override,
    )

    pm = mkt_std._price_model  # noqa: SLF001
    assert isinstance(pm, FiveBandPriceModel)
    rice_knots = pm.clamped_days_knots("rice", is_specialty=False)
    tea_knots = pm.clamped_days_knots("tea", is_specialty=True)

    buy_cases: list[dict[str, Any]] = []
    sell_cases: list[dict[str, Any]] = []
    test_limits = [
        ("below_floor", rice_knots[-1][1] - Fraction(1)),
        ("at_floor", rice_knots[-1][1]),
        ("band3_mid", (rice_knots[3][1] + rice_knots[4][1]) / 2),
        ("knot_2_low", rice_knots[2][1]),
        ("band1_mid", (rice_knots[1][1] + rice_knots[2][1]) / 2),
        ("at_ceiling", rice_knots[0][1]),
        ("above_ceiling", rice_knots[0][1] + Fraction(500)),
        ("bigint_fraction", (rice_knots[1][1] + rice_knots[2][1]) / 2 + Fraction(1, 10**15 + 37)),
    ]
    for label, limit in test_limits:
        res_b = max_buy_qty_within_price_limit(
            market=mkt_std,
            good_id="rice",
            max_marginal_price=limit,
            max_qty=Quantity.from_whole(250, QTY_SCALE),
        )
        res_s = max_sell_qty_within_price_limit(
            market=mkt_std,
            good_id="rice",
            min_marginal_price=limit,
            max_qty=Quantity.from_whole(300, QTY_SCALE),
        )
        buy_cases.append(
            {
                "label": label,
                "market": "quanzhou",
                "good_id": "rice",
                "limit": _big_pair(limit),
                "max_qty_raw": 250 * QTY_SCALE,
                "expected_raw": res_b.raw,
            }
        )
        sell_cases.append(
            {
                "label": label,
                "market": "quanzhou",
                "good_id": "rice",
                "limit": _big_pair(limit),
                "max_qty_raw": 300 * QTY_SCALE,
                "expected_raw": res_s.raw,
            }
        )

    for label, mkt_name, mkt_obj, gid, lim, mq in (
        ("tea_specialty_buy", "quanzhou", mkt_std, "tea", tea_knots[2][1], 40 * QTY_SCALE),
        ("cannons_zero_daily_pass", "quanzhou", mkt_std, "cannons", Fraction(2000), 15 * QTY_SCALE),
        ("cannons_zero_daily_fail", "quanzhou", mkt_std, "cannons", Fraction(10), 15 * QTY_SCALE),
        ("ref_rate_override_buy", "naha", mkt_ref, "rice", rice_knots[2][1], 150 * QTY_SCALE),
    ):
        buy_cases.append(
            {
                "label": label,
                "market": mkt_name,
                "good_id": gid,
                "limit": _big_pair(lim),
                "max_qty_raw": mq,
                "expected_raw": max_buy_qty_within_price_limit(
                    market=mkt_obj,
                    good_id=gid,
                    max_marginal_price=lim,
                    max_qty=Quantity(raw=mq, scale=QTY_SCALE),
                ).raw,
            }
        )

    for label, mkt_name, mkt_obj, gid, lim, mq in (
        ("tea_specialty_sell", "quanzhou", mkt_std, "tea", tea_knots[2][1], 120 * QTY_SCALE),
        ("cannons_zero_daily_pass", "quanzhou", mkt_std, "cannons", Fraction(10), 15 * QTY_SCALE),
        ("cannons_zero_daily_fail", "quanzhou", mkt_std, "cannons", Fraction(5000), 15 * QTY_SCALE),
        ("ref_rate_override_sell", "naha", mkt_ref, "tea", tea_knots[2][1], 200 * QTY_SCALE),
    ):
        sell_cases.append(
            {
                "label": label,
                "market": mkt_name,
                "good_id": gid,
                "limit": _big_pair(lim),
                "max_qty_raw": mq,
                "expected_raw": max_sell_qty_within_price_limit(
                    market=mkt_obj,
                    good_id=gid,
                    min_marginal_price=lim,
                    max_qty=Quantity(raw=mq, scale=QTY_SCALE),
                ).raw,
            }
        )

    custom_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "nagasaki", "nagasaki"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    custom_wh.initialize_cold_start(
        "rice", Quantity.from_whole(80, QTY_SCALE), Money.from_whole(100, MONEY_SCALE)
    )
    for a, init_w in (
        (aid("city", "nagasaki"), 10_000),
        (aid("gov", "ming"), 0),
    ):
        if not _has_acct(ledger, a):
            ledger.register_account(a, Money.from_whole(init_w, MONEY_SCALE))
    custom_mkt = CityMarket(
        city_id="nagasaki",
        ledger=ledger,
        city_account=aid("city", "nagasaki"),
        gov_account=aid("gov", "ming"),
        city_warehouse=custom_wh,
        price_model=_CustomStepPriceModel(),
        trade_tax_rate=Fraction(0),
        daily_consumption=DailyConsumptionSnapshot.from_mapping(DEFAULT_CONSUMPTION),
    )
    custom_buy = [
        {
            "limit": _big_pair(Fraction(350)),
            "max_qty_raw": 60 * QTY_SCALE,
            "expected_raw": max_buy_qty_within_price_limit(
                market=custom_mkt,
                good_id="rice",
                max_marginal_price=Fraction(350),
                max_qty=Quantity.from_whole(60, QTY_SCALE),
            ).raw,
        },
        {
            "limit": _big_pair(Fraction(100)),
            "max_qty_raw": 60 * QTY_SCALE,
            "expected_raw": max_buy_qty_within_price_limit(
                market=custom_mkt,
                good_id="rice",
                max_marginal_price=Fraction(100),
                max_qty=Quantity.from_whole(60, QTY_SCALE),
            ).raw,
        },
    ]
    custom_sell = [
        {
            "limit": _big_pair(Fraction(200)),
            "max_qty_raw": 60 * QTY_SCALE,
            "expected_raw": max_sell_qty_within_price_limit(
                market=custom_mkt,
                good_id="rice",
                min_marginal_price=Fraction(200),
                max_qty=Quantity.from_whole(60, QTY_SCALE),
            ).raw,
        },
        {
            "limit": _big_pair(Fraction(400)),
            "max_qty_raw": 60 * QTY_SCALE,
            "expected_raw": max_sell_qty_within_price_limit(
                market=custom_mkt,
                good_id="rice",
                min_marginal_price=Fraction(400),
                max_qty=Quantity.from_whole(60, QTY_SCALE),
            ).raw,
        },
    ]

    afford_cases: list[dict[str, Any]] = []
    for bal_raw, mq_raw in (
        (0, 10 * QTY_SCALE),
        (1, 10 * QTY_SCALE),
        (50_000, 10 * QTY_SCALE),
        (250_000, 50 * QTY_SCALE),
        (10_000_000, 500 * QTY_SCALE),
    ):
        afford_cases.append(
            {
                "good_id": "salt",
                "max_qty_raw": mq_raw,
                "available_balance_raw": bal_raw,
                "expected_raw": max_affordable_buy_qty(
                    market=mkt_std,
                    good_id="salt",
                    max_qty=Quantity(raw=mq_raw, scale=QTY_SCALE),
                    available_balance=Money(raw=bal_raw, scale=MONEY_SCALE),
                ).raw,
            }
        )

    neg_err_buy = ""
    try:
        max_buy_qty_within_price_limit(
            market=mkt_std,
            good_id="rice",
            max_marginal_price=Fraction(-1),
            max_qty=Quantity.from_whole(1, QTY_SCALE),
        )
    except Exception as exc:  # noqa: BLE001
        neg_err_buy = _err_name(exc)
    neg_err_sell = ""
    try:
        max_sell_qty_within_price_limit(
            market=mkt_std,
            good_id="rice",
            min_marginal_price=Fraction(-1),
            max_qty=Quantity.from_whole(1, QTY_SCALE),
        )
    except Exception as exc:  # noqa: BLE001
        neg_err_sell = _err_name(exc)

    return {
        "ref_override": {k: _if_pair(v) for k, v in ref_override.items()},
        "buy_cases": buy_cases,
        "sell_cases": sell_cases,
        "custom_fallback_buy": custom_buy,
        "custom_fallback_sell": custom_sell,
        "afford_cases": afford_cases,
        "negative_price_errors": {"buy": neg_err_buy, "sell": neg_err_sell},
    }


def _build_route_validation(chart: SeaChart) -> dict[str, str]:
    errors: dict[str, str] = {}

    def _cap(fn: Any) -> str:
        try:
            fn()
        except Exception as exc:  # noqa: BLE001
            return _err_name(exc)
        raise AssertionError("預期應拋出例外")

    s_qz = AutoRouteStop("quanzhou")
    s_nh = AutoRouteStop("naha")
    errors["action_empty_good"] = _cap(
        lambda: AutoRouteAction(AutoRouteActionType.BUY_FROM_MARKET, "")
    )
    errors["action_zero_qty"] = _cap(
        lambda: AutoRouteAction(
            AutoRouteActionType.BUY_FROM_MARKET, "rice", quantity=Quantity.zero(QTY_SCALE)
        )
    )
    errors["action_wh_with_price_limit"] = _cap(
        lambda: AutoRouteAction(
            AutoRouteActionType.LOAD_FROM_WAREHOUSE,
            "rice",
            price_limit=Fraction(100),
        )
    )
    errors["action_neg_price_limit"] = _cap(
        lambda: AutoRouteAction(
            AutoRouteActionType.SELL_TO_MARKET, "rice", price_limit=Fraction(-1)
        )
    )
    errors["stop_empty_port"] = _cap(lambda: AutoRouteStop(""))
    errors["route_too_short"] = _cap(lambda: PlayerAutoRoute(stops=(s_qz,), sea_chart=chart))
    errors["route_chokepoint_not_port"] = _cap(
        lambda: PlayerAutoRoute(stops=(s_qz, AutoRouteStop("strait")), sea_chart=chart)
    )
    errors["route_adjacent_duplicate"] = _cap(
        lambda: PlayerAutoRoute(stops=(s_qz, s_nh, s_nh), sea_chart=chart)
    )
    errors["route_wrap_duplicate"] = _cap(
        lambda: PlayerAutoRoute(stops=(s_qz, s_nh, s_qz), sea_chart=chart)
    )
    errors["route_bad_start_idx"] = _cap(
        lambda: PlayerAutoRoute(stops=(s_qz, s_nh), sea_chart=chart, start_stop_index=2)
    )
    errors["route_bad_thresh_zero"] = _cap(
        lambda: PlayerAutoRoute(
            stops=(s_qz, s_nh),
            sea_chart=chart,
            auto_repair_threshold_ratio=Fraction(0),
        )
    )
    errors["route_thresh_gt_target"] = _cap(
        lambda: PlayerAutoRoute(
            stops=(s_qz, s_nh),
            sea_chart=chart,
            auto_repair_threshold_ratio=Fraction(4, 5),
            auto_repair_target_ratio=Fraction(3, 5),
        )
    )
    return errors


def _build_execution_without_l4b(chart: SeaChart, spec: ShipTypeSpec) -> dict[str, Any]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    acct = FakeBuyOrderAccounting()
    p1 = aid("player", "p1")
    t1 = aid("trader", "t1")
    ledger.register_account(p1, Money.from_whole(12_000, MONEY_SCALE))
    ledger.register_account(t1, Money.from_whole(12_000, MONEY_SCALE))

    mkt_qz, _ = _make_city_market(
        "quanzhou",
        ledger=ledger,
        accounting=acct,
        stocks_whole={"rice": 160, "salt": 60, "tea": 40},
    )
    mkt_nh, _ = _make_city_market(
        "naha",
        ledger=ledger,
        accounting=acct,
        stocks_whole={"rice": 5, "salt": 120, "tea": 80},
    )
    wh_p1_qz = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    wh_p1_qz.initialize_cold_start(
        "tea", Quantity.from_whole(12, QTY_SCALE), Money.from_whole(400, MONEY_SCALE)
    )

    per_good_spaces = {"tea": Fraction(3, 2), "salt": Fraction(2, 1)}
    default_space = Fraction(1, 1)

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                "quanzhou",
                actions=(
                    AutoRouteAction(AutoRouteActionType.UNLOAD_TO_WAREHOUSE, "salt"),
                    AutoRouteAction(
                        AutoRouteActionType.LOAD_FROM_WAREHOUSE,
                        "tea",
                        quantity=Quantity.from_whole(8, QTY_SCALE),
                    ),
                    AutoRouteAction(
                        AutoRouteActionType.BUY_FROM_MARKET,
                        "rice",
                        quantity=Quantity.from_whole(40, QTY_SCALE),
                        price_limit=Fraction(200),
                    ),
                ),
            ),
            AutoRouteStop(
                "naha",
                actions=(
                    AutoRouteAction(
                        AutoRouteActionType.SELL_TO_MARKET,
                        "rice",
                        price_limit=Fraction(180),
                    ),
                    AutoRouteAction(
                        AutoRouteActionType.SELL_TO_MARKET,
                        "tea",
                    ),
                    AutoRouteAction(
                        AutoRouteActionType.BUY_FROM_MARKET,
                        "salt",
                        quantity=Quantity.from_whole(25, QTY_SCALE),
                    ),
                ),
            ),
        ),
        sea_chart=chart,
    )

    fl_p = Fleet(
        fleet_id="fl_ar_p1",
        owner_account=p1,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_ar_p1", ship_type=spec, hull_scale=HULL_SCALE),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        arrived_tick=0,
    )
    fl_t = Fleet(
        fleet_id="fl_ar_t1",
        owner_account=t1,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_ar_t1", ship_type=spec, hull_scale=HULL_SCALE),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        arrived_tick=0,
    )

    err_non_player = ""
    try:
        execute_player_auto_route_at_port(
            fleet=fl_t,
            auto_route=route,
            market=mkt_qz,
            player_warehouse=wh_p1_qz,
            ledger=ledger,
            round_index=1,
            current_tick=1,
            port_min_stay_ticks=PORT_MIN_STAY_TICKS,
            per_good_spaces=per_good_spaces,
            default_good_cargo_space=default_space,
        )
    except Exception as exc:  # noqa: BLE001
        err_non_player = _err_name(exc)

    err_wrong_mkt = ""
    try:
        execute_player_auto_route_at_port(
            fleet=fl_p,
            auto_route=route,
            market=mkt_nh,
            player_warehouse=wh_p1_qz,
            ledger=ledger,
            round_index=1,
            current_tick=1,
            port_min_stay_ticks=PORT_MIN_STAY_TICKS,
            per_good_spaces=per_good_spaces,
            default_good_cargo_space=default_space,
        )
    except Exception as exc:  # noqa: BLE001
        err_wrong_mkt = _err_name(exc)

    route.pause()
    rec_paused, next_paused = execute_player_auto_route_at_port(
        fleet=fl_p,
        auto_route=route,
        market=mkt_qz,
        player_warehouse=wh_p1_qz,
        ledger=ledger,
        round_index=1,
        current_tick=1,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces=per_good_spaces,
        default_good_cargo_space=default_space,
    )
    ev_paused = acct.pop_events()
    route.resume()

    steps: list[dict[str, Any]] = []

    def _step(
        label: str,
        *,
        mkt: CityMarket,
        wh: Warehouse | None,
        rnd: int,
        tick: int,
    ) -> str | None:
        r, nxt = execute_player_auto_route_at_port(
            fleet=fl_p,
            auto_route=route,
            market=mkt,
            player_warehouse=wh,
            ledger=ledger,
            round_index=rnd,
            current_tick=tick,
            port_min_stay_ticks=PORT_MIN_STAY_TICKS,
            per_good_spaces=per_good_spaces,
            default_good_cargo_space=default_space,
        )
        evs = _enrich_market_events(acct.pop_events(), r, rnd)
        steps.append(
            {
                "label": label,
                "records": _records_json(r),
                "next_port_id": nxt,
                "stop_index_after": route.current_stop_index,
                "accounting_events": evs,
                "fleet": _fleet_snap(fl_p),
                "player_balance_raw": ledger.balance_of(p1).raw,
            }
        )
        return nxt

    _step("qz_tick2_exec", mkt=mkt_qz, wh=wh_p1_qz, rnd=1, tick=2)
    _step("qz_tick5_no_dup", mkt=mkt_qz, wh=wh_p1_qz, rnd=1, tick=5)
    _step("qz_tick8_depart", mkt=mkt_qz, wh=wh_p1_qz, rnd=1, tick=8)

    nh_arr = _sail_to_arrival(fl_p, chart, "quanzhou", "naha", 8)
    _step("nh_exec_and_depart", mkt=mkt_nh, wh=None, rnd=2, tick=nh_arr + PORT_MIN_STAY_TICKS)

    qz2_depart = nh_arr + PORT_MIN_STAY_TICKS
    qz2_arr = _sail_to_arrival(fl_p, chart, "naha", "quanzhou", qz2_depart)
    _step("qz_return_unload_wh", mkt=mkt_qz, wh=wh_p1_qz, rnd=3, tick=qz2_arr + PORT_MIN_STAY_TICKS)

    return {
        "ship_spec": ship_type_json(spec),
        "per_good_spaces": {k: _if_pair(v) for k, v in per_good_spaces.items()},
        "default_space": _if_pair(default_space),
        "nh_arrived_tick": nh_arr,
        "qz2_depart_tick": qz2_depart,
        "qz2_arrived_tick": qz2_arr,
        "pre_checks": {
            "err_non_player": err_non_player,
            "err_wrong_mkt": err_wrong_mkt,
            "paused_empty": len(rec_paused) == 0 and next_paused is None and len(ev_paused) == 0,
        },
        "steps": steps,
        "wh_p1_qz_after": {
            "salt": [
                wh_p1_qz.quantity_of("salt").raw,
                wh_p1_qz.total_cost_of("salt").raw,
                wh_p1_qz.accounting_cost_raw_of("salt"),
            ],
            "tea": [
                wh_p1_qz.quantity_of("tea").raw,
                wh_p1_qz.total_cost_of("tea").raw,
                wh_p1_qz.accounting_cost_raw_of("tea"),
            ],
        },
    }


def _build_unified_sell_case(chart: SeaChart, spec: ShipTypeSpec) -> dict[str, Any]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    acct = FakeBuyOrderAccounting()
    p1 = aid("player", "p1")
    ledger.register_account(p1, Money.from_whole(10_000, MONEY_SCALE))

    mkt, _ = _make_city_market(
        "quanzhou",
        ledger=ledger,
        accounting=acct,
        stocks_whole={"rice": 0, "salt": 30},
    )
    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    city_lord = aid("city_lord", "quanzhou_lord")
    if not _has_acct(ledger, city_lord):
        ledger.register_account(city_lord, Money.from_whole(50_000, MONEY_SCALE))
    o_urgent = book.create_order(
        owner_account=city_lord,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="h_u",
        good_id="rice",
        quantity=Quantity.from_whole(20, QTY_SCALE),
        max_unit_price=Fraction(260),
        priority_rank=0,
        created_day=1,
        construction_kind="housing",
    )

    fl = Fleet(
        fleet_id="fl_su",
        owner_account=p1,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_su", ship_type=spec, hull_scale=HULL_SCALE),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        arrived_tick=0,
    )
    fl.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity.from_whole(35, QTY_SCALE),
        Money.from_whole(3500, MONEY_SCALE),
        loaded_tick=0,
        ex_tax_cost_raw=Money.from_whole(3300, MONEY_SCALE).raw,
    )

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                "quanzhou",
                actions=(
                    AutoRouteAction(
                        AutoRouteActionType.SELL_TO_MARKET,
                        "rice",
                        quantity=Quantity.from_whole(35, QTY_SCALE),
                        price_limit=Fraction(200),
                    ),
                ),
            ),
            AutoRouteStop("naha"),
        ),
        sea_chart=chart,
    )

    def _sell_unified(
        target_fl: Fleet,
        gid: str,
        qty: Quantity,
        price_limit: Fraction | None,
    ) -> tuple[Quantity, Money]:
        sold_raw = 0
        net_raw = 0
        rem_raw = qty.raw
        if rem_raw > 0 and not book.is_empty():
            min_lim = price_limit if price_limit is not None else Fraction(0)
            orders = book.active_orders_for_good(gid, mkt, exclude_owner=target_fl.owner_account)
            for cand in orders:
                if rem_raw <= 0:
                    break
                if effective_buy_order_unit_price(cand, mkt) < min_lim:
                    continue
                chunk = min(rem_raw, cand.remaining_qty.raw)
                rcpt = book.execute_fleet_delivery_to_order(
                    order_id=cand.order_id,
                    fleet=target_fl,
                    market=mkt,
                    round_index=1,
                    quantity=Quantity(raw=chunk, scale=QTY_SCALE),
                    on_construction_delivery=lambda *a: None,
                )
                sold_raw += chunk
                net_raw += rcpt.quote.seller_net_cash_delta.raw
                rem_raw -= chunk
        if rem_raw > 0:
            mkt_qty = Quantity(raw=rem_raw, scale=QTY_SCALE)
            if price_limit is not None:
                mkt_qty = max_sell_qty_within_price_limit(
                    market=mkt,
                    good_id=gid,
                    min_marginal_price=price_limit,
                    max_qty=mkt_qty,
                )
            if mkt_qty.raw > 0:
                rcpt_m = fleet_sell_to_market(
                    fleet=target_fl,
                    market=mkt,
                    round_index=1,
                    good_id=gid,
                    quantity=mkt_qty,
                )
                assert acct.events and acct.events[-1]["kind"] == "record_market_sell"
                acct.events[-1] = {
                    **acct.events[-1],
                    "round": 1,
                    "city_id": mkt.city_id,
                    "good_id": gid,
                    "qty_raw": mkt_qty.raw,
                }
                sold_raw += mkt_qty.raw
                net_raw += rcpt_m.quote.counterparty_net_cash_delta.raw
        return Quantity(raw=sold_raw, scale=QTY_SCALE), Money(raw=net_raw, scale=MONEY_SCALE)

    recs, nxt = execute_player_auto_route_at_port(
        fleet=fl,
        auto_route=route,
        market=mkt,
        player_warehouse=None,
        ledger=ledger,
        round_index=1,
        current_tick=10,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces={},
        default_good_cargo_space=Fraction(1),
        sell_unified=_sell_unified,
    )
    events = acct.pop_events()
    return {
        "order_max_price": _big_pair(o_urgent.max_unit_price),
        "records": _records_json(recs),
        "next_port_id": nxt,
        "accounting_events": events,
        "fleet_after": _fleet_snap(fl),
        "player_balance_after": ledger.balance_of(p1).raw,
        "city_rice_stock_after": mkt.max_buyable_quantity("rice").raw,
    }


def _build_l4b_repair_cases(chart: SeaChart, spec: ShipTypeSpec) -> dict[str, Any]:
    hull_cfg_raw = hull_cfg_dict()
    hull_cfg = hull_build_cfg(hull_cfg_raw)
    sy_qz_raw = sy_dict(
        "quanzhou",
        owner=("dockyard", "quanzhou_dockyard"),
        city=("city", "quanzhou"),
        gov=("gov", "ming"),
    )
    sy_nh_raw = sy_dict(
        "naha",
        owner=("dockyard", "naha_dockyard"),
        city=("city", "naha"),
        gov=("gov", "ming"),
    )
    shipyards = {
        "quanzhou": build_sy(sy_qz_raw),
        "naha": build_sy(sy_nh_raw),
    }

    ledger_a = Ledger(money_scale=MONEY_SCALE)
    acct_a = FakeBuyOrderAccounting()
    p1 = aid("player", "p1")
    dock_qz = aid("dockyard", "quanzhou_dockyard")
    dock_nh = aid("dockyard", "naha_dockyard")
    city_nh = aid("city", "naha")
    for a, init_w in ((p1, 20_000), (dock_qz, 0), (dock_nh, 0), (city_nh, 100_000)):
        ledger_a.register_account(a, Money.from_whole(init_w, MONEY_SCALE))
    mkt_a, _ = _make_city_market(
        "quanzhou",
        ledger=ledger_a,
        accounting=acct_a,
        stocks_whole={"rice": 120, "salt": 80},
    )
    hrm_a = HullRepairManager(
        config=hull_cfg,
        shipyards_by_port=shipyards,
        ticks_per_day=24,
        money_scale=MONEY_SCALE,
    )
    hrm_a.set_accounting_engine(cast(AccountingEngine, acct_a))

    max_hull_frac = spec.max_hull * HULL_SCALE
    assert max_hull_frac.denominator == 1
    max_hull_raw = max_hull_frac.numerator
    sh_a_init_hull_raw = (max_hull_raw * 50) // 100
    sh_y_init_hull_raw = (max_hull_raw * 50) // 100
    sh_r_init_hull_raw = (max_hull_raw * 15) // 100

    sh_a = Ship(
        ship_id="sh_l4b_a",
        ship_type=spec,
        hull_scale=HULL_SCALE,
        current_hull_raw=sh_a_init_hull_raw,
    )
    fl_a = Fleet(
        fleet_id="fl_l4b_a",
        owner_account=p1,
        port_id="quanzhou",
        ships=(sh_a,),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        arrived_tick=0,
    )
    fl_a.cargo_hold.deposit_with_total_cost(
        "salt",
        Quantity.from_whole(10, QTY_SCALE),
        Money.from_whole(1500, MONEY_SCALE),
        loaded_tick=0,
    )
    route_a = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                "quanzhou",
                actions=(
                    AutoRouteAction(AutoRouteActionType.SELL_TO_MARKET, "salt"),
                    AutoRouteAction(
                        AutoRouteActionType.BUY_FROM_MARKET,
                        "rice",
                        quantity=Quantity.from_whole(20, QTY_SCALE),
                    ),
                ),
            ),
            AutoRouteStop("naha"),
        ),
        sea_chart=chart,
        auto_repair_enabled=True,
        auto_repair_threshold_ratio=Fraction(6, 10),
        auto_repair_target_ratio=Fraction(9, 10),
    )

    r_a1, n_a1 = execute_player_auto_route_at_port(
        fleet=fl_a,
        auto_route=route_a,
        market=mkt_a,
        player_warehouse=None,
        ledger=ledger_a,
        round_index=1,
        current_tick=2,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces={},
        default_good_cargo_space=Fraction(1),
        hull_repair_manager=hrm_a,
    )
    e_a1 = _enrich_market_events(acct_a.pop_events(), r_a1, 1)
    s_a1 = {
        "records": _records_json(r_a1),
        "next_port_id": n_a1,
        "accounting_events": e_a1,
        "fleet": _fleet_snap(fl_a),
        "sell_arrived_tick": route_a.last_sell_executed_arrived_tick,
        "buy_arrived_tick": route_a.last_buy_executed_arrived_tick,
        "p1_balance_raw": ledger_a.balance_of(p1).raw,
    }

    after_rep_tick = max(fl_a.repair_complete_tick, PORT_MIN_STAY_TICKS)
    r_a2, n_a2 = execute_player_auto_route_at_port(
        fleet=fl_a,
        auto_route=route_a,
        market=mkt_a,
        player_warehouse=None,
        ledger=ledger_a,
        round_index=2,
        current_tick=after_rep_tick,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces={},
        default_good_cargo_space=Fraction(1),
        hull_repair_manager=hrm_a,
    )
    e_a2 = _enrich_market_events(acct_a.pop_events(), r_a2, 2)
    s_a2 = {
        "records": _records_json(r_a2),
        "next_port_id": n_a2,
        "accounting_events": e_a2,
        "fleet": _fleet_snap(fl_a),
        "stop_index_after": route_a.current_stop_index,
        "sell_arrived_tick": route_a.last_sell_executed_arrived_tick,
        "buy_arrived_tick": route_a.last_buy_executed_arrived_tick,
        "p1_balance_raw": ledger_a.balance_of(p1).raw,
    }

    sh_y = Ship(
        ship_id="sh_l4b_y",
        ship_type=spec,
        hull_scale=HULL_SCALE,
        current_hull_raw=sh_y_init_hull_raw,
    )
    fl_y = Fleet(
        fleet_id="fl_l4b_y",
        owner_account=p1,
        port_id="quanzhou",
        ships=(sh_y,),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        arrived_tick=0,
    )
    route_b = PlayerAutoRoute(
        stops=(AutoRouteStop("quanzhou"), AutoRouteStop("naha")),
        sea_chart=chart,
        start_stop_index=1,
        auto_repair_enabled=False,
    )
    r_by, n_by = execute_player_auto_route_at_port(
        fleet=fl_y,
        auto_route=route_b,
        market=mkt_a,
        player_warehouse=None,
        ledger=ledger_a,
        round_index=2,
        current_tick=10,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces={},
        default_good_cargo_space=Fraction(1),
        hull_repair_manager=hrm_a,
    )
    e_by = _enrich_market_events(acct_a.pop_events(), r_by, 2)

    sh_r = Ship(
        ship_id="sh_l4b_r",
        ship_type=spec,
        hull_scale=HULL_SCALE,
        current_hull_raw=sh_r_init_hull_raw,
    )
    fl_r = Fleet(
        fleet_id="fl_l4b_r",
        owner_account=p1,
        port_id="quanzhou",
        ships=(sh_r,),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        arrived_tick=0,
    )
    r_br1, n_br1 = execute_player_auto_route_at_port(
        fleet=fl_r,
        auto_route=route_b,
        market=mkt_a,
        player_warehouse=None,
        ledger=ledger_a,
        round_index=3,
        current_tick=2,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces={},
        default_good_cargo_space=Fraction(1),
        hull_repair_manager=hrm_a,
    )
    e_br1 = _enrich_market_events(acct_a.pop_events(), r_br1, 3)
    after_red_tick = max(fl_r.repair_complete_tick, PORT_MIN_STAY_TICKS)
    r_br2, n_br2 = execute_player_auto_route_at_port(
        fleet=fl_r,
        auto_route=route_b,
        market=mkt_a,
        player_warehouse=None,
        ledger=ledger_a,
        round_index=4,
        current_tick=after_red_tick,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_spaces={},
        default_good_cargo_space=Fraction(1),
        hull_repair_manager=hrm_a,
    )
    e_br2 = _enrich_market_events(acct_a.pop_events(), r_br2, 4)

    return {
        "hull_config": hull_cfg_raw,
        "shipyards": {"quanzhou": sy_qz_raw, "naha": sy_nh_raw},
        "ticks_per_day": 24,
        "sh_a_init_hull_raw": sh_a_init_hull_raw,
        "sh_y_init_hull_raw": sh_y_init_hull_raw,
        "sh_r_init_hull_raw": sh_r_init_hull_raw,
        "after_rep_tick": after_rep_tick,
        "after_red_tick": after_red_tick,
        "scenario_a_step1_sell_then_repair": s_a1,
        "scenario_a_step2_after_repair_buy_depart": s_a2,
        "scenario_b_yellow_non_target_depart": {
            "records": _records_json(r_by),
            "next_port_id": n_by,
            "accounting_events": e_by,
            "stop_index_after": route_b.current_stop_index,
        },
        "scenario_b_red_step1_mandatory_repair": {
            "records": _records_json(r_br1),
            "next_port_id": n_br1,
            "accounting_events": e_br1,
            "fleet": _fleet_snap(fl_r),
        },
        "scenario_b_red_step2_depart_to_target": {
            "records": _records_json(r_br2),
            "next_port_id": n_br2,
            "accounting_events": e_br2,
            "stop_index_after": route_b.current_stop_index,
        },
    }


def build() -> dict[str, Any]:
    chart = _make_chart()
    spec = _load_sample_ship_spec()
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "money_scale": MONEY_SCALE,
        "qty_scale": QTY_SCALE,
        "hull_scale": HULL_SCALE,
        "port_min_stay_ticks": PORT_MIN_STAY_TICKS,
        "ship_spec": ship_type_json(spec),
        "solvers": _build_solvers_section(),
        "route_validation": _build_route_validation(chart),
        "execution_no_l4b": _build_execution_without_l4b(chart, spec),
        "unified_sell": _build_unified_sell_case(chart, spec),
        "l4b_repair": _build_l4b_repair_cases(chart, spec),
    }
