"""Godot 移植專項 M3A 黃金檔產生器：城市市場（market.py）。

以 Python 凍結核心為標準答案（Oracle），產出 godot/tests/golden/m3a_market.json（緊湊 JSON，零浮點）：
- 買／賣報價與成交的隨機序列（多組稅率／城政拆帳 0／部分／1.00、稅額 0 raw、整數稅）
- 城市倉與買賣方倉庫雙成本桶（業務含稅 vs 會計不含稅）
- 餘額不足／庫存不足／數量非正／帳戶類型錯誤等錯誤（以 Python 例外類別名字串記錄）
- 造船直購與施工直購（免稅五段積分）
- 會計事件：以「假的 AccountingEngine」錄下 Python 呼叫參數，作為 GDScript accounting_events 的期望值
- 建構子驗證錯誤案例

分數一律為 [分子字串, 分母字串]；金額、數量為 raw 整數。
"""

from __future__ import annotations

import json
import random
from fractions import Fraction
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import err_name, frs, load_pricing_inputs, profile_for
from silver_sim.fixed_point import Money, Quantity
from silver_sim.ledger import AccountId, AccountType, Ledger, LedgerEntry
from silver_sim.market import CityMarket, TradeQuote, TradeReceipt
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m3a_market.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
# 固定亂數種子（用途：黃金檔可重現；單位：無；來源：本檔自訂）。
RNG_SEED_MARKET = 20260301
MONEY_SCALE = 100
QTY_SCALE = 1000
CITY_ID = "city_a"
# 每個隨機情境的操作數（控制檔案大小；單位：筆）。
RANDOM_OPS_PER_SCENARIO = 70
# 每隔幾筆操作插入一次完整快照（單位：筆）。
SNAPSHOT_EVERY = 25
# 每幾筆操作換一個回合（單位：筆）。
OPS_PER_ROUND = 10
# 價格曲線採用的貨物（含特產與零消耗量貨物）。
GOODS = ["rice", "salt", "tea", "silk", "cannons"]
SPECIALTY = ["tea", "silk"]
# 每日消耗量（貨物主單位／天；分數）。
DEFAULT_CONSUMPTION: dict[str, Fraction] = {
    "rice": Fraction(10),
    "salt": Fraction(3),
    "tea": Fraction(5, 2),
    "silk": Fraction(1, 3),
    "cannons": Fraction(0),
}
# 初始庫存天數取樣（庫存 = 天數 × 每日消耗；涵蓋各燈號）。
STOCK_DAYS = [2, 8, 15, 30, 45, 70]
# 零消耗量貨物的初始庫存（貨物主單位）。
ZERO_CONSUMPTION_STOCK_WHOLE = 500

# 帳戶：(類型, 代號, 初始 raw)。
ACCOUNTS: list[tuple[str, str, int]] = [
    ("city", "c1", 5_000_000),
    ("city_treasury", "ct1", 1_000_000),
    ("gov", "g1", 0),
    ("city_lord", "lord1", 100_000_000),
    ("dockyard", "dy1", 1_000_000_000),
    ("player", "p1", 1_000_000_000),
    ("player", "p2", 3_000),
    ("trader", "t1", 1_000_000_000),
    ("trader", "t2", 500),
]
CITY_ACCT = ("city", "c1")
TREASURY_ACCT = ("city_treasury", "ct1")
GOV_ACCT = ("gov", "g1")
WH_OWNERS = ["p1", "p2", "t1", "t2"]
BUYERS = [("player", "p1"), ("player", "p2"), ("trader", "t1"), ("trader", "t2")]


def aid(t: str, e: str) -> AccountId:
    return AccountId(AccountType(t), e)


def acct_pair(a: AccountId) -> list[str]:
    return [a.account_type.value, a.entity_id]


def _frac_pair_in(x: Fraction) -> list[int]:
    return [x.numerator, x.denominator]


class FakeEngine:
    """假的 AccountingEngine：只錄下呼叫名稱與參數。"""

    def __init__(self) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []

    def record_market_buy(self, **kw: Any) -> None:
        self.calls.append(("record_market_buy", kw))

    def record_market_sell(self, **kw: Any) -> None:
        self.calls.append(("record_market_sell", kw))

    def record_shipyard_direct_material_buy(self, **kw: Any) -> None:
        self.calls.append(("record_shipyard_direct_material_buy", kw))

    def record_construction_direct_material_buy(self, **kw: Any) -> None:
        self.calls.append(("record_construction_direct_material_buy", kw))


def _conv(v: Any) -> Any:
    if isinstance(v, AccountId):
        return acct_pair(v)
    return v


def quote_json(q: TradeQuote) -> dict[str, Any]:
    return {
        "side": q.side.value,
        "good_id": q.good_id,
        "qty_raw": q.quantity.raw,
        "raw_integral": frs(q.raw_integral_value),
        "trade_amount_raw": q.trade_amount.raw,
        "tax_amount_raw": q.tax_amount.raw,
        "net_cash_delta_raw": q.counterparty_net_cash_delta.raw,
        "stock_before_raw": q.stock_before.raw,
        "stock_after_raw": q.stock_after.raw,
        "price_before": frs(q.price_before),
        "price_after": frs(q.price_after),
        "band_before": int(q.band_before),
        "band_after": int(q.band_after),
        "city_tax_raw": q.city_tax_amount.raw,
        "gov_tax_raw": q.gov_tax_amount.raw,
    }


def receipt_json(r: TradeReceipt) -> dict[str, Any]:
    return {
        "round": r.round_index,
        "counterparty": acct_pair(r.counterparty),
        "quote": quote_json(r.quote),
        "city_accounting_cogs_raw": r.city_accounting_cogs_raw,
        "seller_accounting_cogs_raw": r.seller_accounting_cogs_raw,
    }


def entry_row(e: LedgerEntry) -> list[Any]:
    return [
        e.entry_id,
        e.round_index,
        e.category.value,
        acct_pair(e.from_account),
        acct_pair(e.to_account),
        e.amount.raw,
        e.nature.value,
        e.memo,
    ]


def _snap(consumption: dict[str, Fraction]) -> DailyConsumptionSnapshot:
    return DailyConsumptionSnapshot.from_mapping(dict(consumption))


def _frac_map(m: dict[str, Fraction]) -> dict[str, list[int]]:
    return {k: _frac_pair_in(v) for k, v in sorted(m.items())}


def _price_model() -> FiveBandPriceModel:
    rules, goods = load_pricing_inputs()
    profiles = {g["good_id"]: profile_for(g, rules) for g in goods}
    return FiveBandPriceModel(profiles)


class MarketRecorder:
    """對真實 Python CityMarket 執行操作並逐步記錄結果。"""

    def __init__(
        self,
        name: str,
        *,
        tax: Fraction = Fraction(2, 100),
        share: Fraction = Fraction(0),
        tax_account: tuple[str, str] | None = None,
        allow_negative: bool = False,
        consumption: dict[str, Fraction] | None = None,
        ref_rate: dict[str, Fraction] | None = None,
    ) -> None:
        self.name = name
        self.tax = tax
        self.share = share
        self.tax_account = tax_account
        self.allow_negative = allow_negative
        self.consumption = dict(DEFAULT_CONSUMPTION if consumption is None else consumption)
        self.ref_rate = None if ref_rate is None else dict(ref_rate)
        self.ledger = Ledger(MONEY_SCALE, trader_allow_negative_buy=allow_negative)
        self.account_ids: list[AccountId] = []
        for t, e, init in ACCOUNTS:
            a = aid(t, e)
            self.ledger.register_account(a, Money._from_trusted_raw(init, MONEY_SCALE))
            self.account_ids.append(a)
        self.city_wh = Warehouse(
            WarehouseId(WarehouseOwnerType.CITY, CITY_ID, CITY_ID), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE
        )
        self.player_whs: dict[str, Warehouse] = {
            o: Warehouse(WarehouseId(WarehouseOwnerType.PLAYER, CITY_ID, o), qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
            for o in WH_OWNERS
        }
        self.market = CityMarket(
            city_id=CITY_ID,
            city_account=aid(*CITY_ACCT),
            gov_account=aid(*GOV_ACCT),
            city_warehouse=self.city_wh,
            ledger=self.ledger,
            price_model=_price_model(),
            trade_tax_rate=tax,
            daily_consumption=_snap(self.consumption),
            specialty_goods=frozenset(SPECIALTY),
            pricing_reference_rate=None if ref_rate is None else _snap(ref_rate),
            city_trade_tax_share=share,
            city_tax_account=None if tax_account is None else aid(*tax_account),
        )
        self.engine = FakeEngine()
        self.market.set_accounting_engine(cast(Any, self.engine))
        self.ops: list[dict[str, Any]] = []
        self.receipts: dict[int, TradeReceipt] = {}
        self.rng = random.Random(RNG_SEED_MARKET + sum(map(ord, name)))

    # ------------------------------------------------------------ 工具
    def _qty(self, raw: int) -> Quantity:
        return Quantity._from_trusted_raw(raw, QTY_SCALE)

    def _wallets(self) -> list[int]:
        return [self.ledger.balance_of(a).raw for a in self.account_ids]

    def _wh_of(self, owner: str | None) -> Warehouse | None:
        return None if owner is None else self.player_whs[owner]

    @staticmethod
    def _slot(wh: Warehouse, good: str) -> list[int]:
        return [wh.quantity_of(good).raw, wh.total_cost_of(good).raw, wh.accounting_cost_raw_of(good)]

    def _min_buy(self, good: str) -> list[str] | None:
        m = self.market.min_buy_price_today(good)
        return None if m is None else frs(m)

    def _state(self, start: int, good: str, owner: str | None) -> dict[str, Any]:
        wh = self._wh_of(owner)
        return {
            "wallets": self._wallets(),
            "entries": [entry_row(e) for e in self.ledger.iter_entries_since(start)],
            "city_slot": self._slot(self.city_wh, good),
            "wh_slot": None if wh is None else self._slot(wh, good),
            "min_buy": self._min_buy(good),
        }

    def _drain_events(self, rnd: int, good: str, qty: int) -> list[dict[str, Any]]:
        out: list[dict[str, Any]] = []
        for kind, kw in self.engine.calls:
            ev: dict[str, Any] = {
                "kind": kind,
                "round": rnd,
                "city_id": CITY_ID,
                "good_id": good,
                "qty_raw": qty,
            }
            for k, v in kw.items():
                ev[k] = _conv(v)
            out.append(ev)
        self.engine.calls.clear()
        return out

    def _append(self, op: dict[str, Any]) -> int:
        self.ops.append(op)
        return len(self.ops) - 1

    # ------------------------------------------------------------ 操作
    def stock(self, owner: str | None, good: str, qty_raw: int, total_cost_raw: int, acct_raw: int) -> None:
        wh = self.city_wh if owner is None else self.player_whs[owner]
        wh.deposit_with_total_cost(
            good,
            self._qty(qty_raw),
            Money._from_trusted_raw(total_cost_raw, MONEY_SCALE),
            accounting_cost_raw=acct_raw,
        )
        self._append(
            {"op": "stock", "wh": owner, "good": good, "qty_raw": qty_raw,
             "total_cost_raw": total_cost_raw, "acct_raw": acct_raw, "result": {"ok": True}}
        )

    def quote(self, side: str, good: str, qty_raw: int) -> None:
        res: dict[str, Any]
        try:
            q = (self.market.quote_buy if side == "buy" else self.market.quote_sell)(good, self._qty(qty_raw))
            res = {"ok": True, "quote": quote_json(q)}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self._append({"op": "quote", "side": side, "good": good, "qty_raw": qty_raw, "result": res})

    def tax_calc(self, amount_raw: int) -> None:
        total, city, gov = self.market.compute_trade_tax(Money._from_trusted_raw(amount_raw, MONEY_SCALE))
        self._append({"op": "tax", "amount_raw": amount_raw, "result": [total.raw, city.raw, gov.raw]})

    def _trade(
        self,
        op: dict[str, Any],
        fn: Any,
    ) -> None:
        start = self.ledger.total_entry_count
        self.engine.calls.clear()
        res: dict[str, Any]
        receipt: TradeReceipt | None = None
        try:
            receipt = fn()
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        else:
            assert receipt is not None
            res = {
                "ok": True,
                "receipt": receipt_json(receipt),
                "events": self._drain_events(op["round"], op["good"], op["qty_raw"]),
            }
        self.engine.calls.clear()
        res["state"] = self._state(start, op["good"], op.get("wh"))
        idx = self._append({**op, "result": res})
        if receipt is not None:
            self.receipts[idx] = receipt

    def buy(self, rnd: int, who: tuple[str, str], good: str, qty_raw: int, owner: str | None, fleet_id: str | None) -> None:
        op = {"op": "buy", "round": rnd, "who": list(who), "good": good, "qty_raw": qty_raw, "wh": owner, "fleet_id": fleet_id}
        self._trade(
            op,
            lambda: self.market.buy_from_city(
                round_index=rnd, buyer_account=aid(*who), good_id=good, quantity=self._qty(qty_raw),
                buyer_warehouse=self._wh_of(owner), fleet_id=fleet_id,
            ),
        )

    def sell(self, rnd: int, who: tuple[str, str], good: str, qty_raw: int, owner: str | None, defer: bool) -> None:
        op = {"op": "sell", "round": rnd, "who": list(who), "good": good, "qty_raw": qty_raw, "wh": owner, "defer": defer}
        self._trade(
            op,
            lambda: self.market.sell_to_city(
                round_index=rnd, seller_account=aid(*who), good_id=good, quantity=self._qty(qty_raw),
                seller_warehouse=self._wh_of(owner), defer_accounting=defer,
            ),
        )

    def shipyard_buy(self, rnd: int, who: tuple[str, str], good: str, qty_raw: int, memo: str) -> None:
        op = {"op": "shipyard_buy", "round": rnd, "who": list(who), "good": good, "qty_raw": qty_raw, "memo": memo}
        self._trade(
            op,
            lambda: self.market.execute_shipyard_direct_buy(
                round_index=rnd, buyer_account=aid(*who), good_id=good, quantity=self._qty(qty_raw), memo=memo
            ),
        )

    def construction_buy(self, rnd: int, who: tuple[str, str], good: str, qty_raw: int, housing: bool, memo: str) -> None:
        op = {"op": "construction_buy", "round": rnd, "who": list(who), "good": good, "qty_raw": qty_raw,
              "housing": housing, "memo": memo}
        self._trade(
            op,
            lambda: self.market.execute_construction_direct_buy(
                round_index=rnd, buyer_account=aid(*who), good_id=good, quantity=self._qty(qty_raw),
                is_housing_construction=housing, memo=memo,
            ),
        )

    def fleet_sell(self, ref: int, fleet_id: str, seller_cogs_raw: int) -> None:
        receipt = self.receipts[ref]
        self.engine.calls.clear()
        self.market.record_fleet_sell_accounting(receipt=receipt, fleet_id=fleet_id, seller_cogs_raw=seller_cogs_raw)
        events = self._drain_events(receipt.round_index, receipt.quote.good_id, receipt.quote.quantity.raw)
        self._append({"op": "fleet_sell", "ref": ref, "fleet_id": fleet_id, "seller_cogs_raw": seller_cogs_raw,
                      "result": {"ok": True, "events": events}})

    def update_consumption(self, consumption: dict[str, Fraction], ref: dict[str, Fraction] | None) -> None:
        self.consumption = dict(consumption)
        self.ref_rate = None if ref is None else dict(ref)
        self.market.update_daily_consumption(
            _snap(consumption), pricing_reference_rate=None if ref is None else _snap(ref)
        )
        self._append({"op": "update_consumption", "consumption": _frac_map(consumption),
                      "ref": None if ref is None else _frac_map(ref), "result": {"ok": True}})

    def current(self, good: str) -> None:
        m = self.market
        self._append({"op": "current", "good": good, "result": {
            "price": frs(m.current_price(good)),
            "band": int(m.current_band(good)),
            "max_buyable_raw": m.max_buyable_quantity(good).raw,
            "min_buy": self._min_buy(good),
        }})

    def snapshot(self) -> None:
        rep = self.ledger.verify_conservation(None, full_replay=True)
        self._append({"op": "snapshot", "result": {
            "wallets": self._wallets(),
            "entry_count": self.ledger.total_entry_count,
            "city": {g: self._slot(self.city_wh, g) for g in GOODS},
            "players": {o: {g: self._slot(w, g) for g in GOODS} for o, w in sorted(self.player_whs.items())},
            "min_buy": {g: self._min_buy(g) for g in GOODS},
            "conservation": [rep.wallet_net_sum.raw, rep.mars_pool_net.raw, rep.imbalance.raw, rep.entry_count],
        }})

    # ------------------------------------------------------------ 整理輸出
    def finish(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "city_id": CITY_ID,
            "allow_negative_buy": self.allow_negative,
            "accounts": [list(a) for a in ACCOUNTS],
            "city_account": list(CITY_ACCT),
            "city_tax_account": None if self.tax_account is None else list(self.tax_account),
            "gov_account": list(GOV_ACCT),
            "tax_rate": _frac_pair_in(self.tax),
            "share": _frac_pair_in(self.share),
            "specialty": list(SPECIALTY),
            "wh_owners": list(WH_OWNERS),
            "goods": list(GOODS),
            "consumption": _frac_map(DEFAULT_CONSUMPTION if self.initial_consumption is None else self.initial_consumption),
            "ref_rate": None if self.initial_ref is None else _frac_map(self.initial_ref),
            "ops": self.ops,
        }

    initial_consumption: dict[str, Fraction] | None = None
    initial_ref: dict[str, Fraction] | None = None


def new_recorder(name: str, **kw: Any) -> MarketRecorder:
    rec = MarketRecorder(name, **kw)
    rec.initial_consumption = dict(rec.consumption)
    rec.initial_ref = None if rec.ref_rate is None else dict(rec.ref_rate)
    return rec


def stock_city(rec: MarketRecorder) -> None:
    """依各貨物每日消耗量建立初始城市庫存（業務成本與會計成本刻意不同，以驗證雙桶）。"""
    rng = rec.rng
    for g in GOODS:
        cons = rec.consumption.get(g, Fraction(0))
        if cons == 0:
            whole = ZERO_CONSUMPTION_STOCK_WHOLE
        else:
            whole = max(1, int(cons * rng.choice(STOCK_DAYS)))
        qty_raw = whole * QTY_SCALE
        total = qty_raw * rng.choice([7, 11, 13]) // 10
        rec.stock(None, g, qty_raw, total, total * rng.choice([9, 10]) // 10)


def _pick_qty(rng: random.Random, stock: int) -> int:
    kind = rng.choice(["one", "small", "small", "third", "half", "all", "over", "rand", "rand", "zero", "neg"])
    if kind == "one":
        return 1
    if kind == "small":
        return rng.choice([2, 7, 33, 250, 999, 1000])
    if kind == "third":
        return max(stock // 3, 1)
    if kind == "half":
        return max(stock // 2, 1)
    if kind == "all":
        return max(stock, 1)
    if kind == "over":
        return stock + rng.choice([1, 5, 1000])
    if kind == "zero":
        return 0
    if kind == "neg":
        return -rng.choice([1, 50])
    return rng.randint(1, max(stock * 2, 10))


def random_ops(rec: MarketRecorder, count: int, *, direct_weight: int = 1) -> None:
    rng = rec.rng
    kinds = (
        ["buy"] * 6 + ["sell"] * 6 + ["quote"] * 2 + ["tax"] + ["stock"] + ["current"] + ["fleet"]
        + ["shipyard"] * direct_weight + ["construction"] * direct_weight
    )
    sell_ops: list[int] = []
    for i in range(count):
        rnd = i // OPS_PER_ROUND + 1
        good = rng.choice(GOODS)
        kind = rng.choice(kinds)
        who = rng.choice(BUYERS)
        owner = who[1] if rng.random() < 0.6 else None
        city_stock = rec.city_wh.quantity_of(good).raw
        if kind == "buy":
            rec.buy(rnd, who, good, _pick_qty(rng, city_stock), owner, rng.choice([None, None, "fleet_x"]))
        elif kind == "sell":
            wh = rec._wh_of(owner)
            stock = city_stock if wh is None else wh.quantity_of(good).raw
            defer = rng.random() < 0.4
            rec.sell(rnd, who, good, _pick_qty(rng, stock), owner, defer)
            if defer and (len(rec.ops) - 1) in rec.receipts:
                sell_ops.append(len(rec.ops) - 1)
        elif kind == "quote":
            rec.quote(rng.choice(["buy", "sell"]), good, _pick_qty(rng, city_stock))
        elif kind == "tax":
            rec.tax_calc(rng.choice([0, 1, 49, 50, 99, 100, 12345, 987654321]))
        elif kind == "stock":
            q = rng.choice([1, 333, 5000, 90000])
            total = q * rng.choice([3, 11, 17])
            rec.stock(rng.choice(WH_OWNERS), good, q, total, total * rng.choice([5, 8, 10]) // 10)
        elif kind == "current":
            rec.current(good)
        elif kind == "fleet":
            if sell_ops:
                rec.fleet_sell(sell_ops.pop(), "fleet_" + str(i), rng.choice([0, 1, 500, 99999]))
        elif kind == "shipyard":
            who2 = rng.choice(
                [("dockyard", "dy1"), ("city", "c1"), ("city_treasury", "ct1"), ("player", "p1"),
                 ("city_lord", "lord1"), ("trader", "t1"), ("gov", "g1")]
            )
            rec.shipyard_buy(rnd, who2, good, _pick_qty(rng, city_stock), rng.choice(["", "ship_memo"]))
        else:
            who3 = rng.choice(
                [("city_lord", "lord1"), ("city_treasury", "ct1"), ("city", "c1"), ("player", "p1"),
                 ("dockyard", "dy1"), ("trader", "t1"), ("gov", "g1")]
            )
            rec.construction_buy(
                rnd, who3, good, _pick_qty(rng, city_stock), rng.choice([True, False]),
                rng.choice(["", "build_memo"]),
            )
        if (i + 1) % SNAPSHOT_EVERY == 0:
            rec.snapshot()
    rec.snapshot()


# ====================================================================== 情境

def scenario_edges() -> dict[str, Any]:
    """手寫邊界與錯誤案例。"""
    rec = new_recorder("edges_and_errors", tax=Fraction(2, 100), share=Fraction(1, 2), tax_account=TREASURY_ACCT)
    stock_city(rec)
    p1 = ("player", "p1")
    p2 = ("player", "p2")
    t2 = ("trader", "t2")
    stock = rec.city_wh.quantity_of("rice").raw
    # 數量非正、不合法交易對手、庫存不足。
    rec.buy(1, p1, "rice", 0, None, None)
    rec.buy(1, p1, "rice", -5, "p1", None)
    rec.buy(1, ("gov", "g1"), "rice", 1000, None, None)
    rec.buy(1, ("city", "c1"), "rice", 1000, None, None)
    rec.buy(1, p1, "rice", stock + 1, "p1", None)
    rec.sell(1, ("gov", "g1"), "rice", 1000, None, False)
    rec.sell(1, p1, "rice", 0, None, False)
    rec.sell(1, p1, "rice", 1000, "p1", False)  # 賣方倉庫無貨
    # 餘額不足（p2 僅 3000 raw、t2 僅 500 raw；ACTIVE 門檻）。
    rec.buy(2, p2, "rice", 1000, "p2", None)
    rec.buy(2, t2, "salt", 1, None, None)
    rec.buy(2, t2, "rice", 1, "t2", None)
    # 買到恰好剩零庫存，再買、再賣回去。
    rec.buy(3, p1, "rice", stock, "p1", "fleet_all")
    rec.buy(3, p1, "rice", 1, "p1", None)
    rec.current("rice")
    rec.snapshot()
    rec.sell(4, p1, "rice", stock, "p1", False)
    rec.sell(4, p1, "rice", 1, None, False)
    rec.sell(4, p1, "rice", 1, "p1", True)
    # 極小量買賣（成交額／稅額小）。
    for q in (1, 2, 3):
        rec.quote("buy", "salt", q)
        rec.quote("sell", "salt", q)
        rec.buy(5, p1, "salt", q, "p1", None)
        rec.sell(5, p1, "salt", q, "p1", False)
    # 買完賣完的倉庫雙桶歸零與重新入庫。
    wh_stock = rec.player_whs["p1"].quantity_of("salt").raw
    rec.sell(6, p1, "salt", wh_stock, "p1", False)
    rec.snapshot()
    # 直購錯誤：買方類型錯誤、庫存不足、數量非正。
    rec.shipyard_buy(7, ("trader", "t1"), "timber", 1000, "")
    rec.shipyard_buy(7, ("dockyard", "dy1"), "rice", stock * 10, "")
    rec.shipyard_buy(7, ("dockyard", "dy1"), "rice", 0, "")
    rec.construction_buy(7, ("dockyard", "dy1"), "rice", 1000, True, "")
    rec.construction_buy(7, ("player", "p2"), "silk", 100, False, "")
    rec.construction_buy(7, ("city_lord", "lord1"), "rice", -1, False, "")
    # 稅額計算邊界。
    for amt in (0, 1, 24, 25, 49, 50, 51, 100, 12345):
        rec.tax_calc(amt)
    rec.snapshot()
    return rec.finish()


def scenario_direct_buys() -> dict[str, Any]:
    rec = new_recorder("direct_buys_heavy", tax=Fraction(2, 100), share=Fraction(0), tax_account=None)
    stock_city(rec)
    random_ops(rec, RANDOM_OPS_PER_SCENARIO, direct_weight=8)
    return rec.finish()


def scenario_update_consumption() -> dict[str, Fraction | Any]:
    rec = new_recorder("update_consumption_and_ref_rate", tax=Fraction(1, 50), share=Fraction(1, 4))
    stock_city(rec)
    random_ops(rec, RANDOM_OPS_PER_SCENARIO // 2)
    zero = {g: Fraction(0) for g in GOODS}
    rec.update_consumption(zero, None)
    for g in GOODS:
        rec.current(g)
    random_ops(rec, RANDOM_OPS_PER_SCENARIO // 2)
    ref = {g: DEFAULT_CONSUMPTION[g] * 3 + Fraction(1, 7) for g in GOODS}
    rec.update_consumption(DEFAULT_CONSUMPTION, ref)
    for g in GOODS:
        rec.current(g)
    random_ops(rec, RANDOM_OPS_PER_SCENARIO // 2)
    return rec.finish()


def scenario_big() -> dict[str, Any]:
    rec = new_recorder("big_values", tax=Fraction(2, 100), share=Fraction(3, 10), tax_account=TREASURY_ACCT)
    big = {"rice": 10**9, "salt": 10**8, "tea": 10**9, "silk": 10**7, "cannons": 10**9}
    for g, q in big.items():
        total = q * 12 // 10
        rec.stock(None, g, q, total, total * 9 // 10)
    for g, q in big.items():
        rec.stock("p1", g, q // 2, q * 6 // 10, q * 5 // 10)
    for i, g in enumerate(GOODS):
        for q in (10**4, 10**7, 3 * 10**8):
            rec.quote("buy", g, q)
            rec.quote("sell", g, q)
        rec.buy(1 + i, ("player", "p1"), g, 10**7, "p1", None)
        rec.sell(1 + i, ("trader", "t1"), g, 10**6, None, False)
    rec.snapshot()
    return rec.finish()


def constructor_cases() -> list[dict[str, Any]]:
    """建構子驗證案例（Python 一律拋 ValueError；合法者為 ok）。"""
    base: dict[str, Any] = {
        "city_id": CITY_ID,
        "city_account": list(CITY_ACCT),
        "tax_account": None,
        "gov_account": list(GOV_ACCT),
        "wh_owner_type": "city",
        "wh_money_scale": MONEY_SCALE,
        "tax_rate": [2, 100],
        "share": [0, 1],
    }
    variants: list[tuple[str, dict[str, Any]]] = [
        ("ok_default", {}),
        ("ok_tax_account_city", {"tax_account": list(CITY_ACCT)}),
        ("ok_tax_account_treasury", {"tax_account": list(TREASURY_ACCT)}),
        ("ok_share_one", {"share": [1, 1]}),
        ("ok_share_partial", {"share": [3, 7]}),
        ("ok_tax_zero", {"tax_rate": [0, 1]}),
        ("empty_city_id", {"city_id": ""}),
        ("city_account_wrong_type", {"city_account": ["player", "p1"]}),
        ("tax_account_wrong_type", {"tax_account": ["gov", "g1"]}),
        ("tax_account_player", {"tax_account": ["player", "p1"]}),
        ("gov_account_wrong_type", {"gov_account": ["city", "c1"]}),
        ("warehouse_player_owner", {"wh_owner_type": "player"}),
        ("warehouse_scale_mismatch", {"wh_money_scale": 1000}),
        ("negative_tax", {"tax_rate": [-1, 100]}),
        ("share_over_one", {"share": [101, 100]}),
        ("share_negative", {"share": [-1, 100]}),
    ]
    out: list[dict[str, Any]] = []
    model = _price_model()
    for name, delta in variants:
        case = {**base, **delta, "name": name}
        ledger = Ledger(MONEY_SCALE)
        for t, e, init in ACCOUNTS:
            ledger.register_account(aid(t, e), Money._from_trusted_raw(init, MONEY_SCALE))
        res: str
        try:
            wh = Warehouse(
                WarehouseId(WarehouseOwnerType(case["wh_owner_type"]), CITY_ID, CITY_ID),
                qty_scale=QTY_SCALE,
                money_scale=case["wh_money_scale"],
            )
            CityMarket(
                city_id=case["city_id"],
                city_account=aid(*case["city_account"]),
                gov_account=aid(*case["gov_account"]),
                city_warehouse=wh,
                ledger=ledger,
                price_model=model,
                trade_tax_rate=Fraction(*case["tax_rate"]),
                daily_consumption=_snap(DEFAULT_CONSUMPTION),
                specialty_goods=frozenset(SPECIALTY),
                city_trade_tax_share=Fraction(*case["share"]),
                city_tax_account=None if case["tax_account"] is None else aid(*case["tax_account"]),
            )
            res = "ok"
        except Exception as exc:  # noqa: BLE001
            res = err_name(exc)
        case["result"] = res
        out.append(case)
    return out


def build() -> dict[str, Any]:
    scenarios: list[dict[str, Any]] = [scenario_edges()]
    # (名稱, 稅率, 城政拆帳, 稅收帳戶, 允許散商負餘額買入)
    configs: list[tuple[str, Fraction, Fraction, tuple[str, str] | None, bool]] = [
        ("tax_2pct_share_0_city_acct", Fraction(2, 100), Fraction(0), None, False),
        ("tax_0", Fraction(0), Fraction(0), None, False),
        ("tax_0_share_half_treasury", Fraction(0), Fraction(1, 2), TREASURY_ACCT, False),
        ("tax_tiny_share_half_treasury", Fraction(1, 100000), Fraction(1, 2), TREASURY_ACCT, False),
        ("tax_2pct_share_half_treasury", Fraction(2, 100), Fraction(1, 2), TREASURY_ACCT, False),
        ("tax_2pct_share_full_treasury", Fraction(2, 100), Fraction(1), TREASURY_ACCT, False),
        ("tax_6pct_share_third_city_acct", Fraction(3, 50), Fraction(1, 3), None, False),
        ("tax_third_share_two_thirds_treasury", Fraction(1, 3), Fraction(2, 3), TREASURY_ACCT, False),
        ("tax_2pct_share_7_10_trader_negative_allowed", Fraction(2, 100), Fraction(7, 10), TREASURY_ACCT, True),
    ]
    for name, tax, share, tax_acct, allow_neg in configs:
        rec = new_recorder(name, tax=tax, share=share, tax_account=tax_acct, allow_negative=allow_neg)
        stock_city(rec)
        random_ops(rec, RANDOM_OPS_PER_SCENARIO)
        scenarios.append(rec.finish())
    scenarios.append(scenario_direct_buys())
    scenarios.append(scenario_update_consumption())
    scenarios.append(scenario_big())
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "qty_scale": QTY_SCALE,
        "money_scale": MONEY_SCALE,
        "constructor_cases": constructor_cases(),
        "scenarios": scenarios,
    }


if __name__ == "__main__":
    g = build()
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT_PATH.write_text(
        json.dumps(g, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n", encoding="utf-8"
    )
    print(f"wrote {OUTPUT_PATH} ({OUTPUT_PATH.stat().st_size} bytes)")
