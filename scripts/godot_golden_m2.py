"""Godot 移植專項 M2 黃金檔產生器（以 Python 凍結核心為標準答案 Oracle）。

產出（皆為整數／字串／布林／null，零浮點；分數一律為十進位字串或 [分子, 分母] 整數對）：
- m2_ledger.json     分類帳：11 類流向白名單矩陣、ACTIVE/PASSIVE 門檻、原子回滾、
                     滾動封存＋分段重播、過期游標、守恆檢核、隨機混合情境
- m2_pricing.json    定價：真實 data/goods.json 全部 20 種貨物 × 特產／非特產折點、
                     點價與燈號、梯形積分（含 1 raw ～ 10^10 raw 極端）、每日消耗量與參考規模
- m2_warehouse.json  倉庫：雙成本桶、部分出庫 floor、歸零清零、批次槽位往返、註冊表

另外 Godot 端直接重用 tests/golden/phase1_ledger.json、phase2_pricing.json、phase1_warehouse.json。
"""

from __future__ import annotations

import json
import random
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
    _validate_flow_rule,
)
from silver_sim.pricing import (
    FiveBandPriceModel,
    GoodPriceProfile,
    WorkshopDemandSpec,
    WorkshopProductionCapacitySpec,
    compute_city_daily_consumption,
    compute_city_pricing_reference_rate,
)
from silver_sim.warehouse import (
    InsufficientStockError,
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
# 固定亂數種子（用途：黃金檔可重現；單位：無）。
RNG_SEED_LEDGER = 20260201
RNG_SEED_PRICING = 20260202
RNG_SEED_WAREHOUSE = 20260203

MONEY_SCALE_DEFAULT = 100
QTY_SCALE_DEFAULT = 1000
# 隨機情境規模（控制檔案大小）。
LEDGER_RANDOM_TX_COUNT = 420
LEDGER_ARCHIVE_EVERY = 45
PRICING_STOCK_POINTS_PER_CASE = 5
PRICING_TRADE_PAIRS_PER_CASE = 3
PRICING_TRIPLES_PER_CASE = 1
# 每組消耗量取庫存樣本的最大嘗試次數（消耗量為 0 時可取樣點有限，避免無窮迴圈）。
STOCK_POINT_MAX_ATTEMPTS = 200
WAREHOUSE_RANDOM_OP_COUNT = 260

ERROR_NAMES = {
    "InvalidMoneyFlowError",
    "InsufficientFundsError",
    "ConservationViolationError",
    "StaleLedgerCursorError",
    "ValueError",
    "KeyError",
    "InsufficientStockError",
    "TypeError",
    "ZeroDivisionError",
}


def fr(x: Fraction) -> list[int]:
    return [x.numerator, x.denominator]


def frs(x: Fraction) -> list[str]:
    """分數轉 [分子字串, 分母字串]（避免超過 int64 的大整數）。"""
    return [str(x.numerator), str(x.denominator)]


def err_name(exc: BaseException) -> str:
    name = type(exc).__name__
    if name not in ERROR_NAMES:
        raise AssertionError(f"未預期的例外類別 {name}: {exc}")
    return name


# ====================================================================== Ledger

ALL_TYPES = [t.value for t in AccountType]
ALL_CATEGORIES = [c.value for c in MoneyFlowCategory]


def aid(t: str, e: str) -> AccountId:
    return AccountId(AccountType(t), e)


class LedgerRecorder:
    """對真實 Python Ledger 執行操作並逐步記錄結果（成功資料或例外類別名）。"""

    def __init__(self, name: str, money_scale: int, allow_negative: bool) -> None:
        self.name = name
        self.money_scale = money_scale
        self.allow_negative = allow_negative
        self.ledger = Ledger(money_scale, trader_allow_negative_buy=allow_negative)
        self.ops: list[dict[str, Any]] = []

    def _money(self, raw: int) -> Money:
        return Money._from_trusted_raw(raw, self.money_scale)

    def register(self, t: str, e: str, initial_raw: int) -> None:
        res: dict[str, Any]
        try:
            self.ledger.register_account(aid(t, e), self._money(initial_raw))
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "register", "type": t, "id": e, "initial_raw": initial_raw, "result": res})

    def transfer_atomic(self, round_index: int, specs: list[dict[str, Any]]) -> None:
        res: dict[str, Any]
        try:
            built = tuple(
                TransferSpec(
                    category=MoneyFlowCategory(s["category"]),
                    from_account=aid(*s["from"]),
                    to_account=aid(*s["to"]),
                    amount=self._money(s["amount_raw"]),
                    nature=ExpenseNature(s["nature"]),
                    memo=s["memo"],
                )
                for s in specs
            )
            created = self.ledger.transfer_atomic(round_index, built)
            res = {"ok": True, "count": len(created), "entry_ids": [e.entry_id for e in created]}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "transfer_atomic", "round": round_index, "specs": specs, "result": res})

    def archive(self, up_to: int | None, prune: int | None) -> None:
        res: dict[str, Any]
        try:
            rep = self.ledger.archive_entries(up_to_seq=up_to, prune_rounds_up_to=prune)
            res = {
                "ok": True,
                "archived_entries_delta": rep.archived_entries_delta,
                "archived_entry_count_total": rep.archived_entry_count_total,
                "archived_round_count_delta": rep.archived_round_count_delta,
                "segment_imbalance_raw": rep.segment_imbalance_raw,
            }
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "archive", "up_to": up_to, "prune": prune, "result": res})

    def verify(self, round_index: int | None, full_replay: bool) -> None:
        res: dict[str, Any]
        try:
            rep = self.ledger.verify_conservation(round_index, full_replay=full_replay)
            res = {
                "ok": True,
                "round_index": rep.round_index,
                "wallet_net_sum_raw": rep.wallet_net_sum.raw,
                "mars_pool_net_raw": rep.mars_pool_net.raw,
                "imbalance_raw": rep.imbalance.raw,
                "entry_count": rep.entry_count,
                "per_account_deltas": [
                    [a.account_type.value, a.entity_id, m.raw] for a, m in rep.per_account_deltas
                ],
            }
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "verify", "round": round_index, "full_replay": full_replay, "result": res})

    def assert_conservation(self, round_index: int | None) -> None:
        res: dict[str, Any]
        try:
            self.ledger.assert_conservation(round_index)
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "assert", "round": round_index, "result": res})

    @staticmethod
    def _entry_row(e: Any) -> list[Any]:
        return [
            e.entry_id,
            e.round_index,
            e.category.value,
            [e.from_account.account_type.value, e.from_account.entity_id],
            [e.to_account.account_type.value, e.to_account.entity_id],
            e.amount.raw,
            e.nature.value,
            e.memo,
        ]

    def entries_since(self, start: int) -> None:
        res: dict[str, Any]
        try:
            rows = [self._entry_row(e) for e in self.ledger.iter_entries_since(start)]
            res = {"ok": True, "entries": rows}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "entries_since", "start": start, "result": res})

    def all_entries(self) -> None:
        res: dict[str, Any]
        try:
            rows = [self._entry_row(e) for e in self.ledger.entries]
            res = {"ok": True, "entries": rows}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "all_entries", "result": res})

    def snapshot(self) -> None:
        led = self.ledger
        accts = led.list_accounts()
        replay = led.archived_replay_net_delta_by_account
        res = {
            "accounts": [
                [
                    a.account_type.value,
                    a.entity_id,
                    led.balance_of(a).raw,
                    led.initial_balance_of(a).raw,
                    led.min_balance_of(a).raw,
                ]
                for a in accts
            ],
            "total_entry_count": led.total_entry_count,
            "archived_entry_count": led.archived_entry_count,
            "archived_replay": [[a.account_type.value, a.entity_id, replay.get(a, 0)] for a in accts],
        }
        self.ops.append({"op": "snapshot", "result": res})

    def finish(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "money_scale": self.money_scale,
            "allow_negative_buy": self.allow_negative,
            "ops": self.ops,
        }


def spec_dict(cat: str, frm: tuple[str, str], to: tuple[str, str], amount: int, nature: str, memo: str = "") -> dict[str, Any]:
    return {"category": cat, "from": list(frm), "to": list(to), "amount_raw": amount, "nature": nature, "memo": memo}


MARS = ("mars_pool", "MARS_POOL")


def ledger_flow_matrix() -> dict[str, Any]:
    """11 類 × 9 × 9 類型的流向白名單矩陣（PASSIVE、金額 1）。每種類型兩個帳戶（火星池一個）。"""
    rec = LedgerRecorder("flow_matrix", MONEY_SCALE_DEFAULT, False)
    for t in ALL_TYPES:
        if t != "mars_pool":
            rec.register(t, f"{t}_1", 0)
            rec.register(t, f"{t}_2", 0)

    def acct(t: str, second: bool) -> tuple[str, str]:
        if t == "mars_pool":
            return MARS
        return (t, f"{t}_2" if second else f"{t}_1")

    for cat in ALL_CATEGORIES:
        for ft in ALL_TYPES:
            for tt in ALL_TYPES:
                frm = acct(ft, False)
                to = acct(tt, ft == tt and ft != "mars_pool")
                rec.transfer_atomic(1, [spec_dict(cat, frm, to, 1, "passive")])
    # 自我轉帳、零額、負額。
    rec.transfer_atomic(1, [spec_dict("market_trade", ("city", "city_1"), ("city", "city_1"), 5, "passive")])
    rec.transfer_atomic(1, [spec_dict("market_trade", ("city", "city_1"), ("player", "player_1"), 0, "passive")])
    rec.transfer_atomic(1, [spec_dict("market_trade", ("city", "city_1"), ("player", "player_1"), -7, "passive")])
    # 空批次、負回合、未註冊帳戶。
    rec.transfer_atomic(2, [])
    rec.transfer_atomic(-1, [spec_dict("market_trade", ("city", "city_1"), ("player", "player_1"), 3, "passive")])
    rec.transfer_atomic(2, [spec_dict("market_trade", ("city", "ghost"), ("player", "player_1"), 3, "passive")])
    rec.transfer_atomic(2, [spec_dict("market_trade", ("city", "city_1"), ("player", "ghost"), 3, "passive")])
    # 註冊錯誤：重複、空 ID、第二個火星池。
    rec.register("city", "city_1", 0)
    rec.register("city", "", 0)
    rec.register("mars_pool", "OTHER_MARS", 0)
    rec.register("mars_pool", "MARS_POOL", 0)
    rec.verify(None, True)
    rec.verify(1, True)
    rec.assert_conservation(None)
    rec.assert_conservation(1)
    rec.snapshot()
    return rec.finish()


def ledger_active_gates() -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for allow in (False, True):
        rec = LedgerRecorder(f"active_gates_allow_{str(allow).lower()}", MONEY_SCALE_DEFAULT, allow)
        for t, e, init in [
            ("city", "c1", 0),
            ("city_lord", "l1", 0),
            ("city_treasury", "t1", 0),
            ("gov", "g1", 0),
            ("player", "p1", 1000),
            ("trader", "tr1", 1000),
            ("dockyard", "d1", 0),
            ("lighterage", "lg1", 0),
        ]:
            rec.register(t, e, init)
        for who in (("player", "p1"), ("trader", "tr1")):
            # 恰好等於餘額、超出 1、分兩筆合計超出、ACTIVE 與 PASSIVE 對照。
            rec.transfer_atomic(1, [spec_dict("market_trade", who, ("city", "c1"), 1000, "active")])
            rec.snapshot()
            rec.transfer_atomic(1, [spec_dict("market_trade", who, ("city", "c1"), 1, "active")])
            rec.transfer_atomic(1, [spec_dict("market_trade", ("city", "c1"), who, 5000, "passive")])
            rec.transfer_atomic(
                1,
                [
                    spec_dict("market_trade", who, ("city", "c1"), 3000, "active"),
                    spec_dict("trade_tax", who, ("gov", "g1"), 2001, "active"),
                ],
            )
            rec.transfer_atomic(
                1,
                [
                    spec_dict("market_trade", who, ("city", "c1"), 3000, "active"),
                    spec_dict("trade_tax", who, ("gov", "g1"), 2000, "active"),
                ],
            )
            rec.transfer_atomic(1, [spec_dict("wage", who, MARS, 99999, "passive")])
            rec.transfer_atomic(1, [spec_dict("market_trade", who, ("city", "c1"), 1, "active")])
            rec.snapshot()
        # 其他類型即使 ACTIVE 也不受餘額限制。
        rec.transfer_atomic(2, [spec_dict("market_trade", ("city", "c1"), ("player", "p1"), 999999, "active")])
        rec.transfer_atomic(2, [spec_dict("market_trade", ("dockyard", "d1"), ("trader", "tr1"), 50, "active")])
        rec.transfer_atomic(2, [spec_dict("land_rent", ("trader", "tr1"), ("city", "c1"), 77, "passive")])
        rec.transfer_atomic(2, [spec_dict("land_rent", ("city_lord", "l1"), ("city_treasury", "t1"), 88, "passive")])
        rec.snapshot()
        rec.verify(None, True)
        rec.assert_conservation(None)
        out.append(rec.finish())
    return out


def ledger_atomic_rollback() -> dict[str, Any]:
    rec = LedgerRecorder("atomic_rollback", MONEY_SCALE_DEFAULT, False)
    for t, e, init in [("city", "c1", 0), ("gov", "g1", 0), ("player", "p1", 500), ("trader", "tr1", 500)]:
        rec.register(t, e, init)
    rec.snapshot()
    # 第一筆合法、第二筆非法流向：整批應完全回滾。
    rec.transfer_atomic(
        1,
        [
            spec_dict("market_trade", ("player", "p1"), ("city", "c1"), 100, "active"),
            spec_dict("trade_tax", ("gov", "g1"), ("city", "c1"), 5, "passive"),
        ],
    )
    rec.snapshot()
    # 第一筆合法、第二筆餘額不足。
    rec.transfer_atomic(
        1,
        [
            spec_dict("market_trade", ("player", "p1"), ("city", "c1"), 100, "active"),
            spec_dict("market_trade", ("player", "p1"), ("city", "c1"), 401, "active"),
        ],
    )
    rec.snapshot()
    rec.transfer_atomic(
        1,
        [
            spec_dict("market_trade", ("player", "p1"), ("city", "c1"), 100, "active", "ok-a"),
            spec_dict("trade_tax", ("player", "p1"), ("gov", "g1"), 2, "active", "ok-b"),
        ],
    )
    rec.snapshot()
    rec.entries_since(0)
    rec.verify(1, True)
    return rec.finish()


def _valid_triples(accounts: list[tuple[str, str]]) -> list[tuple[str, tuple[str, str], tuple[str, str]]]:
    triples: list[tuple[str, tuple[str, str], tuple[str, str]]] = []
    for cat in MoneyFlowCategory:
        for a in accounts:
            for b in accounts:
                if a == b:
                    continue
                try:
                    _validate_flow_rule(
                        TransferSpec(
                            category=cat,
                            from_account=aid(*a),
                            to_account=aid(*b),
                            amount=Money._from_trusted_raw(1, MONEY_SCALE_DEFAULT),
                            nature=ExpenseNature.PASSIVE,
                        )
                    )
                except ValueError:
                    continue
                triples.append((cat.value, a, b))
    return triples


def ledger_archive_and_random(allow: bool) -> dict[str, Any]:
    """隨機交易＋週期性滾動封存＋分段重播＋過期游標錯誤。"""
    rng = random.Random(RNG_SEED_LEDGER + (1 if allow else 0))
    rec = LedgerRecorder(f"archive_random_allow_{str(allow).lower()}", MONEY_SCALE_DEFAULT, allow)
    accounts: list[tuple[str, str, int]] = [
        ("city", "c1", 100000),
        ("city", "c2", 100000),
        ("city_lord", "l1", 50000),
        ("city_treasury", "t1", 0),
        ("gov", "g1", 0),
        ("player", "p1", 30000),
        ("player", "p2", 800),
        ("trader", "tr1", 20000),
        ("trader", "tr2", 600),
        ("dockyard", "d1", 10000),
        ("lighterage", "lg1", 0),
    ]
    for t, e, init in accounts:
        rec.register(t, e, init)
    keys: list[tuple[str, str]] = [(t, e) for t, e, _ in accounts] + [MARS]
    triples = _valid_triples(keys)
    round_index = 0
    for i in range(LEDGER_RANDOM_TX_COUNT):
        if i % 7 == 0:
            round_index += 1
        batch_size = rng.choice([1, 1, 1, 2, 3])
        specs = []
        for _ in range(batch_size):
            cat, a, b = rng.choice(triples)
            amount = rng.choice([1, 7, 100, 333, 2500, 9999])
            nature = rng.choice(["active", "passive"])
            specs.append(spec_dict(cat, a, b, amount, nature, f"tx{i}"))
        # 偶爾夾雜非法流向或零額，驗證原子回滾。
        if i % 23 == 5:
            specs.append(spec_dict("resident_payment", ("city", "c1"), ("city", "c2"), 10, "passive"))
        if i % 31 == 9:
            specs.append(spec_dict("wage", ("city", "c1"), MARS, 0, "passive"))
        rec.transfer_atomic(round_index, specs)
        if i % LEDGER_ARCHIVE_EVERY == LEDGER_ARCHIVE_EVERY - 1:
            total_now = rec.ledger.total_entry_count
            archived_now = rec.ledger.archived_entry_count
            rec.verify(None, True)
            rec.assert_conservation(None)
            rec.entries_since(archived_now)
            if (i // LEDGER_ARCHIVE_EVERY) % 2 == 0:
                mid = archived_now + (total_now - archived_now) // 2
                rec.archive(mid, None)
            else:
                rec.archive(None, round_index - 3)
            rec.snapshot()
            rec.verify(None, True)
            rec.verify(round_index, False)
            rec.verify(round_index - 4, False)
            rec.verify(round_index - 4, True)
            rec.assert_conservation(round_index - 4)
            rec.entries_since(0)
            rec.entries_since(rec.ledger.archived_entry_count)
            rec.entries_since(rec.ledger.total_entry_count)
            rec.entries_since(rec.ledger.total_entry_count + 1)
            rec.entries_since(-1)
            rec.all_entries()
            rec.transfer_atomic(round_index - 4, [spec_dict("wage", ("city", "c1"), MARS, 1, "passive")])
            rec.archive(0, None)
            rec.archive(rec.ledger.total_entry_count + 9, None)
            rec.archive(None, -2)
    rec.verify(None, True)
    rec.archive(None, round_index)
    rec.snapshot()
    rec.verify(None, True)
    rec.verify(None, False)
    rec.assert_conservation(None)
    rec.entries_since(rec.ledger.total_entry_count)
    return rec.finish()


def ledger_empty_edges() -> dict[str, Any]:
    rec = LedgerRecorder("empty_edges", MONEY_SCALE_DEFAULT, False)
    rec.snapshot()
    rec.archive(None, None)
    rec.archive(0, 0)
    rec.entries_since(0)
    rec.entries_since(1)
    rec.all_entries()
    rec.verify(None, True)
    rec.verify(0, True)
    rec.assert_conservation(None)
    rec.assert_conservation(0)
    rec.register("player", "p1", 10)
    rec.transfer_atomic(0, [spec_dict("rent", MARS, ("player", "p1"), 10, "passive")])
    rec.archive(None, 0)
    rec.assert_conservation(0)
    rec.verify(0, False)
    rec.transfer_atomic(0, [spec_dict("rent", MARS, ("player", "p1"), 10, "passive")])
    rec.transfer_atomic(1, [spec_dict("rent", MARS, ("player", "p1"), 10, "passive")])
    rec.snapshot()
    return rec.finish()


def build_ledger() -> dict[str, Any]:
    scenarios = [
        ledger_flow_matrix(),
        *ledger_active_gates(),
        ledger_atomic_rollback(),
        ledger_archive_and_random(False),
        ledger_archive_and_random(True),
        ledger_empty_edges(),
    ]
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "account_types": ALL_TYPES,
        "categories": ALL_CATEGORIES,
        "scenarios": scenarios,
    }


# ====================================================================== Pricing

def _decimal(text: str | None) -> Fraction | None:
    return None if text is None else Fraction(text)


def load_pricing_inputs() -> tuple[dict[str, Any], list[dict[str, Any]]]:
    rules = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))["pricing"]
    goods = json.loads((DATA_DIR / "goods.json").read_text(encoding="utf-8"))["goods"]
    return rules, goods


def profile_for(good: dict[str, Any], rules: dict[str, Any]) -> GoodPriceProfile:
    def req(key: str) -> Fraction:
        value = _decimal(rules[key])
        assert value is not None
        return value

    base = _decimal(good["base_price"])
    elasticity = _decimal(good["elasticity"])
    assert base is not None and elasticity is not None
    return GoodPriceProfile.from_base_ratios(
        base_price=base,
        floor_ratio_of_base=req("default_floor_ratio_of_base"),
        ceiling_ratio_of_base=req("default_ceiling_ratio_of_base"),
        elasticity=elasticity,
        band0_width_days=req("band0_width_days"),
        band1_width_days=req("band1_width_days"),
        band2_base_width_days=req("band2_base_width_days"),
        specialty_band2_multiplier=req("specialty_band2_multiplier"),
        band2_half_swing_ratio=req("band2_half_swing_ratio"),
        band1_swing_ratio=req("band1_swing_ratio"),
        price_floor_override=_decimal(good["price_floor_override"]),
        price_ceiling_override=_decimal(good["price_ceiling_override"]),
    )


# 每日消耗量／參考規模測試值（分數；涵蓋 1 raw、常態、12 年級 10^10 raw 與奇怪分母）。
CONSUMPTION_CASES: list[Fraction] = [
    Fraction(0),
    Fraction(1, QTY_SCALE_DEFAULT),
    Fraction(7, QTY_SCALE_DEFAULT),
    Fraction(1),
    Fraction(13, 37),
    Fraction(12345, QTY_SCALE_DEFAULT),
    Fraction(10**7),
    Fraction(10**6 * 7, 20),
    Fraction(10**7 * 13, 37) + Fraction(1, 3) * Fraction(1, QTY_SCALE_DEFAULT),
]
# 庫存相對可支撐天數取樣（含各燈號邊界附近）。
STOCK_DAY_SAMPLES: list[int] = [0, 1, 3, 4, 10, 11, 25, 31, 36, 60, 200]


def _stock_points(rng: random.Random, cons: Fraction) -> list[int]:
    pts = {0, 1, 10**10 if cons >= 1 else 10**6}
    attempts = 0
    while len(pts) < PRICING_STOCK_POINTS_PER_CASE + 2 and attempts < STOCK_POINT_MAX_ATTEMPTS:
        attempts += 1
        days = rng.choice(STOCK_DAY_SAMPLES)
        raw = int(days * cons * QTY_SCALE_DEFAULT) + rng.choice([-1, 0, 0, 1])
        pts.add(max(raw, 0))
    return sorted(pts)


def build_pricing() -> dict[str, Any]:
    rng = random.Random(RNG_SEED_PRICING)
    rules, goods = load_pricing_inputs()
    profiles = {g["good_id"]: profile_for(g, rules) for g in goods}
    model = FiveBandPriceModel(profiles)
    good_ids = [g["good_id"] for g in goods]

    knots: dict[str, Any] = {}
    for gid in good_ids:
        knots[gid] = {
            str(int(spec)): [[fr(x), fr(y)] for x, y in model.clamped_days_knots(gid, is_specialty=spec)]
            for spec in (False, True)
        }

    queries: list[list[Any]] = []
    trades: list[list[Any]] = []
    triples: list[list[Any]] = []
    for gi, gid in enumerate(good_ids):
        for spec in (False, True):
            for ci, cons in enumerate(CONSUMPTION_CASES):
                for raw in _stock_points(rng, cons):
                    q = Quantity._from_trusted_raw(raw, QTY_SCALE_DEFAULT)
                    price = model.price_at(gid, q, cons, is_specialty=spec)
                    band = int(model.band_at(gid, q, cons, is_specialty=spec))
                    queries.append(
                        [
                            gi,
                            int(spec),
                            ci,
                            raw,
                            band,
                            *frs(price),
                            Money.from_fraction(price, MONEY_SCALE_DEFAULT, rounding=MoneyRounding.CITY_PAYS).raw,
                            Money.from_fraction(price, MONEY_SCALE_DEFAULT, rounding=MoneyRounding.CITY_RECEIVES).raw,
                        ]
                    )
                pts = _stock_points(rng, cons)
                pairs: list[tuple[int, int]] = [(0, pts[-1]), (pts[-1], 0), (pts[1], pts[1])]
                while len(pairs) < PRICING_TRADE_PAIRS_PER_CASE + 3:
                    pairs.append((rng.choice(pts), rng.choice(pts)))
                for before, after in pairs:
                    qb = Quantity._from_trusted_raw(before, QTY_SCALE_DEFAULT)
                    qa = Quantity._from_trusted_raw(after, QTY_SCALE_DEFAULT)
                    val = model.trade_value(gid, qb, qa, cons, is_specialty=spec)
                    trades.append(
                        [
                            gi,
                            int(spec),
                            ci,
                            before,
                            after,
                            *frs(val),
                            Money.from_fraction(val, MONEY_SCALE_DEFAULT, rounding=MoneyRounding.CITY_PAYS).raw,
                            Money.from_fraction(val, MONEY_SCALE_DEFAULT, rounding=MoneyRounding.CITY_RECEIVES).raw,
                        ]
                    )
                for _ in range(PRICING_TRIPLES_PER_CASE):
                    a, b, c = sorted(rng.choice(pts) for _ in range(3))
                    triples.append([gi, int(spec), ci, a, b, c])

    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "qty_scale": QTY_SCALE_DEFAULT,
        "money_scale": MONEY_SCALE_DEFAULT,
        "good_ids": good_ids,
        "consumption_cases": [frs(c) for c in CONSUMPTION_CASES],
        "knots": knots,
        "queries": queries,
        "trades": trades,
        "additivity_triples": triples,
        "profile_errors": _profile_error_cases(),
        "consumption": _consumption_cases(),
        "reference_rate": _reference_cases(),
    }


def _profile_error_cases() -> list[dict[str, Any]]:
    """價格曲線參數不合法時 Python 回報 ValueError；以文字十進位傳入。"""
    base = {
        "base_price": "10", "price_floor": "2", "price_ceiling": "25", "elasticity": "0.45",
        "band0_width_days": "3", "band1_width_days": "7", "band2_base_width_days": "10",
        "specialty_band2_multiplier": "2", "band2_half_swing_ratio": "0.05", "band1_swing_ratio": "0.45",
    }
    mutations: dict[str, str] = {
        "base_price": "0",
        "price_floor": "10",
        "price_ceiling": "10",
        "elasticity": "0",
        "band0_width_days": "0",
        "band1_width_days": "-1",
        "band2_base_width_days": "0",
        "specialty_band2_multiplier": "0.5",
        "band2_half_swing_ratio": "-0.01",
        "band1_swing_ratio": "0",
    }
    cases: list[dict[str, Any]] = [{"fields": dict(base), "result": "ok"}]
    for key, val in mutations.items():
        fields = dict(base)
        fields[key] = val
        try:
            GoodPriceProfile(**{k: Fraction(v) for k, v in fields.items()})
            result = "ok"
        except ValueError:
            result = "ValueError"
        cases.append({"fields": fields, "result": result})
    return cases


def _qty_pairs(rng: random.Random, goods: list[str]) -> list[list[Any]]:
    return [[g, rng.choice([0, 1, 250, 1000, 7777, 123456, 10**7])] for g in rng.sample(goods, rng.randint(1, 4))]


def _consumption_cases() -> list[dict[str, Any]]:
    rng = random.Random(RNG_SEED_PRICING + 1)
    goods = ["rice", "salt", "tea", "flour", "iron", "cloth"]
    cases: list[dict[str, Any]] = []
    weights = [Fraction(0), Fraction(1, 4), Fraction(1, 3), Fraction(1)]
    for idx in range(40):
        resident = {g: q for g, q in _qty_pairs(rng, goods)}
        workshops: list[dict[str, Any]] = []
        for w in range(rng.randint(0, 6)):
            max_w = rng.choice([1, 5, 12, 20, 37])
            active = rng.choice([0, 0, 1, max_w // 2, max_w])
            workshops.append(
                {
                    "workshop_id": f"w{idx}_{w}",
                    "is_city_owned": rng.random() < 0.75,
                    "is_mothballed": rng.random() < 0.25,
                    "active_workers": min(active, max_w),
                    "max_workers": max_w,
                    "full_input_demands": _qty_pairs(rng, goods),
                }
            )
        weight = rng.choice(weights)
        cases.append(_run_consumption(resident, workshops, weight))
    # 手工邊界：全玩家工坊、全空工坊、權重 0、負權重、負需求、非法規格。
    cases.append(_run_consumption({"rice": 5000}, [], Fraction(1, 4)))
    cases.append(_run_consumption({}, [], Fraction(1, 4)))
    cases.append(_run_consumption({"rice": 1}, [], Fraction(-1, 4)))
    cases.append(_run_consumption({"rice": -1}, [], Fraction(1, 4)))
    cases.append(
        _run_consumption(
            {},
            [
                {"workshop_id": "neg", "is_city_owned": True, "is_mothballed": False, "active_workers": 2,
                 "max_workers": 4, "full_input_demands": [["rice", -5]]},
            ],
            Fraction(1, 4),
        )
    )
    cases.append(
        _run_consumption(
            {},
            [
                {"workshop_id": "bad", "is_city_owned": True, "is_mothballed": False, "active_workers": 9,
                 "max_workers": 4, "full_input_demands": []},
            ],
            Fraction(1, 4),
        )
    )
    cases.append(
        _run_consumption(
            {"rice": 1000},
            [
                {"workshop_id": "p1", "is_city_owned": False, "is_mothballed": False, "active_workers": 4,
                 "max_workers": 4, "full_input_demands": [["rice", 9999]]},
                {"workshop_id": "c1", "is_city_owned": True, "is_mothballed": True, "active_workers": 3,
                 "max_workers": 4, "full_input_demands": [["rice", 400]]},
                {"workshop_id": "c2", "is_city_owned": True, "is_mothballed": False, "active_workers": 0,
                 "max_workers": 8, "full_input_demands": [["rice", 800], ["salt", 80]]},
                {"workshop_id": "c3", "is_city_owned": True, "is_mothballed": False, "active_workers": 3,
                 "max_workers": 8, "full_input_demands": [["rice", 800]]},
            ],
            Fraction(1, 4),
        )
    )
    return cases


def _run_consumption(resident: dict[str, int], workshops: list[dict[str, Any]], weight: Fraction) -> dict[str, Any]:
    case: dict[str, Any] = {
        "resident": resident,
        "workshops": workshops,
        "inactive_weight": fr(weight),
    }
    try:
        specs = [
            WorkshopDemandSpec(
                workshop_id=w["workshop_id"],
                is_city_owned=w["is_city_owned"],
                is_mothballed=w["is_mothballed"],
                active_workers=w["active_workers"],
                max_workers=w["max_workers"],
                full_input_demands=tuple(
                    (g, Quantity._from_trusted_raw(q, QTY_SCALE_DEFAULT)) for g, q in w["full_input_demands"]
                ),
            )
            for w in workshops
        ]
        snap = compute_city_daily_consumption(
            resident_entitled_demands={g: Quantity._from_trusted_raw(q, QTY_SCALE_DEFAULT) for g, q in resident.items()},
            workshops=specs,
            inactive_city_workshop_weight=weight,
        )
        case["result"] = {"ok": True, "snapshot": {g: fr(v) for g, v in snap.as_dict().items()}}
    except Exception as exc:  # noqa: BLE001
        case["result"] = {"error": err_name(exc)}
    return case


def _reference_cases() -> list[dict[str, Any]]:
    rng = random.Random(RNG_SEED_PRICING + 2)
    goods = ["rice", "salt", "tea", "flour", "iron", "cloth"]
    cases: list[dict[str, Any]] = []
    local_weights = [Fraction(0), Fraction(1, 2), Fraction(1)]
    inactive_weights = [Fraction(0), Fraction(1, 4)]
    min_ratios = [Fraction(0), Fraction(1, 2), Fraction(1)]
    for idx in range(50):
        cons = {g: Fraction(rng.choice([0, 1, 5, 40, 1000]), rng.choice([1, 3, 7, 1000])) for g in rng.sample(goods, rng.randint(0, 4))}
        workshops: list[dict[str, Any]] = []
        for w in range(rng.randint(0, 6)):
            max_w = rng.choice([1, 5, 12, 20, 37])
            workshops.append(
                {
                    "workshop_id": f"r{idx}_{w}",
                    "is_city_owned": rng.random() < 0.75,
                    "is_mothballed": rng.random() < 0.2,
                    "active_workers": rng.choice([0, 1, max_w // 3, max_w // 2, max_w]),
                    "max_workers": max_w,
                    "output_good_id": rng.choice(goods),
                    "full_output_qty_raw": rng.choice([0, 500, 1000, 12000, 777777]),
                }
            )
        extra = {g: Fraction(rng.choice([0, 3, 50]), rng.choice([1, 2])) for g in rng.sample(goods, rng.randint(0, 2))}
        cases.append(
            _run_reference(
                cons, workshops, rng.choice(local_weights), extra,
                rng.choice(inactive_weights), rng.choice(min_ratios),
            )
        )
    cases.append(_run_reference({}, [], Fraction(1, 2), {}, Fraction(1, 4), Fraction(1, 2)))
    cases.append(_run_reference({}, [], Fraction(-1, 2), {}, Fraction(1, 4), Fraction(1, 2)))
    cases.append(_run_reference({}, [], Fraction(1, 2), {}, Fraction(-1, 4), Fraction(1, 2)))
    cases.append(_run_reference({}, [], Fraction(1, 2), {}, Fraction(1, 4), Fraction(3, 2)))
    cases.append(_run_reference({}, [], Fraction(1, 2), {}, Fraction(1, 4), Fraction(-1, 2)))
    cases.append(_run_reference({}, [], Fraction(1, 2), {"rice": Fraction(-1)}, Fraction(1, 4), Fraction(1, 2)))
    cases.append(
        _run_reference(
            {"rice": Fraction(1)},
            [
                {"workshop_id": "a", "is_city_owned": True, "is_mothballed": False, "active_workers": 1,
                 "max_workers": 10, "output_good_id": "rice", "full_output_qty_raw": 100000},
                {"workshop_id": "b", "is_city_owned": True, "is_mothballed": True, "active_workers": 5,
                 "max_workers": 10, "output_good_id": "rice", "full_output_qty_raw": 100000},
                {"workshop_id": "c", "is_city_owned": False, "is_mothballed": False, "active_workers": 10,
                 "max_workers": 10, "output_good_id": "rice", "full_output_qty_raw": 999999},
                {"workshop_id": "d", "is_city_owned": True, "is_mothballed": False, "active_workers": 8,
                 "max_workers": 10, "output_good_id": "salt", "full_output_qty_raw": 40000},
            ],
            Fraction(1, 2), {"tea": Fraction(2)}, Fraction(1, 4), Fraction(1, 2),
        )
    )
    return cases


def _run_reference(
    cons: dict[str, Fraction],
    workshops: list[dict[str, Any]],
    local_weight: Fraction,
    extra: dict[str, Fraction],
    inactive_weight: Fraction,
    min_ratio: Fraction,
) -> dict[str, Any]:
    case: dict[str, Any] = {
        "consumption": {g: fr(v) for g, v in cons.items()},
        "workshops": workshops,
        "local_weight": fr(local_weight),
        "extra": {g: fr(v) for g, v in extra.items()},
        "inactive_weight": fr(inactive_weight),
        "min_ratio": fr(min_ratio),
    }
    try:
        specs = [
            WorkshopProductionCapacitySpec(
                workshop_id=w["workshop_id"],
                is_city_owned=w["is_city_owned"],
                is_mothballed=w["is_mothballed"],
                active_workers=w["active_workers"],
                max_workers=w["max_workers"],
                output_good_id=w["output_good_id"],
                full_output_qty=Quantity._from_trusted_raw(w["full_output_qty_raw"], QTY_SCALE_DEFAULT),
            )
            for w in workshops
        ]
        from silver_sim.pricing import DailyConsumptionSnapshot

        snap = compute_city_pricing_reference_rate(
            daily_consumption=DailyConsumptionSnapshot.from_mapping(dict(cons)),
            workshops=specs,
            local_production_reference_weight=local_weight,
            extra_reference_rates=extra,
            inactive_city_workshop_production_weight=inactive_weight,
            active_city_workshop_min_reference_ratio=min_ratio,
        )
        case["result"] = {"ok": True, "snapshot": {g: fr(v) for g, v in snap.as_dict().items()}}
    except Exception as exc:  # noqa: BLE001
        case["result"] = {"error": err_name(exc)}
    return case


# ====================================================================== Warehouse

# 黃金檔以 -1 代表 Python 的 None（沿用業務總成本）。
ACCT_NONE_SENTINEL = -1


def _none_if_sentinel(value: int) -> int | None:
    return None if value == ACCT_NONE_SENTINEL else value


class WarehouseRecorder:
    def __init__(self, qty_scale: int, money_scale: int) -> None:
        self.qs = qty_scale
        self.ms = money_scale
        self.registry = WarehouseRegistry(qty_scale=qty_scale, money_scale=money_scale)
        self.ops: list[dict[str, Any]] = []

    def _qty(self, raw: int) -> Quantity:
        return Quantity._from_trusted_raw(raw, self.qs)

    def _money(self, raw: int) -> Money:
        return Money._from_trusted_raw(raw, self.ms)

    def _wh(self, key: list[Any]) -> Warehouse:
        return self.registry.get_warehouse(WarehouseId(WarehouseOwnerType(key[0]), key[1], key[2]))

    def create(self, key: list[Any]) -> None:
        res: dict[str, Any]
        try:
            self.registry.create_warehouse(WarehouseId(WarehouseOwnerType(key[0]), key[1], key[2]))
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "create", "wh": key, "result": res})

    def get(self, key: list[Any]) -> None:
        res: dict[str, Any]
        try:
            self._wh(key)
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "get", "wh": key, "result": res})

    def list_ids(self) -> None:
        ids = self.registry.list_warehouse_ids()
        self.ops.append({"op": "list_ids", "result": [[i.owner_type.value, i.city_id, i.owner_id] for i in ids]})

    def run(self, key: list[Any], op: dict[str, Any]) -> None:
        wh = self._wh(key)
        entry = dict(op)
        entry["wh"] = key
        res: dict[str, Any]
        good = op.get("good", "")
        try:
            ret: Any = None
            kind = op["op"]
            if kind == "cold_start":
                wh.initialize_cold_start(good, self._qty(op["qty_raw"]), self._money(op["base_price_raw"]))
            elif kind == "deposit_unit_money":
                wh.deposit(good, self._qty(op["qty_raw"]), self._money(op["unit_raw"]))
            elif kind == "deposit_unit_frac":
                wh.deposit(good, self._qty(op["qty_raw"]), Fraction(op["unit_num"], op["unit_den"]))
            elif kind == "deposit_total":
                wh.deposit_with_total_cost(
                    good, self._qty(op["qty_raw"]), self._money(op["total_cost_raw"]),
                    accounting_cost_raw=_none_if_sentinel(op["acct_raw"]),
                )
            elif kind == "deposit_production":
                wh.deposit_production(
                    good,
                    self._qty(op["output_qty_raw"]),
                    material_cost=Fraction(op["mat_num"], op["mat_den"]),
                    wages_paid=self._money(op["wages_raw"]),
                    accounting_material_cost_raw=_none_if_sentinel(op["acct_mat_raw"]),
                )
            elif kind == "withdraw":
                cost, acct = wh.withdraw_with_accounting(good, self._qty(op["qty_raw"]))
                ret = [cost.raw, acct]
            elif kind == "commit":
                wh.commit_slot_raw_state(
                    good,
                    qty_raw=op["qty_raw"],
                    total_cost_raw=op["total_cost_raw"],
                    accounting_cost_raw=op["acct_raw"],
                )
            elif kind == "export":
                ret = list(wh.export_slot_raw_state(good))
            else:
                raise AssertionError(kind)
            res = {"ok": True, "ret": ret}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        res["slot"] = list(wh.export_slot_raw_state(good)) if good else None
        res["avg"] = fr(wh.avg_unit_cost_of(good)) if good else None
        entry["result"] = res
        self.ops.append(entry)

    def summary(self, key: list[Any]) -> None:
        wh = self._wh(key)
        self.ops.append(
            {
                "op": "summary",
                "wh": key,
                "result": {
                    "goods": list(wh.list_goods()),
                    "acct_total": wh.total_accounting_inventory_value_raw(),
                    "slots": {g: list(wh.export_slot_raw_state(g)) for g in wh.list_goods()},
                },
            }
        )


def build_warehouse() -> dict[str, Any]:
    rng = random.Random(RNG_SEED_WAREHOUSE)
    rec = WarehouseRecorder(QTY_SCALE_DEFAULT, MONEY_SCALE_DEFAULT)
    city = ["city", "city_a", "city_a"]
    p1 = ["player", "city_a", "player_1"]
    p2 = ["player", "city_b", "player_2"]
    for key in (p2, city, p1):
        rec.create(key)
    rec.create(city)
    rec.get(["player", "city_a", "ghost"])
    rec.list_ids()
    keys = [city, p1, p2]
    SAME = ACCT_NONE_SENTINEL  # 對應 Python 的 None（沿用業務總成本）
    # 手工情境：冷啟動、含稅買入（會計桶不含稅）、工坊部分減產（會計桶不含工資）、停產。
    rec.run(city, {"op": "cold_start", "good": "rice", "qty_raw": 10000, "base_price_raw": 500})
    rec.run(city, {"op": "cold_start", "good": "rice", "qty_raw": 10000, "base_price_raw": 500})
    rec.run(city, {"op": "cold_start", "good": "tea", "qty_raw": 0, "base_price_raw": 500})
    rec.run(p1, {"op": "deposit_total", "good": "rice", "qty_raw": 10000, "total_cost_raw": 10200, "acct_raw": 10000})
    rec.run(p1, {"op": "deposit_production", "good": "flour", "output_qty_raw": 2000, "mat_num": 30, "mat_den": 1,
                 "wages_raw": 2000, "acct_mat_raw": SAME})
    rec.run(p1, {"op": "deposit_production", "good": "flour", "output_qty_raw": 0, "mat_num": 0, "mat_den": 1,
                 "wages_raw": 2000, "acct_mat_raw": SAME})
    rec.run(p1, {"op": "deposit_production", "good": "flour", "output_qty_raw": 1000, "mat_num": 7, "mat_den": 3,
                 "wages_raw": 999, "acct_mat_raw": 123})
    rec.run(p1, {"op": "deposit_production", "good": "flour", "output_qty_raw": -1, "mat_num": 1, "mat_den": 1,
                 "wages_raw": 1, "acct_mat_raw": SAME})
    rec.run(p1, {"op": "deposit_production", "good": "flour", "output_qty_raw": 1, "mat_num": 1, "mat_den": 1,
                 "wages_raw": 1, "acct_mat_raw": -5})
    rec.summary(p1)
    # 連續部分出庫（floor 捨入）到歸零。
    rec.run(p2, {"op": "deposit_total", "good": "salt", "qty_raw": 3, "total_cost_raw": 100, "acct_raw": 100})
    for _ in range(3):
        rec.run(p2, {"op": "withdraw", "good": "salt", "qty_raw": 1})
    rec.run(p2, {"op": "withdraw", "good": "salt", "qty_raw": 1})
    rec.run(p2, {"op": "withdraw", "good": "salt", "qty_raw": 0})
    rec.run(p2, {"op": "withdraw", "good": "salt", "qty_raw": -3})
    rec.run(p2, {"op": "withdraw", "good": "ghost", "qty_raw": 1})
    rec.run(p2, {"op": "deposit_unit_money", "good": "salt", "qty_raw": 777, "unit_raw": 1234})
    rec.run(p2, {"op": "deposit_unit_frac", "good": "salt", "qty_raw": 777, "unit_num": 10**12 + 7, "unit_den": 3})
    rec.run(p2, {"op": "deposit_unit_frac", "good": "salt", "qty_raw": 777, "unit_num": -1, "unit_den": 3})
    rec.run(p2, {"op": "deposit_unit_money", "good": "salt", "qty_raw": 0, "unit_raw": 5})
    rec.run(p2, {"op": "deposit_unit_money", "good": "salt", "qty_raw": 5, "unit_raw": -5})
    # 批次槽位往返。
    rec.run(p2, {"op": "export", "good": "salt"})
    rec.run(p2, {"op": "commit", "good": "salt", "qty_raw": 100, "total_cost_raw": 555, "acct_raw": 444})
    rec.run(p2, {"op": "export", "good": "salt"})
    rec.run(p2, {"op": "commit", "good": "salt", "qty_raw": 0, "total_cost_raw": 1, "acct_raw": 0})
    rec.run(p2, {"op": "commit", "good": "salt", "qty_raw": 0, "total_cost_raw": 0, "acct_raw": 1})
    rec.run(p2, {"op": "commit", "good": "salt", "qty_raw": -1, "total_cost_raw": 0, "acct_raw": 0})
    rec.run(p2, {"op": "commit", "good": "salt", "qty_raw": 0, "total_cost_raw": 0, "acct_raw": 0})
    rec.run(p2, {"op": "export", "good": "salt"})
    rec.summary(p2)
    # 隨機情境。
    goods = ["rice", "salt", "tea"]
    for _ in range(WAREHOUSE_RANDOM_OP_COUNT):
        key = rng.choice(keys)
        good = rng.choice(goods)
        kind = rng.choice(
            ["deposit_total", "deposit_total", "deposit_production", "withdraw", "withdraw",
             "deposit_unit_money", "deposit_unit_frac", "commit", "export", "cold_start"]
        )
        if kind == "deposit_total":
            tot = rng.choice([0, 1, 99, 1000, 123457, 10**9])
            rec.run(key, {"op": kind, "good": good, "qty_raw": rng.choice([1, 3, 7, 1000, 99991]),
                          "total_cost_raw": tot, "acct_raw": rng.choice([SAME, SAME, 0, tot // 2, tot])})
        elif kind == "deposit_production":
            rec.run(key, {"op": kind, "good": good, "output_qty_raw": rng.choice([0, 1, 250, 4000]),
                          "mat_num": rng.choice([0, 1, 30, 12345]), "mat_den": rng.choice([1, 3, 7, 100]),
                          "wages_raw": rng.choice([0, 1, 500, 99999]),
                          "acct_mat_raw": rng.choice([SAME, SAME, 0, 777])})
        elif kind == "withdraw":
            cur = rec.registry.get_warehouse(WarehouseId(WarehouseOwnerType(key[0]), key[1], key[2])).quantity_of(good).raw
            amount = rng.choice([1, 2, 7, max(cur // 3, 0), max(cur - 1, 0), cur, cur + 1])
            rec.run(key, {"op": kind, "good": good, "qty_raw": amount})
        elif kind == "deposit_unit_money":
            rec.run(key, {"op": kind, "good": good, "qty_raw": rng.choice([1, 333, 5000]),
                          "unit_raw": rng.choice([0, 1, 499, 100000])})
        elif kind == "deposit_unit_frac":
            rec.run(key, {"op": kind, "good": good, "qty_raw": rng.choice([1, 333, 5000]),
                          "unit_num": rng.choice([0, 1, 17, 10**10]), "unit_den": rng.choice([1, 3, 7, 1000])})
        elif kind == "commit":
            q = rng.choice([0, 0, 5, 1000])
            rec.run(key, {"op": kind, "good": good, "qty_raw": q,
                          "total_cost_raw": 0 if q == 0 else rng.choice([0, 17, 9999]),
                          "acct_raw": 0 if q == 0 else rng.choice([0, 13, 9000])})
        elif kind == "cold_start":
            rec.run(key, {"op": kind, "good": good, "qty_raw": rng.choice([0, 1000, 77]),
                          "base_price_raw": rng.choice([0, 500, 12345])})
        else:
            rec.run(key, {"op": "export", "good": good})
    for key in keys:
        rec.summary(key)
    rec.list_ids()
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "qty_scale": QTY_SCALE_DEFAULT,
        "money_scale": MONEY_SCALE_DEFAULT,
        "ops": rec.ops,
    }


# ====================================================================== 對外

def build_all() -> dict[str, dict[str, Any]]:
    return {
        "m2_ledger.json": build_ledger(),
        "m2_pricing.json": build_pricing(),
        "m2_warehouse.json": build_warehouse(),
    }


# 以下僅為讓 mypy 認得 InsufficientStockError 被使用（錯誤名稱表以類別名比對）。
_ = InsufficientStockError
