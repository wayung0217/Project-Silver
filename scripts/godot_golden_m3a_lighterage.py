"""Godot 移植專項 M3A 黃金檔產生器：港口水深分級與淺港駁船轉運（以 Python 凍結核心為 Oracle）。

產出 godot/tests/golden/m3a_lighterage.json（緊湊 JSON；零浮點，分數一律 [分子, 分母] 整數對）：
- config_cases     HarborLighterageConfig 驗證（含型別錯誤、比例總和、負值）
- port_spec_cases  PortHarborSpec 驗證（含帳戶類型、水深、比例）
- fee_cases        compute_lighterage_fee（真實船型倉容、分數倉容、各費率、捨入）
- split_cases      compute_lighterage_revenue_splits（捨入餘數歸屬、同帳戶合併、火星池）
- scenarios        以真實 Fleet／Ledger／HarborLighterageManager 逐步執行，並用假會計引擎錄製
                   record_harbor_lighterage 呼叫；輸入船隊一律寫成「標準化船隊字典」。
"""

from __future__ import annotations

import json
import sys
from dataclasses import replace
from fractions import Fraction
from pathlib import Path
from typing import Any, cast

from silver_sim.accounting import AccountingEngine
from silver_sim.fixed_point import Money
from silver_sim.fleet import Fleet, Ship, ShipTypeSpec
from silver_sim.harbor_lighterage import (
    HarborLighterageConfig,
    HarborLighterageManager,
    HarborLighterageTelemetry,
    LighterageReceipt,
    PortHarborSpec,
    compute_lighterage_fee,
    compute_lighterage_revenue_splits,
)
from silver_sim.ledger import AccountId, AccountType, Ledger
from silver_sim.world_data import load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"
OUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m3a_lighterage.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
# 金錢精度（用途：Money.scale；單位：raw/主單位；來源：data/economy_rules.json precision，待與資料檔對照）。
MONEY_SCALE_DEFAULT = 100
# 另一組金錢精度（用途：驗證費用捨入隨精度變動；單位：raw/主單位；來源：本檔自訂測試值）。
MONEY_SCALE_ALT = 1000
# 貨物精度（用途：建構 Fleet；單位：raw/單位；來源：本檔自訂測試值，與本模組結算無關）。
QTY_SCALE_TEST = 1000
# 測試用散商期初現金（用途：付款方餘額；單位：raw；來源：本檔自訂測試值）。
TRADER_INITIAL_RAW = 10_000_000
# 測試用起始港（用途：Fleet 建構必填；來源：本檔自訂測試值）。
FLEET_START_PORT = "test_port"

ERROR_NAMES = {
    "InvalidMoneyFlowError",
    "InsufficientFundsError",
    "ConservationViolationError",
    "StaleLedgerCursorError",
    "ValueError",
    "KeyError",
    "TypeError",
    "ZeroDivisionError",
}

LIGHTERAGE_WORLD = ("lighterage", "world_lighterage")
MARS = ("mars_pool", "MARS_POOL")


def fr(x: Fraction) -> list[int]:
    return [x.numerator, x.denominator]


def err_name(exc: BaseException) -> str:
    name = type(exc).__name__
    if name not in ERROR_NAMES:
        raise AssertionError(f"未預期的例外類別 {name}: {exc}")
    return name


def acct(a: Any) -> AccountId:
    return AccountId(AccountType(a[0]), a[1])


def acct_row(a: AccountId) -> list[str]:
    return [a.account_type.value, a.entity_id]


def frac_in(v: Any) -> Any:
    """[分子, 分母] -> Fraction；其他形狀原樣傳入（讓 Python 自行拋 TypeError）。"""
    if isinstance(v, list) and len(v) == 2:
        return Fraction(v[0], v[1])
    return v


def build_config(d: dict[str, Any]) -> HarborLighterageConfig:
    return HarborLighterageConfig(
        enabled=d["enabled"],
        extra_stay_ticks=d["extra_stay_ticks"],
        fee_per_deep_cargo_capacity=frac_in(d["fee_per_deep_cargo_capacity"]),
        default_lighterage_revenue_share=frac_in(d["default_lighterage_revenue_share"]),
        default_city_revenue_share=frac_in(d["default_city_revenue_share"]),
        default_gov_revenue_share=frac_in(d["default_gov_revenue_share"]),
        default_mars_revenue_share=frac_in(d["default_mars_revenue_share"]),
    )


def build_spec(d: dict[str, Any]) -> PortHarborSpec:
    return PortHarborSpec(
        port_id=d["port_id"],
        harbor_depth=d["harbor_depth"],
        owner_account=acct(d["owner_account"]),
        city_account=acct(d["city_account"]),
        gov_account=acct(d["gov_account"]),
        lighterage_share=frac_in(d["lighterage_share"]),
        city_share=frac_in(d["city_share"]),
        gov_share=frac_in(d["gov_share"]),
        mars_share=frac_in(d["mars_share"]),
    )


def cfg_dict(
    *,
    enabled: Any = True,
    extra: Any = 8,
    fee: Any = (1, 4),
    shares: tuple[Any, Any, Any, Any] = ((1, 1), (0, 1), (0, 1), (0, 1)),
) -> dict[str, Any]:
    def f(v: Any) -> Any:
        return list(v) if isinstance(v, tuple) else v

    return {
        "enabled": enabled,
        "extra_stay_ticks": extra,
        "fee_per_deep_cargo_capacity": f(fee),
        "default_lighterage_revenue_share": f(shares[0]),
        "default_city_revenue_share": f(shares[1]),
        "default_gov_revenue_share": f(shares[2]),
        "default_mars_revenue_share": f(shares[3]),
    }


def spec_dict(
    port_id: str,
    depth: Any = "shallow",
    *,
    owner: Any = LIGHTERAGE_WORLD,
    city: Any = ("city", "c1"),
    gov: Any = ("gov", "g1"),
    shares: tuple[Any, Any, Any, Any] = ((1, 1), (0, 1), (0, 1), (0, 1)),
) -> dict[str, Any]:
    def f(v: Any) -> Any:
        return list(v) if isinstance(v, tuple) else v

    return {
        "port_id": port_id,
        "harbor_depth": depth,
        "owner_account": f(owner),
        "city_account": f(city),
        "gov_account": f(gov),
        "lighterage_share": f(shares[0]),
        "city_share": f(shares[1]),
        "gov_share": f(shares[2]),
        "mars_share": f(shares[3]),
    }


# ====================================================================== 靜態驗證案例

def build_config_cases() -> list[dict[str, Any]]:
    cases: list[tuple[str, dict[str, Any]]] = [
        ("default", cfg_dict()),
        ("disabled", cfg_dict(enabled=False)),
        ("zero_extra_stay", cfg_dict(extra=0)),
        ("zero_fee", cfg_dict(fee=(0, 1))),
        ("fee_one_third", cfg_dict(fee=(1, 3))),
        ("split_quarters", cfg_dict(shares=((1, 4), (1, 4), (1, 4), (1, 4)))),
        ("split_mars_only", cfg_dict(shares=((0, 1), (0, 1), (0, 1), (1, 1)))),
        ("enabled_not_bool", cfg_dict(enabled="yes")),
        ("enabled_int", cfg_dict(enabled=1)),
        ("extra_not_int", cfg_dict(extra="8")),
        ("extra_bool", cfg_dict(extra=True)),
        ("extra_negative", cfg_dict(extra=-1)),
        ("fee_not_fraction", cfg_dict(fee="1/4")),
        ("fee_negative", cfg_dict(fee=(-1, 4))),
        ("share_negative", cfg_dict(shares=((3, 2), (-1, 2), (0, 1), (0, 1)))),
        ("share_above_one", cfg_dict(shares=((3, 2), (0, 1), (0, 1), (0, 1)))),
        ("share_sum_below_one", cfg_dict(shares=((1, 2), (1, 4), (0, 1), (0, 1)))),
        ("share_sum_above_one", cfg_dict(shares=((1, 2), (1, 2), (1, 4), (0, 1)))),
        ("share_not_fraction", cfg_dict(shares=("1", (0, 1), (0, 1), (0, 1)))),
    ]
    out: list[dict[str, Any]] = []
    for name, d in cases:
        res: dict[str, Any]
        try:
            build_config(d)
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        out.append({"name": name, "config": d, "result": res})
    return out


def build_port_spec_cases() -> list[dict[str, Any]]:
    sh = ((1, 4), (1, 4), (1, 4), (1, 4))
    cases: list[tuple[str, dict[str, Any]]] = [
        ("default_shallow", spec_dict("p1")),
        ("deep", spec_dict("p1", "deep")),
        ("owner_city", spec_dict("p1", owner=("city", "c1"), shares=((0, 1), (1, 1), (0, 1), (0, 1)))),
        ("owner_treasury", spec_dict("p1", owner=("city_treasury", "t1"))),
        ("owner_gov", spec_dict("p1", owner=("gov", "g1"))),
        ("owner_player", spec_dict("p1", owner=("player", "pl1"))),
        ("owner_mars", spec_dict("p1", owner=MARS)),
        ("city_is_treasury", spec_dict("p1", city=("city_treasury", "t1"), shares=sh)),
        ("quarters", spec_dict("p1", shares=sh)),
        ("empty_port_id", spec_dict("")),
        ("bad_depth_text", spec_dict("p1", "medium")),
        ("bad_depth_number", spec_dict("p1", 5)),
        ("owner_trader", spec_dict("p1", owner=("trader", "tr1"))),
        ("owner_dockyard", spec_dict("p1", owner=("dockyard", "dk1"))),
        ("owner_lord", spec_dict("p1", owner=("city_lord", "l1"))),
        ("city_is_gov", spec_dict("p1", city=("gov", "g1"))),
        ("gov_is_city", spec_dict("p1", gov=("city", "c1"))),
        ("account_type_unknown", spec_dict("p1", owner=("bank", "b1"))),
        ("account_entity_empty", spec_dict("p1", owner=("lighterage", ""))),
        ("share_negative", spec_dict("p1", shares=((3, 2), (-1, 2), (0, 1), (0, 1)))),
        ("share_above_one", spec_dict("p1", shares=((2, 1), (0, 1), (0, 1), (0, 1)))),
        ("sum_below_one", spec_dict("p1", shares=((1, 2), (1, 4), (0, 1), (0, 1)))),
        ("sum_above_one", spec_dict("p1", shares=((1, 2), (1, 2), (1, 4), (0, 1)))),
        ("share_not_fraction", spec_dict("p1", shares=("1", (0, 1), (0, 1), (0, 1)))),
    ]
    out: list[dict[str, Any]] = []
    for name, d in cases:
        res: dict[str, Any]
        try:
            build_spec(d)
            res = {"ok": True}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        out.append({"name": name, "spec": d, "result": res})
    return out


def build_fee_cases(real_caps: list[Fraction]) -> list[dict[str, Any]]:
    caps = list(real_caps) + [
        Fraction(0, 1),
        Fraction(1, 3),
        Fraction(7, 3),
        Fraction(5, 7),
        Fraction(1, 1),
        Fraction(1, 100),
        Fraction(999_999_937, 3),
        Fraction(12345, 1),
    ]
    rates = [(1, 4), (3, 7), (0, 1), (1, 1), (5, 2)]
    out: list[dict[str, Any]] = []
    for scale in (MONEY_SCALE_DEFAULT, MONEY_SCALE_ALT):
        for rate in rates:
            cfg_d = cfg_dict(fee=rate)
            cfg = build_config(cfg_d)
            for cap in caps:
                fee = compute_lighterage_fee(cap, cfg, money_scale=scale)
                out.append({
                    "cap": fr(cap),
                    "config": cfg_d,
                    "money_scale": scale,
                    "fee_raw": fee.raw,
                })
    return out


def build_split_cases() -> list[dict[str, Any]]:
    specs: list[tuple[str, dict[str, Any]]] = [
        ("all_lighterage", spec_dict("p")),
        ("thirds", spec_dict("p", shares=((1, 3), (1, 3), (1, 3), (0, 1)))),
        ("eighths", spec_dict("p", shares=((1, 2), (1, 4), (1, 8), (1, 8)))),
        ("mars_only", spec_dict("p", shares=((0, 1), (0, 1), (0, 1), (1, 1)))),
        ("city_only", spec_dict("p", shares=((0, 1), (1, 1), (0, 1), (0, 1)))),
        ("gov_mars", spec_dict("p", shares=((0, 1), (0, 1), (2, 3), (1, 3)))),
        (
            "owner_equals_city_merge",
            spec_dict("p", owner=("city", "c1"), shares=((1, 3), (1, 3), (1, 6), (1, 6))),
        ),
        (
            "owner_equals_mars_merge",
            spec_dict("p", owner=MARS, shares=((1, 3), (0, 1), (1, 3), (1, 3))),
        ),
        ("sevenths", spec_dict("p", shares=((2, 7), (2, 7), (2, 7), (1, 7)))),
    ]
    fees = [0, -5, 1, 2, 3, 7, 10, 99, 100, 101, 12_345, 999_999_937]
    out: list[dict[str, Any]] = []
    for name, d in specs:
        spec = build_spec(d)
        for fee_raw in fees:
            splits = compute_lighterage_revenue_splits(
                Money._from_trusted_raw(fee_raw, MONEY_SCALE_DEFAULT), spec
            )
            out.append({
                "name": name,
                "spec": d,
                "fee_raw": fee_raw,
                "splits": [[a.account_type.value, a.entity_id, m.raw] for a, m in splits],
            })
    return out


# ====================================================================== 情境錄製

class FakeAccounting:
    """假會計引擎：逐次錄製 record_harbor_lighterage 的全部參數。"""

    def __init__(self) -> None:
        self.events: list[dict[str, Any]] = []

    def record_harbor_lighterage(
        self,
        *,
        payer_account: AccountId,
        fleet_id: str,
        net_paid_raw: int,
        revenue_transfers: Any,
    ) -> None:
        self.events.append({
            "kind": "record_harbor_lighterage",
            "payer_account": acct_row(payer_account),
            "fleet_id": fleet_id,
            "net_paid_raw": net_paid_raw,
            "revenue_transfers": [
                [a.account_type.value, a.entity_id, m.raw] for a, m in revenue_transfers
            ],
        })


def fleet_dict(fleet: Fleet) -> dict[str, Any]:
    """真實 Fleet -> 標準化船隊字典（只含本模組讀取／契約規定的欄位）。"""
    return {
        "fleet_id": fleet.fleet_id,
        "owner_account": acct_row(fleet.owner_account),
        "ships": [
            {
                "ship_id": s.ship_id,
                "ship_type_id": s.ship_type.ship_type_id,
                "draft_class": s.ship_type.draft_class.value,
                "cargo_capacity": fr(s.ship_type.cargo_capacity),
            }
            for s in fleet.ships
        ],
        "arrived_tick": fleet.arrived_tick,
        "repair_complete_tick": fleet.repair_complete_tick,
        "min_depart_tick_floor": fleet.min_depart_tick_floor,
    }


def make_fleet(
    fleet_id: str,
    owner: tuple[str, str],
    ships: list[tuple[str, ShipTypeSpec]],
    *,
    arrived: int = 0,
    repair: int = 0,
    floor: int = 0,
    money_scale: int = MONEY_SCALE_DEFAULT,
) -> Fleet:
    return Fleet(
        fleet_id=fleet_id,
        owner_account=acct(owner),
        ships=tuple(Ship(ship_id=sid, ship_type=st) for sid, st in ships),
        port_id=FLEET_START_PORT,
        qty_scale=QTY_SCALE_TEST,
        money_scale=money_scale,
        arrived_tick=arrived,
        repair_complete_tick=repair,
        min_depart_tick_floor=floor,
    )


def tel_export(t: HarborLighterageTelemetry) -> dict[str, Any]:
    def accts(d: dict[AccountId, int]) -> list[list[Any]]:
        return [
            [a.account_type.value, a.entity_id, v]
            for a, v in sorted(d.items(), key=lambda kv: (kv[0].account_type.value, kv[0].entity_id))
        ]

    def pairs(d: dict[str, int]) -> list[list[Any]]:
        return [[k, v] for k, v in sorted(d.items())]

    return {
        "lighterage_events": t.lighterage_events,
        "total_fee_paid_raw": t.total_fee_paid_raw,
        "lighterage_wallet_received_raw": t.lighterage_wallet_received_raw,
        "split_received_total_raw": t.split_received_total_raw,
        "fee_by_account_raw": accts(t.fee_by_account_raw),
        "received_by_account_raw": accts(t.received_by_account_raw),
        "fee_by_port_raw": pairs(t.fee_by_port_raw),
        "events_by_port": pairs(t.events_by_port),
        "events_by_ship_type": pairs(t.events_by_ship_type),
        "scheduled_extra_lighterage_ticks": t.scheduled_extra_lighterage_ticks,
        "scheduled_extra_lighterage_ship_ticks": t.scheduled_extra_lighterage_ship_ticks,
    }


def receipt_dict(r: LighterageReceipt) -> dict[str, Any]:
    return {
        "fleet_id": r.fleet_id,
        "port_id": r.port_id,
        "round_index": r.round_index,
        "current_tick": r.current_tick,
        "deep_cargo_capacity": fr(r.deep_cargo_capacity),
        "extra_stay_ticks": r.extra_stay_ticks,
        "new_min_depart_tick_floor": r.new_min_depart_tick_floor,
        "fee_paid_raw": r.fee_paid.raw,
        "fee_paid_scale": r.fee_paid.scale,
        "revenue_transfers": [[a.account_type.value, a.entity_id, m.raw] for a, m in r.revenue_transfers],
    }


class Scenario:
    """對真實 Ledger＋Manager 逐步執行並記錄輸入與輸出。"""

    def __init__(
        self,
        name: str,
        config: dict[str, Any],
        ports: dict[str, dict[str, Any]],
        accounts: list[tuple[str, str, int]],
        money_scale: int = MONEY_SCALE_DEFAULT,
    ) -> None:
        self.name = name
        self.money_scale = money_scale
        self.config = config
        self.ports = ports
        self.accounts = accounts
        self.ledger = Ledger(money_scale)
        for t, e, init in accounts:
            self.ledger.register_account(acct((t, e)), Money._from_trusted_raw(init, money_scale))
        self.manager = HarborLighterageManager(
            config=build_config(config),
            ports={pid: build_spec(d) for pid, d in ports.items()},
            money_scale=money_scale,
        )
        self.engine = FakeAccounting()
        self.ops: list[dict[str, Any]] = []

    def estimate(self, has_deep: bool, cap: Fraction, port_id: str) -> None:
        res: dict[str, Any]
        try:
            ticks, fee = self.manager.estimate_arrival_penalty(
                fleet_has_deep=has_deep, deep_cargo_capacity=cap, port_id=port_id
            )
            res = {"extra_ticks": ticks, "fee_raw": fee.raw}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({
            "op": "estimate", "has_deep": has_deep, "cap": fr(cap), "port_id": port_id, "result": res,
        })

    def apply(
        self,
        fleet: Fleet,
        port_id: str,
        *,
        round_index: int,
        tick: int,
        min_stay: int,
    ) -> None:
        fd = fleet_dict(fleet)
        before_floor = fleet.min_depart_tick_floor
        self.engine.events.clear()
        res: dict[str, Any]
        try:
            receipt = self.manager.apply_arrival_lighterage(
                fleet,
                port_id,
                ledger=self.ledger,
                round_index=round_index,
                current_tick=tick,
                port_min_stay_ticks=min_stay,
                accounting_engine=cast(AccountingEngine, self.engine),
            )
            if receipt is None:
                res = {
                    "applied": False,
                    "receipt": None,
                    "fleet_timing_update": None,
                    "accounting_events": list(self.engine.events),
                }
            else:
                res = {
                    "applied": True,
                    "receipt": receipt_dict(receipt),
                    "fleet_timing_update": {
                        "arrived_tick": fleet.arrived_tick,
                        "repair_complete_tick": fleet.repair_complete_tick,
                        "min_depart_tick_floor": fleet.min_depart_tick_floor,
                        "changed": fleet.min_depart_tick_floor != before_floor,
                    },
                    "accounting_events": list(self.engine.events),
                }
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({
            "op": "apply",
            "fleet": fd,
            "port_id": port_id,
            "round": round_index,
            "tick": tick,
            "min_stay": min_stay,
            "result": res,
            "telemetry": tel_export(self.manager.telemetry),
            "reconciliation_diff_raw": self.manager.telemetry.reconciliation_diff_raw(self.ledger),
        })

    def upgrade(self, port_id: str) -> None:
        res: dict[str, Any]
        try:
            res = {"upgraded": self.manager.upgrade_harbor_to_deep(port_id)}
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "upgrade", "port_id": port_id, "result": res})

    def depth(self, port_id: str) -> None:
        res: dict[str, Any]
        try:
            res = {
                "depth": self.manager.harbor_depth_of(port_id).value,
                "is_shallow": self.manager.is_shallow_port(port_id),
            }
        except Exception as exc:  # noqa: BLE001
            res = {"error": err_name(exc)}
        self.ops.append({"op": "depth", "port_id": port_id, "result": res})

    def shallow_ids(self) -> None:
        self.ops.append({
            "op": "shallow_ids", "result": {"ids": sorted(self.manager.shallow_port_ids)},
        })

    def snapshot(self) -> None:
        led = self.ledger
        led.assert_conservation(None)
        rows = [
            [
                e.entry_id,
                e.round_index,
                e.category.value,
                acct_row(e.from_account),
                acct_row(e.to_account),
                e.amount.raw,
                e.nature.value,
                e.memo,
            ]
            for e in led.entries
        ]
        self.ops.append({
            "op": "snapshot",
            "result": {
                "accounts": [[a.account_type.value, a.entity_id, led.balance_of(a).raw] for a in led.list_accounts()],
                "total_entry_count": led.total_entry_count,
                "entries": rows,
                "reconciliation_diff_raw": self.manager.telemetry.reconciliation_diff_raw(led),
            },
        })

    def finish(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "money_scale": self.money_scale,
            "config": self.config,
            "ports": self.ports,
            "accounts": [list(a) for a in self.accounts],
            "ops": self.ops,
        }


def base_accounts(traders: list[str], extra: list[tuple[str, str, int]] | None = None) -> list[tuple[str, str, int]]:
    out: list[tuple[str, str, int]] = [
        (LIGHTERAGE_WORLD[0], LIGHTERAGE_WORLD[1], 0),
        ("city", "c1", 0),
        ("gov", "g1", 0),
    ]
    out += [("trader", t, TRADER_INITIAL_RAW) for t in traders]
    out += extra or []
    return out


# ====================================================================== 情境

def scenario_real_ports(types: dict[str, ShipTypeSpec], depths: list[tuple[str, str, str, str]]) -> dict[str, Any]:
    """真實 16 港（水深、城市、政府取自 data/world_map.json）× 真實船型各種組合。"""
    cfg = cfg_dict()  # 與 data/economy_rules.json harbor_lighterage 一致（在 build() 內另行交叉驗證）
    ports: dict[str, dict[str, Any]] = {}
    accounts = base_accounts(["tr1", "tr2"])
    for city_id, gov_id, depth, _name in depths:
        ports[city_id] = spec_dict(
            city_id, depth, owner=LIGHTERAGE_WORLD, city=("city", city_id), gov=("gov", gov_id)
        )
        accounts.append(("city", city_id, 0))
        accounts.append(("gov", gov_id, 0))
    # 去除重複帳戶（多港同政府）。
    seen: set[tuple[str, str]] = set()
    uniq: list[tuple[str, str, int]] = []
    for a in accounts:
        if (a[0], a[1]) not in seen:
            seen.add((a[0], a[1]))
            uniq.append(a)
    sc = Scenario("real_ports", cfg, ports, uniq)
    ids = sorted(types)
    compositions: list[list[str]] = [[t] for t in ids]
    deep_ids = [t for t in ids if types[t].draft_class.value == "deep"]
    shallow_ids = [t for t in ids if types[t].draft_class.value == "shallow"]
    if deep_ids and shallow_ids:
        compositions.append([deep_ids[0], shallow_ids[0]])
        compositions.append([shallow_ids[0], shallow_ids[-1], deep_ids[-1]])
    if len(deep_ids) >= 2:
        compositions.append(deep_ids[:2] + deep_ids[:1])
    rnd = 1
    tick = 100
    for pid in sorted(ports):
        for ci, comp in enumerate(compositions):
            owner = ("trader", "tr1" if ci % 2 == 0 else "tr2")
            fl = make_fleet(
                f"f_{pid}_{ci}", owner, [(f"s{k}", types[t]) for k, t in enumerate(comp)],
                arrived=tick, repair=tick + (ci % 3) * 4, floor=tick if ci % 4 == 0 else 0,
            )
            sc.apply(fl, pid, round_index=rnd, tick=tick, min_stay=4)
            rnd += 1
            tick += 7
    for pid in sorted(ports):
        sc.depth(pid)
    sc.shallow_ids()
    sc.snapshot()
    return sc.finish()


def scenario_splits(types: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    deep = next(types[t] for t in sorted(types) if types[t].draft_class.value == "deep")
    odd_a = replace(deep, ship_type_id="synth_deep_third", cargo_capacity=Fraction(1, 3))
    odd_b = replace(deep, ship_type_id="synth_deep_seven", cargo_capacity=Fraction(77, 7) + Fraction(1, 9))
    odd_c = replace(deep, ship_type_id="synth_deep_tiny", cargo_capacity=Fraction(1, 100))
    cfg = cfg_dict(fee=(3, 7))
    shape = [
        ("thirds", spec_dict("thirds", shares=((1, 3), (1, 3), (1, 3), (0, 1)),
                             city=("city", "c1"))),
        ("eighths", spec_dict("eighths", shares=((1, 2), (1, 4), (1, 8), (1, 8)))),
        ("mars_only", spec_dict("mars_only", shares=((0, 1), (0, 1), (0, 1), (1, 1)))),
        ("city_only", spec_dict("city_only", shares=((0, 1), (1, 1), (0, 1), (0, 1)))),
        ("treasury", spec_dict("treasury", city=("city_treasury", "t1"),
                               shares=((1, 5), (2, 5), (1, 5), (1, 5)))),
        ("merge_owner_city", spec_dict("merge_owner_city", owner=("city", "c1"),
                                       shares=((1, 3), (1, 3), (1, 6), (1, 6)))),
        ("merge_owner_mars", spec_dict("merge_owner_mars", owner=MARS,
                                       shares=((1, 3), (0, 1), (1, 3), (1, 3)))),
        ("owner_is_payer", spec_dict("owner_is_payer", owner=("player", "pl1"),
                                     shares=((1, 2), (1, 4), (1, 8), (1, 8)))),
        ("deep_port", spec_dict("deep_port", "deep")),
    ]
    ports = {pid: d for pid, d in shape}
    accounts = base_accounts(["tr1"], [("city_treasury", "t1", 0), ("player", "pl1", TRADER_INITIAL_RAW)])
    sc = Scenario("splits", cfg, ports, accounts)
    fleets = [
        ("a", [("s1", odd_a)]),
        ("b", [("s1", odd_b), ("s2", odd_a)]),
        ("c", [("s1", odd_c)]),
        ("d", [("s1", deep), ("s2", odd_b), ("s3", odd_c)]),
    ]
    rnd = 1
    for pid, _d in shape:
        for fid, comp in fleets:
            owner = ("player", "pl1") if pid == "owner_is_payer" else ("trader", "tr1")
            fl = make_fleet(f"{fid}_{pid}", owner, comp, arrived=10, repair=0, floor=0)
            sc.apply(fl, pid, round_index=rnd, tick=10, min_stay=3)
            rnd += 1
    sc.estimate(True, Fraction(1, 3), "thirds")
    sc.estimate(True, Fraction(1, 3), "deep_port")
    sc.estimate(True, Fraction(1, 3), "no_such_port")
    sc.estimate(False, Fraction(1, 3), "thirds")
    sc.estimate(True, Fraction(0, 1), "thirds")
    sc.snapshot()
    return sc.finish()


def scenario_timing(types: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    deep = next(types[t] for t in sorted(types) if types[t].draft_class.value == "deep")
    cfgs = [("extra8", cfg_dict()), ("extra0", cfg_dict(extra=0)), ("extra5", cfg_dict(extra=5))]
    out: list[dict[str, Any]] = []
    combos: list[tuple[int, int, int, int]] = [
        # (arrived, repair, floor, min_stay)
        (0, 0, 0, 0),
        (100, 0, 0, 4),
        (100, 0, 0, 0),
        (100, 200, 0, 4),
        (100, 111, 0, 4),
        (100, 112, 0, 4),
        (100, 113, 0, 4),
        (100, 0, 150, 4),
        (100, 0, 112, 4),
        (100, 0, 113, 4),
        (100, 300, 250, 4),
        (100, 0, 99, 4),
        (7, 3, 2, 1),
    ]
    for cname, cfg in cfgs:
        sc = Scenario(f"timing_{cname}", cfg, {"sh": spec_dict("sh")}, base_accounts(["tr1"]))
        rnd = 1
        for arrived, repair, floor, stay in combos:
            fl = make_fleet(f"f{rnd}", ("trader", "tr1"), [("s1", deep), ("s2", deep)],
                            arrived=arrived, repair=repair, floor=floor)
            sc.apply(fl, "sh", round_index=rnd, tick=arrived, min_stay=stay)
            rnd += 1
        sc.snapshot()
        out.append(sc.finish())
    return {"name": "timing_group", "group": out}


def scenario_disabled_and_upgrade(types: dict[str, ShipTypeSpec]) -> list[dict[str, Any]]:
    deep = next(types[t] for t in sorted(types) if types[t].draft_class.value == "deep")
    shallow = next(types[t] for t in sorted(types) if types[t].draft_class.value == "shallow")
    out: list[dict[str, Any]] = []

    sc = Scenario("disabled", cfg_dict(enabled=False), {"sh": spec_dict("sh")}, base_accounts(["tr1"]))
    fl = make_fleet("fd", ("trader", "tr1"), [("s1", deep)], arrived=5)
    sc.estimate(True, Fraction(300), "sh")
    sc.apply(fl, "sh", round_index=1, tick=5, min_stay=4)
    sc.snapshot()
    out.append(sc.finish())

    sc2 = Scenario(
        "upgrade",
        cfg_dict(),
        {"sh": spec_dict("sh"), "dp": spec_dict("dp", "deep"), "sh2": spec_dict("sh2")},
        base_accounts(["tr1"]),
    )
    fl_deep = make_fleet("fu1", ("trader", "tr1"), [("s1", deep)], arrived=5)
    fl_shallow = make_fleet("fu2", ("trader", "tr1"), [("s1", shallow), ("s2", shallow)], arrived=5)
    sc2.shallow_ids()
    sc2.estimate(True, Fraction(300), "sh")
    sc2.apply(fl_deep, "sh", round_index=1, tick=5, min_stay=4)
    sc2.apply(fl_shallow, "sh", round_index=2, tick=5, min_stay=4)
    sc2.apply(fl_deep, "dp", round_index=3, tick=5, min_stay=4)
    sc2.apply(fl_deep, "unknown_port", round_index=4, tick=5, min_stay=4)
    sc2.depth("sh")
    sc2.upgrade("sh")
    sc2.upgrade("sh")
    sc2.upgrade("dp")
    sc2.upgrade("nowhere")
    sc2.depth("sh")
    sc2.depth("nowhere")
    sc2.shallow_ids()
    sc2.estimate(True, Fraction(300), "sh")
    fl_deep2 = make_fleet("fu3", ("trader", "tr1"), [("s1", deep)], arrived=50)
    sc2.apply(fl_deep2, "sh", round_index=5, tick=50, min_stay=4)
    sc2.apply(fl_deep2, "sh2", round_index=6, tick=50, min_stay=4)
    sc2.snapshot()
    out.append(sc2.finish())
    return out


def scenario_errors(types: dict[str, ShipTypeSpec]) -> list[dict[str, Any]]:
    deep = next(types[t] for t in sorted(types) if types[t].draft_class.value == "deep")
    out: list[dict[str, Any]] = []

    # 業主為不同玩家 → HARBOR_LIGHTERAGE 不允許付給玩家 → InvalidMoneyFlowError。
    sc = Scenario(
        "err_invalid_flow",
        cfg_dict(),
        {"sh": spec_dict("sh", owner=("player", "pl_other")), "ok": spec_dict("ok")},
        base_accounts(["tr1"], [("player", "pl_other", 0)]),
    )
    fl = make_fleet("fe1", ("trader", "tr1"), [("s1", deep)], arrived=5)
    sc.apply(fl, "sh", round_index=1, tick=5, min_stay=4)
    sc.apply(fl, "ok", round_index=2, tick=5, min_stay=4)
    sc.snapshot()
    out.append(sc.finish())

    # 收款帳戶未註冊 → KeyError；之後正常港口仍可結算（失敗不改動狀態）。
    sc = Scenario(
        "err_unregistered_recipient",
        cfg_dict(),
        {"sh": spec_dict("sh", owner=("lighterage", "ghost")), "ok": spec_dict("ok")},
        base_accounts(["tr1"]),
    )
    fl = make_fleet("fe2", ("trader", "tr1"), [("s1", deep)], arrived=5)
    sc.apply(fl, "sh", round_index=1, tick=5, min_stay=4)
    sc.apply(fl, "ok", round_index=2, tick=5, min_stay=4)
    sc.snapshot()
    out.append(sc.finish())

    # 付款方未註冊 → KeyError。
    sc = Scenario("err_unregistered_payer", cfg_dict(), {"sh": spec_dict("sh")}, base_accounts([]))
    fl = make_fleet("fe3", ("trader", "ghost_trader"), [("s1", deep)], arrived=5)
    sc.apply(fl, "sh", round_index=1, tick=5, min_stay=4)
    sc.snapshot()
    out.append(sc.finish())

    # 負的回合序號 → ValueError。
    sc = Scenario("err_negative_round", cfg_dict(), {"sh": spec_dict("sh")}, base_accounts(["tr1"]))
    fl = make_fleet("fe4", ("trader", "tr1"), [("s1", deep)], arrived=5)
    sc.apply(fl, "sh", round_index=-1, tick=5, min_stay=4)
    sc.apply(fl, "sh", round_index=0, tick=5, min_stay=4)
    sc.snapshot()
    out.append(sc.finish())

    # 費率為 0 → 不轉帳但仍延長停泊（net_paid 為 0）。
    sc = Scenario("zero_fee", cfg_dict(fee=(0, 1)), {"sh": spec_dict("sh")}, base_accounts(["tr1"]))
    fl = make_fleet("fe5", ("trader", "tr1"), [("s1", deep)], arrived=5)
    sc.apply(fl, "sh", round_index=1, tick=5, min_stay=4)
    sc.snapshot()
    out.append(sc.finish())

    # 付款方餘額為 0（PASSIVE 不檢查餘額，允許變負）。
    sc = Scenario(
        "passive_negative_balance", cfg_dict(), {"sh": spec_dict("sh")},
        [(LIGHTERAGE_WORLD[0], LIGHTERAGE_WORLD[1], 0), ("city", "c1", 0), ("gov", "g1", 0),
         ("trader", "poor", 0)],
    )
    fl = make_fleet("fe6", ("trader", "poor"), [("s1", deep)], arrived=5)
    sc.apply(fl, "sh", round_index=1, tick=5, min_stay=4)
    sc.snapshot()
    out.append(sc.finish())
    return out


def scenario_alt_scale(types: dict[str, ShipTypeSpec]) -> dict[str, Any]:
    deep = next(types[t] for t in sorted(types) if types[t].draft_class.value == "deep")
    odd = replace(deep, ship_type_id="synth_deep_odd", cargo_capacity=Fraction(1, 3))
    sc = Scenario(
        "alt_scale_1000",
        cfg_dict(fee=(3, 7), shares=((1, 3), (1, 3), (1, 6), (1, 6))),
        {"sh": spec_dict("sh", shares=((1, 3), (1, 3), (1, 6), (1, 6)))},
        base_accounts(["tr1"]),
        money_scale=MONEY_SCALE_ALT,
    )
    for k, comp in enumerate([[odd], [deep, odd], [deep, deep]]):
        fl = make_fleet(
            f"fa{k}", ("trader", "tr1"), [(f"s{i}", st) for i, st in enumerate(comp)],
            arrived=10, money_scale=MONEY_SCALE_ALT,
        )
        sc.apply(fl, "sh", round_index=k + 1, tick=10, min_stay=2)
    sc.snapshot()
    return sc.finish()


# ====================================================================== 對外

def build() -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR, validate=False)
    wage = bundle.rules.sailor_wage_per_day
    types: dict[str, ShipTypeSpec] = {
        st.ship_type_id: st.to_spec(sailor_wage_per_day=wage) for st in bundle.ship_types
    }
    hl = bundle.rules.harbor_lighterage
    assert hl is not None
    data_cfg = hl.to_harbor_lighterage_config()
    # 交叉驗證：情境用預設設定必須與 data/economy_rules.json 一致（避免黃金檔與資料檔脫節）。
    assert build_config(cfg_dict()) == data_cfg, "cfg_dict() 預設值與 economy_rules.json 不一致"
    depths = [
        (c.city_id, c.gov_id, c.harbor_depth.value, c.name_zh_tw) for c in bundle.world_map.cities
    ]
    real_caps = [types[t].cargo_capacity for t in sorted(types)]
    scenarios: list[dict[str, Any]] = [scenario_real_ports(types, depths)]
    scenarios.append(scenario_splits(types))
    scenarios.extend(scenario_timing(types)["group"])
    scenarios.extend(scenario_disabled_and_upgrade(types))
    scenarios.extend(scenario_errors(types))
    scenarios.append(scenario_alt_scale(types))
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "money_scale": MONEY_SCALE_DEFAULT,
        "config_cases": build_config_cases(),
        "port_spec_cases": build_port_spec_cases(),
        "fee_cases": build_fee_cases(real_caps),
        "split_cases": build_split_cases(),
        "scenarios": scenarios,
    }


def main() -> int:
    g = build()
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(g, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
    OUT_PATH.write_text(text, encoding="utf-8")
    print(f"寫入 {OUT_PATH}（{len(text)} bytes）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
