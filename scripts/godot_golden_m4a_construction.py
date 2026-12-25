"""Godot 移植專項 M4A 黃金檔產生器：動態城建（construction.py）。

以 Python 凍結核心（l4d-accepted）為標準答案（Oracle），產出 godot/tests/golden/m4a_construction.json（緊湊 JSON，零浮點）：
- HousingZoneQuota 三圈土地配額（100/60/40 由內往外填滿與參數錯誤矩陣）
- ConstructionRulesConfig（讀取 data/economy_rules.json 之 20,000 錢包安全線、14.0 住宅／2.0 工坊倍率）
- 四帳關閉模式（CITY + PLAYER）：立項直領、安全底倉（城市 5 天向上取整／玩家 0）、Step 4 接線 Settlement、
  PortBuyOrder 交貨推进、Step 8 倒數落成與 AI 邊界查詢
- 四帳開啟模式（CITY_LORD + CITY_TREASURY）：立項五段積分直購、步驟 4 鎖價免稅補料（護欄 G1）、
  CITY_LORD 受 20,000 閘門約束而 CITY_TREASURY 不受閘門約束、construction_consumed 全守恆
"""

from __future__ import annotations

from fractions import Fraction
import json
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import _decimal, aid, load_pricing_inputs, profile_for
from scripts.godot_golden_m3a_hull_repair import acct_row
from scripts.godot_golden_m3b_fleet import FakeFleetAccounting, MONEY_SCALE, QTY_SCALE, ship_type_json
from silver_sim.accounting import AccountingEngine
from silver_sim.buy_orders import BuyOrderPurpose, PortBuyOrderBook
from silver_sim.construction import (
    ConstructionManager,
    ConstructionProject,
    ConstructionRulesConfig,
    HousingZoneQuota,
    HousingZoneRing,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import Fleet, Ship, ShipTypeSpec
from silver_sim.ledger import Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.settlement import (
    HousingOccupancySpec,
    ResidentClass,
    WorkshopSettlementSpec,
    run_daily_settlement,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world_data import load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4a_construction.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"
GOODS_JSON_PATH = REPO_ROOT / "data" / "goods.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1

CONS_DEFAULT: dict[str, Fraction] = {
    "rice": Fraction(10),
    "timber": Fraction(2, 3),
    "bricks": Fraction(1, 2),
    "tools": Fraction(1, 3),
}
SPECIALTY = ["tea", "silk"]
BASE_PRICES: dict[str, Fraction] = {
    "rice": Fraction(10),
    "timber": Fraction(10),
    "bricks": Fraction(14),
    "tools": Fraction(46),
}

ERROR_NAMES = {
    "ValueError",
    "TypeError",
    "KeyError",
    "InsufficientFundsError",
    "InsufficientStockError",
}


class FakeConstructionAccounting(FakeFleetAccounting):
    """收集城建現金、領料、直購與急單交付事件，供 GDScript 逐欄比對。"""

    def record_construction_cash(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_construction_cash",
                "owner_account": acct_row(kw["owner_account"]),
                "cash_cost_raw": kw["cash_cost_raw"],
                "is_housing_construction": kw["is_housing_construction"],
            }
        )

    def record_construction_material_pull(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_construction_material_pull",
                "owner_account": acct_row(kw["owner_account"]),
                "material_cost_raw": kw["material_cost_raw"],
                "is_housing_construction": kw["is_housing_construction"],
            }
        )

    def record_construction_direct_material_buy(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_construction_direct_material_buy",
                "city_account": acct_row(kw["city_account"]),
                "buyer_account": acct_row(kw["buyer_account"]),
                "trade_amount_raw": kw["trade_amount_raw"],
                "city_cogs_raw": kw["city_cogs_raw"],
                "is_housing_construction": kw["is_housing_construction"],
            }
        )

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


def _if_pair(f: Fraction) -> list[int]:
    return [f.numerator, f.denominator]


def _make_price_model() -> FiveBandPriceModel:
    rules_pricing, goods_list = load_pricing_inputs()
    goods_by_id = {g["good_id"]: g for g in goods_list}
    profiles = {
        gid: profile_for(goods_by_id[gid], rules_pricing)
        for gid in ("rice", "timber", "bricks", "tools", "tea", "silk")
    }
    return FiveBandPriceModel(profiles)


def _load_sample_ship_spec() -> ShipTypeSpec:
    bundle = load_world_data(REPO_ROOT / "data", validate=True)
    rules = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))
    sailor_wage = _decimal(rules["shipping"]["sailor_wage_per_day"])
    assert sailor_wage is not None
    specs = sorted(
        (st.to_spec(sailor_wage_per_day=sailor_wage) for st in bundle.ship_types),
        key=lambda s: s.ship_type_id,
    )
    for sp in specs:
        if sp.is_ai_trade_ship and not sp.is_deep_draft:
            return sp
    raise AssertionError("data/ships.json 找不到淺吃水商船")


def _rules_from_data() -> tuple[dict[str, Any], ConstructionRulesConfig]:
    ce = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))["city_expansion"]
    raw = {
        "city_safety_reserve_days": ce["city_safety_reserve_days"],
        "buy_order_price_multiplier": ce["buy_order_price_multiplier"],
        "player_safety_reserve_days": ce["player_safety_reserve_days"],
        "city_wallet_gate_enabled": ce["city_wallet_gate_enabled"],
        "housing_buy_order_priority_rank": ce["housing_buy_order_priority_rank"],
        "workshop_buy_order_priority_rank": ce["workshop_buy_order_priority_rank"],
        "buy_order_market_premium_multiplier": ce["buy_order_market_premium_multiplier"],
        "city_wallet_safety_reserve": ce["city_wallet_safety_reserve"],
    }
    c_safety = _decimal(raw["city_safety_reserve_days"])
    p_safety = _decimal(raw["player_safety_reserve_days"])
    bo_mult = _decimal(raw["buy_order_price_multiplier"])
    dyn_mult = _decimal(raw["buy_order_market_premium_multiplier"])
    wallet_res = _decimal(raw["city_wallet_safety_reserve"])
    assert c_safety is not None and p_safety is not None and bo_mult is not None
    assert dyn_mult is not None and wallet_res is not None
    cfg = ConstructionRulesConfig(
        city_safety_reserve_days=c_safety,
        buy_order_price_multiplier=bo_mult,
        player_safety_reserve_days=p_safety,
        city_wallet_gate_enabled=bool(raw["city_wallet_gate_enabled"]),
        housing_buy_order_priority_rank=int(raw["housing_buy_order_priority_rank"]),
        workshop_buy_order_priority_rank=int(raw["workshop_buy_order_priority_rank"]),
        buy_order_market_premium_multiplier=dyn_mult,
        city_wallet_safety_reserve=wallet_res,
    )
    return raw, cfg


def _project_json(p: ConstructionProject) -> dict[str, Any]:
    wid = p.owner_warehouse_id
    hs = (
        None
        if p.housing_spec is None
        else {
            "building_id": p.housing_spec.building_id,
            "beds": p.housing_spec.beds,
            "zone_ring": p.housing_spec.zone_ring.value,
            "location_score": p.housing_spec.location_score,
        }
    )
    ws = (
        None
        if p.workshop_spec is None
        else {
            "workshop_id": p.workshop_spec.workshop_id,
            "warehouse_id": [
                p.workshop_spec.warehouse_id.owner_type.value,
                p.workshop_spec.warehouse_id.city_id,
                p.workshop_spec.warehouse_id.owner_id,
            ],
            "worker_class": p.workshop_spec.worker_class.value,
            "max_workers": p.workshop_spec.max_workers,
            "output_good_id": p.workshop_spec.output_good_id,
            "full_output_qty_raw": p.workshop_spec.full_output_qty.raw,
            "full_input_demands": [[g, q.raw] for g, q in p.workshop_spec.full_input_demands],
            "recipe_id": p.workshop_spec.recipe_id,
            "tier": p.workshop_spec.tier,
        }
    )
    return {
        "project_id": p.project_id,
        "city_id": p.city_id,
        "owner_account": acct_row(p.owner_account),
        "owner_warehouse_id": [wid.owner_type.value, wid.city_id, wid.owner_id],
        "kind": p.kind.value,
        "status": p.status.value,
        "required_materials": [[g, q.raw] for g, q in p.required_materials],
        "delivered_materials": [[g, q.raw] for g, q in p.delivered_materials],
        "total_build_days": p.total_build_days,
        "remaining_build_days": p.remaining_build_days,
        "cash_cost_raw": p.cash_cost.raw,
        "created_day": p.created_day,
        "completed_day": p.completed_day,
        "buy_order_ids": [[g, oid] for g, oid in p.buy_order_ids],
        "housing_spec": hs,
        "workshop_spec": ws,
    }


def _enrich_initial_direct_buys(
    events: list[dict[str, Any]],
    *,
    round_index: int,
    city_id: str,
    pulled: dict[str, Quantity],
) -> list[dict[str, Any]]:
    """將立項時透過 CityMarket 產生的 direct buy 補上 round/city_id/good_id/qty_raw 對齊 M3A market.gd。"""
    pull_items = [(gid, pulled[gid].raw) for gid in sorted(pulled.keys()) if pulled[gid].raw > 0]
    direct_evs = [
        ev for ev in events if ev.get("kind") == "record_construction_direct_material_buy"
    ]
    assert len(direct_evs) == len(pull_items)
    it = iter(pull_items)
    out: list[dict[str, Any]] = []
    for ev in events:
        if ev.get("kind") == "record_construction_direct_material_buy":
            gid, qraw = next(it)
            out.append(
                {
                    **ev,
                    "round": round_index,
                    "city_id": city_id,
                    "good_id": gid,
                    "qty_raw": qraw,
                }
            )
        else:
            out.append(ev)
    return out


def _cap(fn: Any) -> str:
    try:
        fn()
    except Exception as exc:  # noqa: BLE001
        return _err_name(exc)
    raise AssertionError("預期應拋出例外")


def _build_housing_zone_section() -> dict[str, Any]:
    errors = {
        "bad_scores_order": _cap(
            lambda: HousingZoneQuota(
                inner_core_score=60,
                city_outer_score=60,
                suburb_score=40,
                inner_core_bed_capacity=80,
                city_outer_bed_capacity=120,
            )
        ),
        "neg_capacity": _cap(
            lambda: HousingZoneQuota(
                inner_core_score=100,
                city_outer_score=60,
                suburb_score=40,
                inner_core_bed_capacity=-1,
                city_outer_bed_capacity=120,
            )
        ),
        "init_exceeds_cap": _cap(
            lambda: HousingZoneQuota(
                inner_core_score=100,
                city_outer_score=60,
                suburb_score=40,
                inner_core_bed_capacity=50,
                city_outer_bed_capacity=120,
                initial_inner_used_beds=51,
            )
        ),
        "bad_beds_zero": _cap(
            lambda: HousingZoneQuota(
                inner_core_score=100,
                city_outer_score=60,
                suburb_score=40,
                inner_core_bed_capacity=80,
                city_outer_bed_capacity=120,
            ).next_ring_for_beds(0)
        ),
    }
    q = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=80,
        city_outer_bed_capacity=120,
        initial_inner_used_beds=30,
        initial_outer_used_beds=20,
        initial_suburb_used_beds=5,
    )
    allocs = []
    for beds in (40, 40, 60, 40, 50):
        r, s = q.allocate_for_beds(beds)
        allocs.append({"beds": beds, "ring": r.value, "score": s})
    return {
        "errors": errors,
        "allocations": allocs,
        "used_after": {
            "inner_core": q.used_beds(HousingZoneRing.INNER_CORE),
            "city_outer": q.used_beds(HousingZoneRing.CITY_OUTER),
            "suburb": q.used_beds(HousingZoneRing.SUBURB),
        },
        "remaining_after": {
            "inner_core": q.remaining_beds(HousingZoneRing.INNER_CORE),
            "city_outer": q.remaining_beds(HousingZoneRing.CITY_OUTER),
            "suburb": q.remaining_beds(HousingZoneRing.SUBURB),
        },
    }


def _build_rules_and_validation_section(rules_raw: dict[str, Any], cfg: ConstructionRulesConfig) -> dict[str, Any]:
    ce = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))["city_expansion"]
    ledger = Ledger(money_scale=MONEY_SCALE)
    city_acct = aid("city", "quanzhou")
    lord_acct = aid("city_lord", "quanzhou_lord")
    p1_acct = aid("player", "p1")
    t1_acct = aid("trader", "t1")
    for a, init_whole in (
        (city_acct, 100_500),
        (lord_acct, 100_400),
        (p1_acct, 5_000),
        (t1_acct, 5_000),
    ):
        ledger.register_account(a, Money.from_whole(init_whole, MONEY_SCALE))

    wh_city = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "quanzhou", "quanzhou"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    wh_naha = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "naha", "naha"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    wh_p1 = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    book_qz = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=80,
        city_outer_bed_capacity=120,
    )
    mgr_no_quota = ConstructionManager(
        city_id="quanzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        rules=cfg,
        housing_zone_quota=None,
    )
    mgr = ConstructionManager(
        city_id="quanzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        rules=cfg,
        housing_zone_quota=quota,
    )
    fake_acct = FakeConstructionAccounting()
    mgr.set_accounting_engine(cast(AccountingEngine, fake_acct))

    req_h = {"timber": Quantity.from_whole(8, QTY_SCALE), "bricks": Quantity.from_whole(6, QTY_SCALE)}
    req_w = {"timber": Quantity.from_whole(12, QTY_SCALE), "bricks": Quantity.from_whole(8, QTY_SCALE)}
    daily = DailyConsumptionSnapshot.from_mapping(CONS_DEFAULT)

    # 依 data/economy_rules.json 計算含 14.0 / 2.0 現金費：
    # city_wallet_safety_reserve = 100000；city=100500, lord=100400 -> 超過 500/400 的費用必被錢包閘門原子阻擋
    h_mult = _decimal(ce["housing_construction_cash_cost_ratio_of_materials"])
    w_mult = _decimal(ce["construction_cash_cost_ratio_of_materials"])
    assert h_mult is not None and w_mult is not None
    mat_val_h = sum((req_h[g].to_fraction() * BASE_PRICES[g] for g in req_h), Fraction(0))
    mat_val_w = sum((req_w[g].to_fraction() * BASE_PRICES[g] for g in req_w), Fraction(0))
    housing_cash_real = Money.from_fraction(
        mat_val_h * h_mult, MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
    )
    workshop_cash_real = Money.from_fraction(
        mat_val_w * w_mult, MONEY_SCALE, rounding=MoneyRounding.CITY_RECEIVES
    )

    errs = {
        "rules_bad_rank_order": _cap(
            lambda: ConstructionRulesConfig(
                city_safety_reserve_days=Fraction(5),
                buy_order_price_multiplier=Fraction(23, 20),
                housing_buy_order_priority_rank=1,
                workshop_buy_order_priority_rank=1,
            )
        ),
        "rules_bad_mult": _cap(
            lambda: ConstructionRulesConfig(
                city_safety_reserve_days=Fraction(5),
                buy_order_price_multiplier=Fraction(0),
            )
        ),
        "mgr_bad_city": _cap(
            lambda: ConstructionManager(
                city_id="", qty_scale=QTY_SCALE, money_scale=MONEY_SCALE, rules=cfg
            )
        ),
        "housing_no_quota": _cap(
            lambda: mgr_no_quota.start_housing_project(
                round_index=1,
                owner_account=city_acct,
                owner_warehouse=wh_city,
                ledger=ledger,
                buy_order_book=book_qz,
                daily_consumption=daily,
                beds=40,
                required_materials=req_h,
                base_prices=BASE_PRICES,
                total_build_days=5,
                cash_cost=Money.from_whole(100, MONEY_SCALE),
            )
        ),
        "bad_owner_gov": _cap(
            lambda: mgr.start_workshop_project(
                round_index=1,
                owner_account=aid("gov", "g1"),
                owner_warehouse=wh_city,
                ledger=ledger,
                buy_order_book=book_qz,
                daily_consumption=daily,
                worker_class=ResidentClass.POOR,
                max_workers=10,
                output_good_id="bricks",
                full_output_qty=Quantity.from_whole(5, QTY_SCALE),
                full_input_demands=(),
                required_materials=req_w,
                base_prices=BASE_PRICES,
                total_build_days=5,
                cash_cost=Money.from_whole(100, MONEY_SCALE),
            )
        ),
        "wrong_wh_city": _cap(
            lambda: mgr.start_housing_project(
                round_index=1,
                owner_account=city_acct,
                owner_warehouse=wh_naha,
                ledger=ledger,
                buy_order_book=book_qz,
                daily_consumption=daily,
                beds=40,
                required_materials=req_h,
                base_prices=BASE_PRICES,
                total_build_days=5,
                cash_cost=Money.from_whole(100, MONEY_SCALE),
            )
        ),
        "wrong_wh_owner_player": _cap(
            lambda: mgr.start_housing_project(
                round_index=1,
                owner_account=p1_acct,
                owner_warehouse=wh_city,
                ledger=ledger,
                buy_order_book=book_qz,
                daily_consumption=daily,
                beds=40,
                required_materials=req_h,
                base_prices=BASE_PRICES,
                total_build_days=5,
                cash_cost=Money.from_whole(100, MONEY_SCALE),
            )
        ),
        "missing_base_price": _cap(
            lambda: mgr.start_housing_project(
                round_index=1,
                owner_account=p1_acct,
                owner_warehouse=wh_p1,
                ledger=ledger,
                buy_order_book=book_qz,
                daily_consumption=daily,
                beds=40,
                required_materials={"silk": Quantity.from_whole(1, QTY_SCALE)},
                base_prices=BASE_PRICES,
                total_build_days=5,
                cash_cost=Money.from_whole(100, MONEY_SCALE),
            )
        ),
        "wallet_gate_city_blocked": _cap(
            lambda: mgr.start_housing_project(
                round_index=1,
                owner_account=city_acct,
                owner_warehouse=wh_city,
                ledger=ledger,
                buy_order_book=book_qz,
                daily_consumption=daily,
                beds=40,
                required_materials=req_h,
                base_prices=BASE_PRICES,
                total_build_days=5,
                cash_cost=housing_cash_real,
            )
        ),
        "wallet_gate_lord_blocked": _cap(
            lambda: mgr.start_workshop_project(
                round_index=1,
                owner_account=lord_acct,
                owner_warehouse=wh_city,
                ledger=ledger,
                buy_order_book=book_qz,
                daily_consumption=daily,
                worker_class=ResidentClass.POOR,
                max_workers=10,
                output_good_id="bricks",
                full_output_qty=Quantity.from_whole(5, QTY_SCALE),
                full_input_demands=(),
                required_materials=req_w,
                base_prices=BASE_PRICES,
                total_build_days=5,
                cash_cost=workshop_cash_real,
            )
        ),
    }

    # 驗證被閘門攔截後配額／帳本／急單簿原子零改動
    gate_atomic_check = {
        "inner_used_after_block": quota.used_beds(HousingZoneRing.INNER_CORE),
        "city_balance_after_block": ledger.balance_of(city_acct).raw,
        "lord_balance_after_block": ledger.balance_of(lord_acct).raw,
        "book_version_after_block": book_qz.version,
    }

    # 零元現金費不得轉帳亦不得發 record_construction_cash
    p_zero, _ = mgr.start_housing_project(
        round_index=1,
        owner_account=p1_acct,
        owner_warehouse=wh_p1,
        ledger=ledger,
        buy_order_book=book_qz,
        daily_consumption=daily,
        beds=20,
        required_materials={"timber": Quantity.from_whole(2, QTY_SCALE)},
        base_prices=BASE_PRICES,
        total_build_days=2,
        cash_cost=Money.zero(MONEY_SCALE),
        project_id="proj_zero",
        building_id="house_zero",
    )
    zero_events = fake_acct.pop_events()
    errs["dup_project_id"] = _cap(
        lambda: mgr.start_housing_project(
            round_index=1,
            owner_account=p1_acct,
            owner_warehouse=wh_p1,
            ledger=ledger,
            buy_order_book=book_qz,
            daily_consumption=daily,
            beds=20,
            required_materials={"timber": Quantity.from_whole(2, QTY_SCALE)},
            base_prices=BASE_PRICES,
            total_build_days=2,
            cash_cost=Money.zero(MONEY_SCALE),
            project_id="proj_zero",
        )
    )
    errs["dup_building_id"] = _cap(
        lambda: mgr.start_housing_project(
            round_index=1,
            owner_account=p1_acct,
            owner_warehouse=wh_p1,
            ledger=ledger,
            buy_order_book=book_qz,
            daily_consumption=daily,
            beds=20,
            required_materials={"timber": Quantity.from_whole(2, QTY_SCALE)},
            base_prices=BASE_PRICES,
            total_build_days=2,
            cash_cost=Money.zero(MONEY_SCALE),
            building_id="house_zero",
        )
    )
    errs["delivery_over_shortfall"] = _cap(
        lambda: mgr.receive_buy_order_delivery(
            p_zero.project_id, "timber", Quantity.from_whole(3, QTY_SCALE)
        )
    )
    errs["advance_bad_round"] = _cap(lambda: mgr.advance_building_day(round_index=-1))

    return {
        "rules_raw": rules_raw,
        "housing_cash_real_raw": housing_cash_real.raw,
        "workshop_cash_real_raw": workshop_cash_real.raw,
        "errors": errs,
        "gate_atomic_check": gate_atomic_check,
        "zero_cash_project": _project_json(p_zero),
        "zero_cash_events": zero_events,
        "p1_balance_after_zero": ledger.balance_of(p1_acct).raw,
    }


def _build_legacy_lifecycle_section(
    rules_cfg: ConstructionRulesConfig, spec: ShipTypeSpec
) -> dict[str, Any]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    acct = FakeConstructionAccounting()
    city_acct = aid("city", "quanzhou")
    gov_acct = aid("gov", "ming")
    p1_acct = aid("player", "p1")
    t1_acct = aid("trader", "t1")
    for a, init_w in (
        (city_acct, 250_000),
        (gov_acct, 0),
        (p1_acct, 10_000),
        (t1_acct, 20_000),
    ):
        ledger.register_account(a, Money.from_whole(init_w, MONEY_SCALE))

    wh_city = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "quanzhou", "quanzhou"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    # timber daily=2/3, 5 days safety = ceil(10/3)=3.334 (3334 raw) -> 庫存 9 單位剩餘可用 5.666 (5666 raw)
    wh_city.initialize_cold_start("rice", Quantity.from_whole(150, QTY_SCALE), Money.from_whole(1500, MONEY_SCALE))
    wh_city.initialize_cold_start("timber", Quantity.from_whole(9, QTY_SCALE), Money.from_whole(90, MONEY_SCALE))
    wh_city.initialize_cold_start("bricks", Quantity.from_whole(2, QTY_SCALE), Money.from_whole(28, MONEY_SCALE))
    wh_city.initialize_cold_start("tools", Quantity.from_whole(10, QTY_SCALE), Money.from_whole(460, MONEY_SCALE))

    wh_p1 = Warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, "quanzhou", "p1"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    wh_p1.initialize_cold_start("timber", Quantity.from_whole(5, QTY_SCALE), Money.from_whole(50, MONEY_SCALE))
    wh_p1.initialize_cold_start("bricks", Quantity.from_whole(4, QTY_SCALE), Money.from_whole(56, MONEY_SCALE))

    market = CityMarket(
        city_id="quanzhou",
        ledger=ledger,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=wh_city,
        price_model=_make_price_model(),
        trade_tax_rate=Fraction(1, 20),
        daily_consumption=DailyConsumptionSnapshot.from_mapping(CONS_DEFAULT),
        specialty_goods=frozenset(SPECIALTY),
    )
    market.set_accounting_engine(cast(AccountingEngine, acct))
    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=80,
        city_outer_bed_capacity=120,
    )
    mgr = ConstructionManager(
        city_id="quanzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        rules=rules_cfg,
        housing_zone_quota=quota,
    )
    mgr.set_accounting_engine(cast(AccountingEngine, acct))
    daily = DailyConsumptionSnapshot.from_mapping(CONS_DEFAULT)

    req_h = {"timber": Quantity.from_whole(8, QTY_SCALE), "bricks": Quantity.from_whole(6, QTY_SCALE)}
    req_w = {"timber": Quantity.from_whole(10, QTY_SCALE), "bricks": Quantity.from_whole(6, QTY_SCALE)}

    p_h, pulled_h = mgr.start_housing_project(
        round_index=1,
        owner_account=city_acct,
        owner_warehouse=wh_city,
        ledger=ledger,
        buy_order_book=book,
        daily_consumption=daily,
        beds=40,
        required_materials=req_h,
        base_prices=BASE_PRICES,
        total_build_days=3,
        cash_cost=Money.from_whole(2296, MONEY_SCALE),
    )
    ev_start_h = acct.pop_events()

    p_w, pulled_w = mgr.start_workshop_project(
        round_index=1,
        owner_account=p1_acct,
        owner_warehouse=wh_p1,
        ledger=ledger,
        buy_order_book=book,
        daily_consumption=daily,
        worker_class=ResidentClass.POOR,
        max_workers=10,
        output_good_id="bricks",
        full_output_qty=Quantity.from_whole(8, QTY_SCALE),
        full_input_demands=(),
        required_materials=req_w,
        base_prices=BASE_PRICES,
        total_build_days=2,
        cash_cost=Money.from_whole(368, MONEY_SCALE),
    )
    ev_start_w = acct.pop_events()

    ai_queries_before = {
        "has_gathering_city_housing": mgr.has_gathering_city_housing(),
        "has_in_progress_city_ws_bricks": mgr.has_in_progress_city_workshop_for_good("bricks"),
        "has_counted_ws_bricks": mgr.has_counted_in_progress_workshop_for_good("bricks"),
        "has_rival_building_ws_bricks": mgr.has_rival_building_workshop_for_good("bricks"),
        "counted_housing_beds": mgr.counted_in_progress_housing_beds(),
        "counted_vacancies_poor": mgr.counted_in_progress_workshop_vacancies_by_class()[ResidentClass.POOR],
        "has_gathering_city_timber": any(
            pr.shortfall_of("timber", QTY_SCALE).raw > 0
            for pr in mgr.list_projects()
            if pr.owner_account == city_acct and pr.status.value == "gathering_materials"
        ),
    }

    # 商船隊補齊玩家工坊剩餘建材（timber 5 + bricks 2）
    fl_t1 = Fleet(
        fleet_id="fl_t1",
        owner_account=t1_acct,
        port_id="quanzhou",
        ships=(Ship(ship_id="sh_t1", ship_type=spec, hull_scale=100),),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    fl_t1.cargo_hold.deposit_with_total_cost(
        "timber", Quantity.from_whole(10, QTY_SCALE), Money.from_whole(100, MONEY_SCALE), loaded_tick=0
    )
    fl_t1.cargo_hold.deposit_with_total_cost(
        "bricks", Quantity.from_whole(10, QTY_SCALE), Money.from_whole(140, MONEY_SCALE), loaded_tick=0
    )

    def _on_const(pid: str, gid: str, q: Quantity) -> None:
        mgr.receive_buy_order_delivery(pid, gid, q)

    book.execute_fleet_delivery_to_order(
        order_id=p_w.buy_order_id_for("timber") or "",
        fleet=fl_t1,
        market=market,
        round_index=1,
        quantity=Quantity.from_whole(5, QTY_SCALE),
        on_construction_delivery=_on_const,
    )
    book.execute_fleet_delivery_to_order(
        order_id=p_w.buy_order_id_for("bricks") or "",
        fleet=fl_t1,
        market=market,
        round_index=1,
        quantity=Quantity.from_whole(2, QTY_SCALE),
        on_construction_delivery=_on_const,
    )
    ev_deliver_pw = acct.pop_events()

    ai_queries_after_pw_ready = {
        "pw_status": mgr.get_project(p_w.project_id).status.value,
        "has_counted_ws_bricks": mgr.has_counted_in_progress_workshop_for_good("bricks"),
        "has_rival_building_ws_bricks": mgr.has_rival_building_workshop_for_good("bricks"),
        "counted_vacancies_poor": mgr.counted_in_progress_workshop_vacancies_by_class()[ResidentClass.POOR],
    }

    # 第 2 日：城市倉庫新增入庫 timber/bricks 並接線 Settlement 步驟 4 construction_pull_callback
    wh_city.deposit_with_total_cost(
        "timber", Quantity.from_whole(4, QTY_SCALE), Money.from_whole(40, MONEY_SCALE)
    )
    wh_city.deposit_with_total_cost(
        "bricks", Quantity.from_whole(5, QTY_SCALE), Money.from_whole(70, MONEY_SCALE)
    )
    step4_pull_capture: dict[str, dict[str, int]] = {}

    def _step4_cb(wh_map: dict[WarehouseId, Warehouse]) -> dict[WarehouseId, dict[str, Quantity]]:
        res = mgr.pull_warehouse_surplus_for_waiting_projects(
            warehouses=wh_map,
            daily_consumption=daily,
            buy_order_book=book,
        )
        for wid, gm in res.items():
            key_s = f"{wid.owner_type.value}:{wid.city_id}:{wid.owner_id}"
            step4_pull_capture[key_s] = {g: q.raw for g, q in gm.items()}
        return res

    settle_report = run_daily_settlement(
        round_index=2,
        city_account=city_acct,
        city_warehouse=wh_city,
        warehouses={wh_city.warehouse_id: wh_city, wh_p1.warehouse_id: wh_p1},
        ledger=ledger,
        locked_market_prices={gid: market.current_price(gid) for gid in ("rice", "timber", "bricks", "tools")},
        locked_populations={
            ResidentClass.RICH: 0,
            ResidentClass.ELITE: 0,
            ResidentClass.MIDDLE: 0,
            ResidentClass.POOR: 10,
        },
        per_capita_consumption={
            ResidentClass.RICH: {},
            ResidentClass.ELITE: {},
            ResidentClass.MIDDLE: {},
            ResidentClass.POOR: {"rice": Fraction(1)},
        },
        workshops=(
            WorkshopSettlementSpec(
                workshop_id="ws_existing",
                owner_account=city_acct,
                warehouse_id=wh_city.warehouse_id,
                worker_class=ResidentClass.POOR,
                locked_workers=2,
                max_workers=10,
                is_mothballed=False,
                output_good_id="rice",
                full_output_qty=Quantity.from_whole(10, QTY_SCALE),
                full_input_demands=(),
            ),
        ),
        housing_occupancies=(
            HousingOccupancySpec(
                owner_account=city_acct,
                residents_by_class=((ResidentClass.POOR, 10),),
            ),
        ),
        wages_by_class={ResidentClass.POOR: Fraction(1)},
        rents_by_class={ResidentClass.POOR: Fraction(1)},
        construction_pull_callback=_step4_cb,
    )
    ev_step4 = acct.pop_events()

    # 補齊住宅剩餘急單（若有）再連推 3 天 Step 8
    ph_after_step4 = mgr.get_project(p_h.project_id)
    for gid in ("timber", "bricks"):
        rem_q = ph_after_step4.shortfall_of(gid, QTY_SCALE)
        oid = ph_after_step4.buy_order_id_for(gid)
        if rem_q.raw > 0 and oid is not None:
            book.execute_fleet_delivery_to_order(
                order_id=oid,
                fleet=fl_t1,
                market=market,
                round_index=2,
                quantity=rem_q,
                on_construction_delivery=_on_const,
            )
    ev_deliver_ph = acct.pop_events()

    day2_done = mgr.advance_building_day(round_index=2)
    day3_done = mgr.advance_building_day(round_index=3)
    day4_done = mgr.advance_building_day(round_index=4)

    return {
        "ship_spec": ship_type_json(spec),
        "p_h_init": _project_json(p_h),
        "pulled_h_init": {g: q.raw for g, q in pulled_h.items()},
        "ev_start_h": ev_start_h,
        "p_w_init": _project_json(p_w),
        "pulled_w_init": {g: q.raw for g, q in pulled_w.items()},
        "ev_start_w": ev_start_w,
        "ai_queries_before": {
            "has_gathering_city_housing": ai_queries_before["has_gathering_city_housing"],
            "has_in_progress_city_ws_bricks": ai_queries_before["has_in_progress_city_ws_bricks"],
            "has_counted_ws_bricks": ai_queries_before["has_counted_ws_bricks"],
            "has_rival_building_ws_bricks": ai_queries_before["has_rival_building_ws_bricks"],
            "counted_housing_beds": ai_queries_before["counted_housing_beds"],
            "counted_vacancies_poor": ai_queries_before["counted_vacancies_poor"],
            "has_gathering_city_timber": ai_queries_before["has_gathering_city_timber"],
        },
        "ev_deliver_pw": ev_deliver_pw,
        "ai_queries_after_pw_ready": ai_queries_after_pw_ready,
        "step4_pulled_by_wh": step4_pull_capture,
        "ev_step4": ev_step4,
        "settlement_construction_used": {
            f"{rec.warehouse_id.owner_type.value}:{rec.warehouse_id.city_id}:{rec.warehouse_id.owner_id}:{rec.good_id}": rec.construction_used.raw
            for rec in settle_report.inventory_conservation
            if rec.construction_used.raw > 0
        },
        "p_h_after_step4": _project_json(ph_after_step4),
        "ev_deliver_ph": ev_deliver_ph,
        "day2_completed_ids": [p.project_id for p in day2_done],
        "day3_completed_ids": [p.project_id for p in day3_done],
        "day4_completed_ids": [p.project_id for p in day4_done],
        "completed_projects": [_project_json(p) for p in mgr.completed_projects()],
        "active_count_after": len(mgr.active_projects()),
        "balances_after": {
            "city": ledger.balance_of(city_acct).raw,
            "gov": ledger.balance_of(gov_acct).raw,
            "p1": ledger.balance_of(p1_acct).raw,
            "t1": ledger.balance_of(t1_acct).raw,
        },
    }


def _build_four_account_split_section(rules_cfg: ConstructionRulesConfig) -> dict[str, Any]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    acct = FakeConstructionAccounting()
    city_acct = aid("city", "quanzhou")
    lord_acct = aid("city_lord", "quanzhou_lord")
    tres_acct = aid("city_treasury", "quanzhou_treasury")
    gov_acct = aid("gov", "ming")
    for a, init_w in (
        (city_acct, 250_000),
        (lord_acct, 110_000),
        (tres_acct, 5_000),  # 低於 100,000 安全線，驗證 CITY_TREASURY 不受錢包閘門限制
        (gov_acct, 0),
    ):
        ledger.register_account(a, Money.from_whole(init_w, MONEY_SCALE))

    wh_city = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "quanzhou", "quanzhou"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    wh_city.initialize_cold_start("rice", Quantity.from_whole(200, QTY_SCALE), Money.from_whole(2000, MONEY_SCALE))
    wh_city.initialize_cold_start("timber", Quantity.from_whole(10, QTY_SCALE), Money.from_whole(100, MONEY_SCALE))
    wh_city.initialize_cold_start("bricks", Quantity.from_whole(2, QTY_SCALE), Money.from_whole(28, MONEY_SCALE))
    wh_city.initialize_cold_start("tools", Quantity.from_whole(12, QTY_SCALE), Money.from_whole(552, MONEY_SCALE))

    market = CityMarket(
        city_id="quanzhou",
        ledger=ledger,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=wh_city,
        price_model=_make_price_model(),
        trade_tax_rate=Fraction(1, 20),
        daily_consumption=DailyConsumptionSnapshot.from_mapping(CONS_DEFAULT),
        specialty_goods=frozenset(SPECIALTY),
        city_tax_account=tres_acct,
        city_trade_tax_share=Fraction(1),
    )
    market.set_accounting_engine(cast(AccountingEngine, acct))
    book = PortBuyOrderBook(city_id="quanzhou", qty_scale=QTY_SCALE)
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=80,
        city_outer_bed_capacity=120,
    )
    mgr = ConstructionManager(
        city_id="quanzhou",
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        rules=rules_cfg,
        housing_zone_quota=quota,
    )
    mgr.set_accounting_engine(cast(AccountingEngine, acct))
    daily = DailyConsumptionSnapshot.from_mapping(CONS_DEFAULT)

    req_lord = {"timber": Quantity.from_whole(8, QTY_SCALE), "bricks": Quantity.from_whole(6, QTY_SCALE)}
    p_lord, pulled_lord = mgr.start_housing_project(
        round_index=1,
        owner_account=lord_acct,
        owner_warehouse=wh_city,
        ledger=ledger,
        buy_order_book=book,
        daily_consumption=daily,
        beds=40,
        required_materials=req_lord,
        base_prices=BASE_PRICES,
        total_build_days=3,
        cash_cost=Money.from_whole(2296, MONEY_SCALE),
        city_market=market,
    )
    ev_lord_start = _enrich_initial_direct_buys(
        acct.pop_events(), round_index=1, city_id="quanzhou", pulled=pulled_lord
    )

    # CITY_TREASURY 繞過 100,000 閘門測試（僅用 tools 與餘料測試直購）
    p_tres, pulled_tres = mgr.start_workshop_project(
        round_index=1,
        owner_account=tres_acct,
        owner_warehouse=wh_city,
        ledger=ledger,
        buy_order_book=book,
        daily_consumption=daily,
        worker_class=ResidentClass.MIDDLE,
        max_workers=5,
        output_good_id="tools",
        full_output_qty=Quantity.from_whole(4, QTY_SCALE),
        full_input_demands=(),
        required_materials={"tools": Quantity.from_whole(12, QTY_SCALE)},
        base_prices=BASE_PRICES,
        total_build_days=2,
        cash_cost=Money.from_whole(200, MONEY_SCALE),
        city_market=market,
    )
    ev_tres_start = _enrich_initial_direct_buys(
        acct.pop_events(), round_index=1, city_id="quanzhou", pulled=pulled_tres
    )

    # Step 4：城市倉庫再進貨並以鎖定市價免稅直購補料（CITY_LORD -> CITY）
    wh_city.deposit_with_total_cost(
        "timber", Quantity.from_whole(5, QTY_SCALE), Money.from_whole(50, MONEY_SCALE)
    )
    wh_city.deposit_with_total_cost(
        "bricks", Quantity.from_whole(6, QTY_SCALE), Money.from_whole(84, MONEY_SCALE)
    )
    wh_city.deposit_with_total_cost(
        "tools", Quantity.from_whole(4, QTY_SCALE), Money.from_whole(184, MONEY_SCALE)
    )
    locked_prices = {
        "rice": Fraction(10),
        "timber": Fraction(33, 3),  # 非整數分數鎖價（11.0）＋測試小數
        "bricks": Fraction(43, 3),  # 14.333... 驗證 CITY_RECEIVES 向上進位
        "tools": Fraction(47, 1),
    }
    step4_res = mgr.pull_warehouse_surplus_for_waiting_projects(
        warehouses={wh_city.warehouse_id: wh_city},
        daily_consumption=daily,
        buy_order_book=book,
        round_index=2,
        ledger=ledger,
        city_account=city_acct,
        locked_market_prices=locked_prices,
    )
    ev_step4 = acct.pop_events()

    return {
        "p_lord_init": _project_json(p_lord),
        "pulled_lord": {g: q.raw for g, q in pulled_lord.items()},
        "ev_lord_start": ev_lord_start,
        "p_tres_init": _project_json(p_tres),
        "pulled_tres": {g: q.raw for g, q in pulled_tres.items()},
        "ev_tres_start": ev_tres_start,
        "locked_prices": {g: _big_pair(px) for g, px in locked_prices.items()},
        "step4_pulled_by_wh": {
            f"{wid.owner_type.value}:{wid.city_id}:{wid.owner_id}": {g: q.raw for g, q in gm.items()}
            for wid, gm in step4_res.items()
        },
        "ev_step4": ev_step4,
        "p_lord_after": _project_json(mgr.get_project(p_lord.project_id)),
        "p_tres_after": _project_json(mgr.get_project(p_tres.project_id)),
        "book_version_after": book.version,
        "balances_after": {
            "city": ledger.balance_of(city_acct).raw,
            "city_lord": ledger.balance_of(lord_acct).raw,
            "city_treasury": ledger.balance_of(tres_acct).raw,
            "gov": ledger.balance_of(gov_acct).raw,
        },
        "city_wh_after": {
            g: [wh_city.quantity_of(g).raw, wh_city.total_cost_of(g).raw, wh_city.accounting_cost_raw_of(g)]
            for g in ("timber", "bricks", "tools")
        },
    }


def build() -> dict[str, Any]:
    rules_raw, cfg = _rules_from_data()
    spec = _load_sample_ship_spec()
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "money_scale": MONEY_SCALE,
        "qty_scale": QTY_SCALE,
        "default_consumption": {g: _if_pair(f) for g, f in CONS_DEFAULT.items()},
        "base_prices": {g: _big_pair(p) for g, p in BASE_PRICES.items()},
        "housing_zone_quota": _build_housing_zone_section(),
        "rules_and_validation_errors": _build_rules_and_validation_section(rules_raw, cfg),
        "legacy_city_and_player_lifecycle": _build_legacy_lifecycle_section(cfg, spec),
        "four_account_split_mode": _build_four_account_split_section(cfg),
    }


def main() -> None:
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(build(), ensure_ascii=False, separators=(",", ":"))
    OUTPUT_PATH.write_text(text, encoding="utf-8")
    print(f"已寫出 {OUTPUT_PATH.name}（{len(text.encode('utf-8'))} 位元組）")


if __name__ == "__main__":
    main()
