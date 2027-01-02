"""Godot 移植專項 M4A 黃金檔產生器：船塢吃實體建材動態造船系統（shipbuilding.py）。

以 Python 凍結核心（l4d-accepted）為標準答案（Oracle），產出 godot/tests/golden/m4a_shipbuilding.json（緊湊 JSON，零浮點）：
- 動態讀取 data/ships.json、data/goods.json 與 data/economy_rules.json（全 8 種實船型、零寫死 ID）
- 三級船廠錨點（small 2/1、medium 3/2、large 5/3）、升級與降級攔截、吃水深淺與地域雙開關
- active_in_simulation 動態分流（未啟用軍械進 MARS_POOL 外包；模擬啟用後轉為實體消耗）
- 同 tick 暫停期 PENDING 100% 無損退單＋完整錯誤矩陣
- 步驟 9.5 三重禮讓（城市等料工地、當日步驟 6 新產出、5 天安全底倉）與船台／槽位釋放／排隊遞補
- 造船急單等待階梯追價（14 天寬限、每 7 天 +0.15 至 2.00）＋先轉貨幣進位再夾制天花板價驗證
- 完工淨利分帳、未開工分段退單（C < P 與 C > P 保底 0 退款）、領船補齊 min_crew 與 CapEx 重歸屬、全球貨物／錢包雙對帳
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, field
from fractions import Fraction
import json
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import _decimal, aid, load_pricing_inputs, profile_for
from scripts.godot_golden_m3a_hull_repair import acct_row
from scripts.godot_golden_m3b_fleet import FakeFleetAccounting, MONEY_SCALE, QTY_SCALE, ship_type_json
from silver_sim.accounting import AccountingEngine
from silver_sim.buy_orders import BuyOrderPurpose, PortBuyOrderBook
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    DraftClass,
    Fleet,
    FleetRegistry,
    Ship,
    ShipTypeSpec,
    verify_global_goods_conservation,
)
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import MARS_POOL_ACCOUNT, AccountId, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType, VoyageState
from silver_sim.settlement import InventoryConservationRecord, SettlementReport
from silver_sim.shipbuilding import (
    PortShipyardFacility,
    ShipbuildingCancellationReceipt,
    ShipbuildingClaimReceipt,
    ShipbuildingConfig,
    ShipbuildingManager,
    ShipbuildingOrder,
    ShipbuildingQuote,
    ShipbuildingTelemetry,
    ShipyardInspectionSnapshot,
    ShipyardTier,
    ShipyardTierSpec,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType
from silver_sim.world_data import load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4a_shipbuilding.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"
SHIPS_JSON_PATH = REPO_ROOT / "data" / "ships.json"
GOODS_JSON_PATH = REPO_ROOT / "data" / "goods.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
HULL_SCALE = 100

ERROR_NAMES = {
    "ValueError",
    "TypeError",
    "KeyError",
    "RuntimeError",
    "PermissionError",
    "ShipyardCapacityFullError",
    "ShipbuildingEligibilityError",
    "ShipbuildingCancellationError",
    "FleetOwnershipError",
    "FleetNotDockedError",
    "FleetNotDockedAtPortError",
    "FleetRepairInProgressError",
    "InsufficientFundsError",
}


class FakeShipbuildingAccounting(FakeFleetAccounting):
    """收集造船預付、直購、急單交付、軍械外包、分帳、退單與 CapEx 重歸屬全部事件。"""

    def record_shipyard_direct_material_buy(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_shipyard_direct_material_buy",
                "city_account": acct_row(kw["city_account"]),
                "buyer_account": acct_row(kw["buyer_account"]),
                "trade_amount_raw": kw["trade_amount_raw"],
                "city_cogs_raw": kw["city_cogs_raw"],
            }
        )

    def record_shipbuilding_prepayment(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_shipbuilding_prepayment",
                "buyer_account": acct_row(kw["buyer_account"]),
                "target_fleet_id": kw["target_fleet_id"],
                "dockyard_account": acct_row(kw["dockyard_account"]),
                "amount_raw": kw["amount_raw"],
            }
        )

    def record_shipbuilding_ordnance_cost(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_shipbuilding_ordnance_cost",
                "dockyard_account": acct_row(kw["dockyard_account"]),
                "cost_raw": kw["cost_raw"],
            }
        )

    def record_shipbuilding_margin_split(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_shipbuilding_margin_split",
                "dockyard_account": acct_row(kw["dockyard_account"]),
                "recipient_account": acct_row(kw["recipient_account"]),
                "amount_raw": kw["amount_raw"],
            }
        )

    def record_shipbuilding_cancellation(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_shipbuilding_cancellation",
                "buyer_account": acct_row(kw["buyer_account"]),
                "capex_fleet_id": kw["capex_fleet_id"],
                "dockyard_account": acct_row(kw["dockyard_account"]),
                "prepaid_raw": kw["prepaid_raw"],
                "refund_raw": kw["refund_raw"],
                "sunk_loss_raw": kw["sunk_loss_raw"],
            }
        )

    def reattribute_shipbuilding_capex_to_fleet(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "reattribute_shipbuilding_capex_to_fleet",
                "owner_account": acct_row(kw["owner_account"]),
                "from_fleet_id": kw["from_fleet_id"],
                "to_fleet_id": kw["to_fleet_id"],
                "amount_raw": kw["amount_raw"],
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


@dataclass
class _MockLighterageMgr:
    depths: dict[str, HarborDepth]

    def harbor_depth_of(self, port_id: str) -> HarborDepth:
        return self.depths[port_id]


@dataclass
class _MockCity:
    city_id: str
    market: CityMarket
    city_warehouse: Warehouse
    buy_order_book: PortBuyOrderBook
    accounting: FakeShipbuildingAccounting
    gathering_city_goods: set[str] = field(default_factory=set)
    shipbuilding_consumed_raw: dict[str, int] = field(default_factory=dict)
    pending_consumed_raw: dict[str, int] = field(default_factory=dict)
    current_round_for_events: int = 1

    def has_gathering_city_construction_for_good(self, good_id: str) -> bool:
        return good_id in self.gathering_city_goods

    def record_shipbuilding_consumed(self, good_id: str, qty_raw: int) -> None:
        if qty_raw > 0:
            self.shipbuilding_consumed_raw[good_id] = (
                self.shipbuilding_consumed_raw.get(good_id, 0) + qty_raw
            )
            self.pending_consumed_raw[good_id] = (
                self.pending_consumed_raw.get(good_id, 0) + qty_raw
            )
            if (
                self.accounting.events
                and self.accounting.events[-1].get("kind")
                == "record_shipyard_direct_material_buy"
            ):
                self.accounting.events[-1] = {
                    **self.accounting.events[-1],
                    "round": self.current_round_for_events,
                    "city_id": self.city_id,
                    "good_id": good_id,
                    "qty_raw": qty_raw,
                }


@dataclass
class _MockWorld:
    ledger: Ledger
    fleet_registry: FleetRegistry
    sea_chart: SeaChart
    accounting_engine: AccountingEngine
    cities: dict[str, _MockCity]
    harbor_lighterage_manager: _MockLighterageMgr
    hull_repair_manager: Any = None
    active_round_index: int = 1
    current_tick: int = 0

    def get_city(self, city_id: str) -> _MockCity:
        return self.cities[city_id]

    def set_round_tick(self, rnd: int, tick: int) -> None:
        self.active_round_index = rnd
        self.current_tick = tick
        for c in self.cities.values():
            c.current_round_for_events = rnd


def _make_sb_delivery_cb(
    mgr: ShipbuildingManager,
    world: _MockWorld,
    city: _MockCity,
    day: int,
) -> Callable[[str, str, Quantity, int], None]:
    def _cb(oid: str, g: str, q: Quantity, g_amt: int) -> None:
        mgr.receive_buy_order_delivery(
            order_id=oid,
            good_id=g,
            quantity=q,
            gross_amount_raw=g_amt,
            world=cast(Any, world),
            current_day=day,
        )
        city.record_shipbuilding_consumed(g, q.raw)

    return _cb


def _err_name(exc: BaseException) -> str:
    name = type(exc).__name__
    if name not in ERROR_NAMES:
        raise AssertionError(f"未預期的例外類別 {name}: {exc}")
    return name


def _cap(fn: Any) -> str:
    try:
        fn()
    except Exception as exc:  # noqa: BLE001
        return _err_name(exc)
    raise AssertionError("預期應拋出例外")


def _big_pair(f: Fraction) -> list[str]:
    return [str(f.numerator), str(f.denominator)]


def _if_pair(f: Fraction) -> list[int]:
    return [f.numerator, f.denominator]


def _load_real_world_specs() -> tuple[
    dict[str, Any],
    ShipbuildingConfig,
    dict[str, ShipTypeSpec],
    dict[str, dict[str, Fraction]],
    frozenset[str],
    dict[str, Fraction],
    dict[str, Fraction],
    FiveBandPriceModel,
]:
    bundle = load_world_data(REPO_ROOT / "data", validate=True)
    rules_all = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))
    sb_raw = rules_all["shipbuilding"]
    sailor_wage = _decimal(rules_all["shipping"]["sailor_wage_per_day"])
    assert sailor_wage is not None

    tiers = {
        ShipyardTier(tname): ShipyardTierSpec(
            tier=ShipyardTier(tname),
            max_active_orders=int(td["max_active_orders"]),
            slipways=int(td["slipways"]),
        )
        for tname, td in sb_raw["shipyard_tiers"].items()
    }
    cfg = ShipbuildingConfig(
        enabled=bool(sb_raw["enabled"]),
        enforce_warship_origin_region=bool(sb_raw["enforce_warship_origin_region"]),
        enforce_trade_ship_origin_region=bool(sb_raw["enforce_trade_ship_origin_region"]),
        unactivated_material_cost_multiplier=cast(
            Fraction, _decimal(sb_raw["unactivated_material_cost_multiplier"])
        ),
        city_safety_reserve_days=cast(Fraction, _decimal(sb_raw["city_safety_reserve_days"])),
        buy_order_price_multiplier=cast(Fraction, _decimal(sb_raw["buy_order_price_multiplier"])),
        buy_order_market_premium_multiplier=cast(
            Fraction, _decimal(sb_raw["buy_order_market_premium_multiplier"])
        ),
        buy_order_escalation_grace_days=int(sb_raw["buy_order_escalation_grace_days"]),
        buy_order_escalation_step_days=int(sb_raw["buy_order_escalation_step_days"]),
        buy_order_escalation_step_increment=cast(
            Fraction, _decimal(sb_raw["buy_order_escalation_step_increment"])
        ),
        buy_order_max_price_multiplier=cast(
            Fraction, _decimal(sb_raw["buy_order_max_price_multiplier"])
        ),
        buy_order_priority_rank=int(sb_raw["buy_order_priority_rank"]),
        max_concurrent_orders_per_trader=int(sb_raw["max_concurrent_orders_per_trader"]),
        max_concurrent_orders_per_fleet=int(sb_raw["max_concurrent_orders_per_fleet"]),
        order_seek_redirect_days=int(sb_raw["order_seek_redirect_days"]),
        pickup_overdue_redirect_days=int(sb_raw["pickup_overdue_redirect_days"]),
        long_gather_warning_days=int(sb_raw["long_gather_warning_days"]),
        default_shallow_shipyard_tier=ShipyardTier(sb_raw["default_shallow_shipyard_tier"]),
        default_deep_shipyard_tier=ShipyardTier(sb_raw["default_deep_shipyard_tier"]),
        shipyard_tiers=tiers,
    )

    ships_by_id: dict[str, ShipTypeSpec] = {}
    mats_by_id: dict[str, dict[str, Fraction]] = {}
    for st_data in sorted(bundle.ship_types, key=lambda x: x.ship_type_id):
        sp = st_data.to_spec(sailor_wage_per_day=sailor_wage)
        ships_by_id[sp.ship_type_id] = sp
        mats_by_id[sp.ship_type_id] = {
            gid: qty for gid, qty in sorted(st_data.build_materials.items())
        }

    rules_pricing, goods_list = load_pricing_inputs()
    goods_by_id = {g["good_id"]: g for g in goods_list}
    active_goods = frozenset(g.good_id for g in bundle.goods if g.active_in_simulation)
    base_prices: dict[str, Fraction] = {g.good_id: g.base_price for g in bundle.goods}
    profiles = {g.good_id: profile_for(goods_by_id[g.good_id], rules_pricing) for g in bundle.goods}
    price_model = FiveBandPriceModel(profiles)

    # 測試用日常消耗（涵蓋所有模擬啟用貨物）
    daily_cons: dict[str, Fraction] = {}
    for g in bundle.goods:
        if not g.active_in_simulation:
            daily_cons[g.good_id] = Fraction(0)
        elif g.good_id == "rice":
            daily_cons[g.good_id] = Fraction(10)
        elif g.good_id in ("timber", "cloth"):
            daily_cons[g.good_id] = Fraction(2)
        elif g.good_id in ("tools", "tung_oil", "hemp", "ore"):
            daily_cons[g.good_id] = Fraction(1)
        else:
            daily_cons[g.good_id] = Fraction(1, 2)

    return sb_raw, cfg, ships_by_id, mats_by_id, active_goods, base_prices, daily_cons, price_model


def _pick_ship_for(
    ships: dict[str, ShipTypeSpec],
    *,
    draft: DraftClass | None = None,
    has_unactivated: bool | None = None,
    mats: dict[str, dict[str, Fraction]],
    active_goods: frozenset[str],
    origin_region: str | None = None,
) -> str:
    for stid in sorted(ships.keys()):
        st = ships[stid]
        if not st.buildable or st.build_days < 1:
            continue
        if draft is not None and st.draft_class is not draft:
            continue
        if origin_region is not None and st.origin_region != origin_region:
            continue
        unact = any(g not in active_goods for g in mats[stid])
        if has_unactivated is not None and unact != has_unactivated:
            continue
        return stid
    raise AssertionError("找不到符合條件的船型")


def _quote_json(q: ShipbuildingQuote) -> dict[str, Any]:
    return {
        "port_id": q.port_id,
        "ship_type_id": q.ship_type_id,
        "eligible": q.eligible,
        "rejection_reason": q.rejection_reason,
        "prepaid_price_raw": q.prepaid_price.raw,
        "total_build_days": q.total_build_days,
        "physical_materials": [[g, qty.raw] for g, qty in q.physical_materials],
        "unactivated_materials": [[g, _big_pair(f)] for g, f in q.unactivated_materials],
        "estimated_ordnance_outsource_cost_raw": q.estimated_ordnance_outsource_cost.raw,
    }


def _snapshot_json(s: ShipyardInspectionSnapshot) -> dict[str, Any]:
    return {
        "port_id": s.port_id,
        "tier": s.tier.value,
        "harbor_depth": s.harbor_depth.value,
        "shipyard_regions": list(s.shipyard_regions),
        "max_active_orders": s.max_active_orders,
        "active_order_count": s.active_order_count,
        "free_order_slots": s.free_order_slots,
        "slipways": s.slipways,
        "building_count": s.building_count,
        "waiting_slipway_count": s.waiting_slipway_count,
        "ready_for_pickup_count": s.ready_for_pickup_count,
        "price_multiplier": _big_pair(s.price_multiplier),
        "speed_multiplier": _big_pair(s.speed_multiplier),
        "buildable_ship_type_ids": list(s.buildable_ship_type_ids),
    }


def _order_json(o: ShipbuildingOrder) -> dict[str, Any]:
    return {
        "order_id": o.order_id,
        "port_id": o.port_id,
        "buyer_account": acct_row(o.buyer_account),
        "target_fleet_id": o.target_fleet_id,
        "capex_bucket_fleet_id": o.capex_bucket_fleet_id,
        "ship_type_id": o.ship_type_id,
        "status": o.status.value,
        "prepaid_price_raw": o.prepaid_price_raw,
        "spent_material_cost_raw": o.spent_material_cost_raw,
        "ordnance_outsourcing_cost_raw": o.ordnance_outsourcing_cost_raw,
        "total_build_days": o.total_build_days,
        "remaining_build_days": o.remaining_build_days,
        "created_day": o.created_day,
        "created_tick": o.created_tick,
        "created_seq": o.created_seq,
        "activated_day": o.activated_day,
        "materials_ready_day": o.materials_ready_day,
        "started_building_day": o.started_building_day,
        "ready_day": o.ready_day,
        "claimed_day": o.claimed_day,
        "cancelled_day": o.cancelled_day,
        "physical_required_raw": dict(sorted(o.physical_required_raw.items())),
        "physical_received_raw": dict(sorted(o.physical_received_raw.items())),
        "physical_direct_buy_raw": dict(sorted(o.physical_direct_buy_raw.items())),
        "physical_buy_order_raw": dict(sorted(o.physical_buy_order_raw.items())),
        "buy_order_ids_by_good": dict(sorted(o.buy_order_ids_by_good.items())),
        "has_escalated_buy_order": o.has_escalated_buy_order,
        "ready_for_slipway_seq": o.ready_for_slipway_seq,
        "claimed_ship_id": o.claimed_ship_id,
        "claimed_fleet_id": o.claimed_fleet_id,
    }


def _cancel_receipt_json(r: ShipbuildingCancellationReceipt) -> dict[str, Any]:
    return {
        "order_id": r.order_id,
        "port_id": r.port_id,
        "buyer_account": acct_row(r.buyer_account),
        "prepaid_price_raw": r.prepaid_price.raw,
        "spent_material_cost_raw": r.spent_material_cost.raw,
        "refund_amount_raw": r.refund_amount.raw,
        "sunk_loss_amount_raw": r.sunk_loss_amount.raw,
        "cancelled_buy_order_ids": list(r.cancelled_buy_order_ids),
        "cancelled_day": r.cancelled_day,
    }


def _claim_receipt_json(r: ShipbuildingClaimReceipt) -> dict[str, Any]:
    return {
        "order_id": r.order_id,
        "port_id": r.port_id,
        "buyer_account": acct_row(r.buyer_account),
        "ship_id": r.ship_id,
        "ship_type_id": r.ship_type_id,
        "fleet_id": r.fleet_id,
        "created_new_fleet": r.created_new_fleet,
        "crew_assigned": r.crew_assigned,
        "claimed_day": r.claimed_day,
    }


def _tel_json(t: ShipbuildingTelemetry) -> dict[str, Any]:
    return {
        "stage0_seek_days": list(t.stage0_seek_days),
        "stage1_gather_days": list(t.stage1_gather_days),
        "stage2_slipway_wait_days": list(t.stage2_slipway_wait_days),
        "stage3_build_days": list(t.stage3_build_days),
        "stage4_pickup_days": list(t.stage4_pickup_days),
        "orders_placed_by_port": dict(sorted(t.orders_placed_by_port.items())),
        "orders_completed_by_port": dict(sorted(t.orders_completed_by_port.items())),
        "orders_claimed_by_port": dict(sorted(t.orders_claimed_by_port.items())),
        "orders_cancelled_by_port": dict(sorted(t.orders_cancelled_by_port.items())),
        "slot_full_rejections_by_port": dict(sorted(t.slot_full_rejections_by_port.items())),
        "slipway_occupied_days_by_port": dict(sorted(t.slipway_occupied_days_by_port.items())),
        "slipway_capacity_days_by_port": dict(sorted(t.slipway_capacity_days_by_port.items())),
        "revenue_by_port_raw": dict(sorted(t.revenue_by_port_raw.items())),
        "cogs_by_port_raw": dict(sorted(t.cogs_by_port_raw.items())),
        "ordnance_cost_by_port_raw": dict(sorted(t.ordnance_cost_by_port_raw.items())),
        "refunds_by_port_raw": dict(sorted(t.refunds_by_port_raw.items())),
        "direct_buy_by_port_good_raw": {
            f"{p}:{g}": v for (p, g), v in sorted(t.direct_buy_by_port_good_raw.items())
        },
        "buy_order_by_port_good_raw": {
            f"{p}:{g}": v for (p, g), v in sorted(t.buy_order_by_port_good_raw.items())
        },
        "demanded_by_good_raw": dict(sorted(t.demanded_by_good_raw.items())),
        "direct_buy_by_good_raw": dict(sorted(t.direct_buy_by_good_raw.items())),
        "buy_order_by_good_raw": dict(sorted(t.buy_order_by_good_raw.items())),
        "illegal_shipbuilding_violation_count": t.illegal_shipbuilding_violation_count,
        "escalated_orders_count": t.escalated_orders_count,
        "max_escalation_multiplier_reached": (
            None
            if t.max_escalation_multiplier_reached is None
            else _big_pair(t.max_escalation_multiplier_reached)
        ),
        "total_prepaid_raw": t.total_prepaid_raw,
        "total_refunded_raw": t.total_refunded_raw,
        "total_ordnance_outflow_raw": t.total_ordnance_outflow_raw,
        "total_direct_buy_outflow_raw": t.total_direct_buy_outflow_raw,
        "total_buy_order_outflow_raw": t.total_buy_order_outflow_raw,
        "total_margin_split_outflow_raw": t.total_margin_split_outflow_raw,
        "dockyard_wallet_expected_net_raw": t.dockyard_wallet_expected_net_raw,
    }


def _make_chart() -> SeaChart:
    return SeaChart(
        nodes=(
            SeaNode(node_id="quanzhou", node_type=SeaNodeType.PORT),
            SeaNode(node_id="naha", node_type=SeaNodeType.PORT),
        ),
        lanes=(
            SeaLane(from_node_id="quanzhou", to_node_id="naha", distance_cells=Fraction(6)),
            SeaLane(from_node_id="naha", to_node_id="quanzhou", distance_cells=Fraction(6)),
        ),
    )


def _setup_world_base(
    daily_cons: dict[str, Fraction],
    price_model: FiveBandPriceModel,
    ships: dict[str, ShipTypeSpec],
    *,
    init_qz_stocks: dict[str, int],
    init_nh_stocks: dict[str, int],
) -> tuple[_MockWorld, FakeShipbuildingAccounting]:
    ledger = Ledger(money_scale=MONEY_SCALE)
    acct = FakeShipbuildingAccounting()
    for a, w in (
        (aid("city", "quanzhou"), 200_000),
        (aid("city_treasury", "quanzhou_treasury"), 10_000),
        (aid("dockyard", "quanzhou_dockyard"), 50_000),
        (aid("city", "naha"), 100_000),
        (aid("city_treasury", "naha_treasury"), 5_000),
        (aid("dockyard", "naha_dockyard"), 50_000),
        (aid("gov", "ming"), 0),
        (aid("player", "p1"), 500_000),
        (aid("trader", "t1"), 500_000),
        (aid("trader", "t_carrier"), 100_000),
    ):
        ledger.register_account(a, Money.from_whole(w, MONEY_SCALE))

    def _mk_city(pid: str, stocks: dict[str, int]) -> _MockCity:
        wh = Warehouse(
            WarehouseId(WarehouseOwnerType.CITY, pid, pid),
            qty_scale=QTY_SCALE,
            money_scale=MONEY_SCALE,
        )
        for gid, whole in sorted(stocks.items()):
            if whole > 0:
                wh.initialize_cold_start(
                    gid, Quantity.from_whole(whole, QTY_SCALE), Money.from_whole(whole * 20, MONEY_SCALE)
                )
        mkt = CityMarket(
            city_id=pid,
            ledger=ledger,
            city_account=aid("city", pid),
            gov_account=aid("gov", "ming"),
            city_warehouse=wh,
            price_model=price_model,
            trade_tax_rate=Fraction(1, 20),
            daily_consumption=DailyConsumptionSnapshot.from_mapping(daily_cons),
            specialty_goods=frozenset({"tea", "silk"}),
            city_tax_account=aid("city_treasury", f"{pid}_treasury"),
            city_trade_tax_share=Fraction(1),
        )
        mkt.set_accounting_engine(cast(AccountingEngine, acct))
        book = PortBuyOrderBook(city_id=pid, qty_scale=QTY_SCALE)
        return _MockCity(pid, mkt, wh, book, acct)

    c_qz = _mk_city("quanzhou", init_qz_stocks)
    c_nh = _mk_city("naha", init_nh_stocks)
    chart = _make_chart()
    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    reg.set_accounting_engine(cast(AccountingEngine, acct))

    shallow_ship = _pick_ship_for(
        ships,
        draft=DraftClass.SHALLOW,
        mats={k: {} for k in ships},
        active_goods=frozenset(),
    )
    fl_p1 = reg.create_fleet(
        "fl_p1",
        owner_account=aid("player", "p1"),
        port_id="quanzhou",
        ships=(Ship("sh_p1_init", ships[shallow_ship], hull_scale=HULL_SCALE),),
        sea_chart=chart,
        arrived_tick=0,
    )
    fl_carrier = reg.create_fleet(
        "fl_carrier",
        owner_account=aid("trader", "t_carrier"),
        port_id="quanzhou",
        ships=(
            Ship("sh_car_1", ships[shallow_ship], hull_scale=HULL_SCALE),
            Ship("sh_car_2", ships[shallow_ship], hull_scale=HULL_SCALE),
        ),
        sea_chart=chart,
        arrived_tick=0,
    )
    del fl_p1, fl_carrier

    hlm = _MockLighterageMgr(
        {"quanzhou": HarborDepth.DEEP, "naha": HarborDepth.SHALLOW}
    )
    world = _MockWorld(
        ledger=ledger,
        fleet_registry=reg,
        sea_chart=chart,
        accounting_engine=cast(AccountingEngine, acct),
        cities={"quanzhou": c_qz, "naha": c_nh},
        harbor_lighterage_manager=hlm,
    )
    return world, acct


def _build_config_and_eligibility_section(
    sb_raw: dict[str, Any],
    cfg: ShipbuildingConfig,
    ships: dict[str, ShipTypeSpec],
    mats: dict[str, dict[str, Fraction]],
    active_goods: frozenset[str],
    base_prices: dict[str, Fraction],
) -> dict[str, Any]:
    bad_tier_err = _cap(
        lambda: ShipyardTierSpec(tier=ShipyardTier.SMALL, max_active_orders=1, slipways=2)
    )
    bad_cfg_max_err = _cap(
        lambda: ShipbuildingConfig(
            enabled=True,
            enforce_warship_origin_region=True,
            enforce_trade_ship_origin_region=False,
            unactivated_material_cost_multiplier=Fraction(1),
            city_safety_reserve_days=Fraction(5),
            buy_order_price_multiplier=Fraction(2),
            buy_order_market_premium_multiplier=Fraction(1),
            buy_order_escalation_grace_days=14,
            buy_order_escalation_step_days=7,
            buy_order_escalation_step_increment=Fraction(3, 20),
            buy_order_max_price_multiplier=Fraction(3, 2),  # < buy_order_price_multiplier
            buy_order_priority_rank=2,
            max_concurrent_orders_per_trader=1,
            max_concurrent_orders_per_fleet=1,
            order_seek_redirect_days=30,
            pickup_overdue_redirect_days=14,
            long_gather_warning_days=90,
            default_shallow_shipyard_tier=ShipyardTier.SMALL,
            default_deep_shipyard_tier=ShipyardTier.MEDIUM,
            shipyard_tiers=cfg.shipyard_tiers,
        )
    )
    bad_fac_share_err = _cap(
        lambda: PortShipyardFacility(
            port_id="quanzhou",
            tier=ShipyardTier.MEDIUM,
            shipyard_regions=frozenset({"fujian"}),
            owner_account=aid("dockyard", "quanzhou_dockyard"),
            city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
            gov_account=aid("gov", "ming"),
            price_multiplier=Fraction(1),
            speed_multiplier=Fraction(1),
            city_share=Fraction(1, 2),
            gov_share=Fraction(1, 2),
            mars_share=Fraction(1, 4),
            dockyard_share=Fraction(0),
        )
    )
    bad_fac_owner_err = _cap(
        lambda: PortShipyardFacility(
            port_id="quanzhou",
            tier=ShipyardTier.MEDIUM,
            shipyard_regions=frozenset({"fujian"}),
            owner_account=aid("trader", "t1"),
            city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
            gov_account=aid("gov", "ming"),
            price_multiplier=Fraction(1),
            speed_multiplier=Fraction(1),
            city_share=Fraction(0),
            gov_share=Fraction(0),
            mars_share=Fraction(0),
            dockyard_share=Fraction(1),
        )
    )

    fac_qz = PortShipyardFacility(
        port_id="quanzhou",
        tier=ShipyardTier.MEDIUM,
        shipyard_regions=frozenset({"fujian", "ming_coastal"}),
        owner_account=aid("dockyard", "quanzhou_dockyard"),
        city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(11, 10),
        speed_multiplier=Fraction(5, 4),
        city_share=Fraction(1, 5),
        gov_share=Fraction(1, 10),
        mars_share=Fraction(1, 10),
        dockyard_share=Fraction(3, 5),
    )
    fac_nh = PortShipyardFacility(
        port_id="naha",
        tier=ShipyardTier.SMALL,
        shipyard_regions=frozenset({"japan", "ming_coastal", "ryukyu"}),
        owner_account=aid("dockyard", "naha_dockyard"),
        city_treasury_account=aid("city_treasury", "naha_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1),
        speed_multiplier=Fraction(1),
        city_share=Fraction(0),
        gov_share=Fraction(0),
        mars_share=Fraction(0),
        dockyard_share=Fraction(1),
    )

    mgr_default = ShipbuildingManager(
        config=cfg,
        facilities={"quanzhou": fac_qz, "naha": fac_nh},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=active_goods,
        base_prices=base_prices,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )
    # 動態切換 active_in_simulation（全貨啟用）與 enforce_trade_ship_origin_region = True
    all_goods_active = frozenset(base_prices.keys())
    cfg_trade_strict = ShipbuildingConfig(
        enabled=cfg.enabled,
        enforce_warship_origin_region=True,
        enforce_trade_ship_origin_region=True,
        unactivated_material_cost_multiplier=cfg.unactivated_material_cost_multiplier,
        city_safety_reserve_days=cfg.city_safety_reserve_days,
        buy_order_price_multiplier=cfg.buy_order_price_multiplier,
        buy_order_market_premium_multiplier=cfg.buy_order_market_premium_multiplier,
        buy_order_escalation_grace_days=cfg.buy_order_escalation_grace_days,
        buy_order_escalation_step_days=cfg.buy_order_escalation_step_days,
        buy_order_escalation_step_increment=cfg.buy_order_escalation_step_increment,
        buy_order_max_price_multiplier=cfg.buy_order_max_price_multiplier,
        buy_order_priority_rank=cfg.buy_order_priority_rank,
        max_concurrent_orders_per_trader=cfg.max_concurrent_orders_per_trader,
        max_concurrent_orders_per_fleet=cfg.max_concurrent_orders_per_fleet,
        order_seek_redirect_days=cfg.order_seek_redirect_days,
        pickup_overdue_redirect_days=cfg.pickup_overdue_redirect_days,
        long_gather_warning_days=cfg.long_gather_warning_days,
        default_shallow_shipyard_tier=cfg.default_shallow_shipyard_tier,
        default_deep_shipyard_tier=cfg.default_deep_shipyard_tier,
        shipyard_tiers=cfg.shipyard_tiers,
    )
    fac_qz_copy = PortShipyardFacility(
        port_id="quanzhou",
        tier=ShipyardTier.SMALL,
        shipyard_regions=frozenset({"fujian", "ming_coastal"}),
        owner_account=aid("dockyard", "quanzhou_dockyard"),
        city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1),
        speed_multiplier=Fraction(1),
        city_share=Fraction(0),
        gov_share=Fraction(0),
        mars_share=Fraction(0),
        dockyard_share=Fraction(1),
    )
    mgr_all_active = ShipbuildingManager(
        config=cfg_trade_strict,
        facilities={"quanzhou": fac_qz_copy},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=all_goods_active,
        base_prices=base_prices,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )

    deep_armed = _pick_ship_for(
        ships, draft=DraftClass.DEEP, has_unactivated=True, mats=mats, active_goods=active_goods
    )
    quotes_default: dict[str, Any] = {}
    quotes_all_active: dict[str, Any] = {}
    for stid in sorted(ships.keys()):
        quotes_default[f"quanzhou:{stid}"] = _quote_json(
            mgr_default.quote_order("quanzhou", stid, harbor_depth=HarborDepth.DEEP)
        )
        quotes_default[f"naha:{stid}"] = _quote_json(
            mgr_default.quote_order("naha", stid, harbor_depth=HarborDepth.SHALLOW)
        )
        quotes_all_active[f"quanzhou:{stid}"] = _quote_json(
            mgr_all_active.quote_order("quanzhou", stid, harbor_depth=HarborDepth.DEEP)
        )

    # 測試 unknown_ship_type 与 upgrade_tier / downgrade error
    unk_elig = mgr_default.check_eligibility("quanzhou", "nonexistent_ship", harbor_depth=HarborDepth.DEEP)
    up_res = mgr_default.upgrade_tier("naha", ShipyardTier.LARGE)
    downgrade_err = _cap(lambda: mgr_default.upgrade_tier("naha", ShipyardTier.SMALL))
    snap_qz = _snapshot_json(mgr_default.inspect_shipyard("quanzhou", harbor_depth=HarborDepth.DEEP))
    snap_nh = _snapshot_json(mgr_default.inspect_shipyard("naha", harbor_depth=HarborDepth.SHALLOW))

    return {
        "errors": {
            "bad_tier_slipways": bad_tier_err,
            "bad_cfg_max_mult": bad_cfg_max_err,
            "bad_fac_share": bad_fac_share_err,
            "bad_fac_owner": bad_fac_owner_err,
            "downgrade_tier": downgrade_err,
        },
        "deep_armed_ship_id": deep_armed,
        "unknown_ship_elig": [unk_elig[0], unk_elig[1]],
        "upgraded_naha_tier": up_res.value,
        "phys_goods_default": list(mgr_default.physical_material_good_ids),
        "phys_goods_all_active": list(mgr_all_active.physical_material_good_ids),
        "inspect_quanzhou": snap_qz,
        "inspect_naha": snap_nh,
        "quotes_default": quotes_default,
        "quotes_all_active": quotes_all_active,
    }


def _build_pending_and_error_section(
    cfg: ShipbuildingConfig,
    ships: dict[str, ShipTypeSpec],
    mats: dict[str, dict[str, Fraction]],
    active_goods: frozenset[str],
    base_prices: dict[str, Fraction],
    daily_cons: dict[str, Fraction],
    price_model: FiveBandPriceModel,
) -> dict[str, Any]:
    world, acct = _setup_world_base(
        daily_cons, price_model, ships, init_qz_stocks={"rice": 100}, init_nh_stocks={"rice": 100}
    )
    fac_qz = PortShipyardFacility(
        port_id="quanzhou",
        tier=ShipyardTier.MEDIUM,
        shipyard_regions=frozenset({"fujian", "ming_coastal"}),
        owner_account=aid("dockyard", "quanzhou_dockyard"),
        city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1),
        speed_multiplier=Fraction(1),
        city_share=Fraction(0),
        gov_share=Fraction(0),
        mars_share=Fraction(0),
        dockyard_share=Fraction(1),
    )
    fac_nh = PortShipyardFacility(
        port_id="naha",
        tier=ShipyardTier.SMALL,
        shipyard_regions=frozenset({"japan", "ming_coastal", "ryukyu"}),
        owner_account=aid("dockyard", "naha_dockyard"),
        city_treasury_account=aid("city_treasury", "naha_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1),
        speed_multiplier=Fraction(1),
        city_share=Fraction(0),
        gov_share=Fraction(0),
        mars_share=Fraction(0),
        dockyard_share=Fraction(1),
    )
    from dataclasses import replace as _dc_replace

    cfg_conc1 = _dc_replace(cfg, max_concurrent_orders_per_trader=1)
    mgr = ShipbuildingManager(
        config=cfg_conc1,
        facilities={"quanzhou": fac_qz, "naha": fac_nh},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=active_goods,
        base_prices=base_prices,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )
    cfg_disabled = ShipbuildingConfig(
        enabled=False,
        enforce_warship_origin_region=True,
        enforce_trade_ship_origin_region=False,
        unactivated_material_cost_multiplier=cfg.unactivated_material_cost_multiplier,
        city_safety_reserve_days=cfg.city_safety_reserve_days,
        buy_order_price_multiplier=cfg.buy_order_price_multiplier,
        buy_order_market_premium_multiplier=cfg.buy_order_market_premium_multiplier,
        buy_order_escalation_grace_days=cfg.buy_order_escalation_grace_days,
        buy_order_escalation_step_days=cfg.buy_order_escalation_step_days,
        buy_order_escalation_step_increment=cfg.buy_order_escalation_step_increment,
        buy_order_max_price_multiplier=cfg.buy_order_max_price_multiplier,
        buy_order_priority_rank=cfg.buy_order_priority_rank,
        max_concurrent_orders_per_trader=cfg.max_concurrent_orders_per_trader,
        max_concurrent_orders_per_fleet=cfg.max_concurrent_orders_per_fleet,
        order_seek_redirect_days=cfg.order_seek_redirect_days,
        pickup_overdue_redirect_days=cfg.pickup_overdue_redirect_days,
        long_gather_warning_days=cfg.long_gather_warning_days,
        default_shallow_shipyard_tier=cfg.default_shallow_shipyard_tier,
        default_deep_shipyard_tier=cfg.default_deep_shipyard_tier,
        shipyard_tiers=cfg.shipyard_tiers,
    )
    mgr_off = ShipbuildingManager(
        config=cfg_disabled,
        facilities={"quanzhou": fac_qz},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=active_goods,
        base_prices=base_prices,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )

    shallow_trade = _pick_ship_for(
        ships, draft=DraftClass.SHALLOW, has_unactivated=False, mats=mats, active_goods=active_goods
    )
    deep_trade = _pick_ship_for(
        ships, draft=DraftClass.DEEP, has_unactivated=True, mats=mats, active_goods=active_goods
    )
    p1 = aid("player", "p1")
    t1 = aid("trader", "t1")

    world.set_round_tick(1, 5)
    p1_bal_before = world.ledger.balance_of(p1).raw
    o_pending = mgr.place_order(
        world=cast(Any, world),
        port_id="quanzhou",
        buyer_account=p1,
        ship_type_id=deep_trade,
        target_fleet_id="fl_p1",
    )
    ev_place = acct.pop_events()
    order_pending_snap = _order_json(o_pending)
    has_pend_before = mgr.has_pending_orders()
    slot_before = mgr.active_slot_count("quanzhou")

    errs = {
        "place_disabled": _cap(
            lambda: mgr_off.place_order(
                world=cast(Any, world),
                port_id="quanzhou",
                buyer_account=p1,
                ship_type_id=shallow_trade,
            )
        ),
        "place_bad_buyer": _cap(
            lambda: mgr.place_order(
                world=cast(Any, world),
                port_id="quanzhou",
                buyer_account=aid("city", "quanzhou"),
                ship_type_id=shallow_trade,
            )
        ),
        "place_unknown_port": _cap(
            lambda: mgr.place_order(
                world=cast(Any, world),
                port_id="missing_port",
                buyer_account=p1,
                ship_type_id=shallow_trade,
            )
        ),
        "place_unknown_ship": _cap(
            lambda: mgr.place_order(
                world=cast(Any, world),
                port_id="quanzhou",
                buyer_account=p1,
                ship_type_id="missing_ship",
            )
        ),
        "place_shallow_deep": _cap(
            lambda: mgr.place_order(
                world=cast(Any, world),
                port_id="naha",
                buyer_account=p1,
                ship_type_id=deep_trade,
            )
        ),
        "place_fleet_wrong_owner": _cap(
            lambda: mgr.place_order(
                world=cast(Any, world),
                port_id="quanzhou",
                buyer_account=p1,
                ship_type_id=shallow_trade,
                target_fleet_id="fl_carrier",
            )
        ),
        "place_fleet_cap": _cap(
            lambda: mgr.place_order(
                world=cast(Any, world),
                port_id="quanzhou",
                buyer_account=p1,
                ship_type_id=shallow_trade,
                target_fleet_id="fl_p1",
                max_ships_per_fleet=1,
            )
        ),
        "place_concurrent_trader": _cap(
            lambda: mgr.place_order(
                world=cast(Any, world),
                port_id="quanzhou",
                buyer_account=p1,
                ship_type_id=shallow_trade,
                enforce_concurrent_limits=True,
            )
        ),
        "cancel_non_player": _cap(
            lambda: mgr.cancel_player_order(
                world=cast(Any, world),
                order_id=o_pending.order_id,
                player_account=t1,
                round_index=1,
            )
        ),
    }

    # 測試 Naha small cap=2 滿槽拒絕
    o_nh_1 = mgr.place_order(
        world=cast(Any, world), port_id="naha", buyer_account=t1, ship_type_id=shallow_trade
    )
    o_nh_2 = mgr.place_order(
        world=cast(Any, world), port_id="naha", buyer_account=p1, ship_type_id=shallow_trade
    )
    errs["place_capacity_full"] = _cap(
        lambda: mgr.place_order(
            world=cast(Any, world), port_id="naha", buyer_account=t1, ship_type_id=shallow_trade
        )
    )
    acct.pop_events()

    # 同 tick 手滑取消 PENDING 單（100% 無損退款，火星池為 0）
    cancel_rcpt = mgr.cancel_player_order(
        world=cast(Any, world),
        order_id=o_pending.order_id,
        player_account=p1,
        round_index=1,
    )
    ev_cancel = acct.pop_events()

    # 再取消 o_nh_2 以確保無殘留金額差異並驗證 MARS_POOL == 0
    mgr.cancel_player_order(
        world=cast(Any, world),
        order_id=o_nh_2.order_id,
        player_account=p1,
        round_index=1,
    )
    acct.pop_events()
    del o_nh_1

    return {
        "shallow_ship_id": shallow_trade,
        "deep_ship_id": deep_trade,
        "p1_balance_before": p1_bal_before,
        "order_pending": order_pending_snap,
        "ev_place": ev_place,
        "has_pending_before_cancel": has_pend_before,
        "slot_count_before_cancel": slot_before,
        "errors": errs,
        "cancel_receipt": _cancel_receipt_json(cancel_rcpt),
        "ev_cancel": ev_cancel,
        "order_after_cancel": _order_json(mgr.get_order(o_pending.order_id)),
        "slot_count_after_cancel": mgr.active_slot_count("quanzhou"),
        "p1_balance_after_cancel": world.ledger.balance_of(p1).raw,
        "mars_balance_after_cancel": world.ledger.balance_of(MARS_POOL_ACCOUNT).raw,
        "telemetry": _tel_json(mgr.telemetry),
    }


def _build_full_lifecycle_section(
    cfg: ShipbuildingConfig,
    ships: dict[str, ShipTypeSpec],
    mats: dict[str, dict[str, Fraction]],
    active_goods: frozenset[str],
    base_prices: dict[str, Fraction],
    daily_cons: dict[str, Fraction],
    price_model: FiveBandPriceModel,
) -> dict[str, Any]:
    # 使用具有 frac base_price 的一顆額外測試貨與真實船型
    # 首先選擇一艘淺吃水（無軍械）與一艘深吃水（有軍械 cannons）真船
    shallow_ship = _pick_ship_for(
        ships, draft=DraftClass.SHALLOW, has_unactivated=False, mats=mats, active_goods=active_goods
    )
    deep_ship = _pick_ship_for(
        ships, draft=DraftClass.DEEP, has_unactivated=True, mats=mats, active_goods=active_goods
    )

    # 計算 5 天安全底倉外加初始備貨：
    # timber daily=2 -> 5 天底倉 = 10；預備 60 單位讓第 1 天先被施工單「禮讓」擋下，
    # 而 hemp/cloth/tools/tung_oil 可於直購或步驟 6 新產守護驗證
    world, acct = _setup_world_base(
        daily_cons,
        price_model,
        ships,
        init_qz_stocks={
            "rice": 100,
            "timber": 60,
            "cloth": 30,
            "tools": 6,  # safety=5 (5*1), 僅 1 surplus；但當日新產設 1 -> eligible=5 -> pull 0 (護欄 ②)
            "tung_oil": 60,
            "hemp": 60,
        },
        init_nh_stocks={"rice": 50},
    )
    fac_qz = PortShipyardFacility(
        port_id="quanzhou",
        tier=ShipyardTier.MEDIUM,  # max_active_orders=3, slipways=2
        shipyard_regions=frozenset({"fujian", "ming_coastal"}),
        owner_account=aid("dockyard", "quanzhou_dockyard"),
        city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1),
        speed_multiplier=Fraction(1),
        city_share=Fraction(1, 5),
        gov_share=Fraction(1, 10),
        mars_share=Fraction(1, 10),
        dockyard_share=Fraction(3, 5),
    )
    fac_nh = PortShipyardFacility(
        port_id="naha",
        tier=ShipyardTier.SMALL,
        shipyard_regions=frozenset({"japan", "ming_coastal", "ryukyu"}),
        owner_account=aid("dockyard", "naha_dockyard"),
        city_treasury_account=aid("city_treasury", "naha_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1),
        speed_multiplier=Fraction(1),
        city_share=Fraction(0),
        gov_share=Fraction(0),
        mars_share=Fraction(0),
        dockyard_share=Fraction(1),
    )

    # 測試追價「先轉貨幣進位再與 price_ceiling 取 min」：調整 tools 的 base_price 為 Fraction(31, 3) 並驗證進位
    # Wait：同時保留真實 base_prices，另在後面單獨加測一筆 frac_base_price 追價精確驗證！
    mgr = ShipbuildingManager(
        config=cfg,
        facilities={"quanzhou": fac_qz, "naha": fac_nh},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=active_goods,
        base_prices=base_prices,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )

    c_qz = world.cities["quanzhou"]
    # 護欄 ①：泉州存在等料城市建築單缺 timber，且掛了一張 CONSTRUCTION 急單
    c_qz.gathering_city_goods.add("timber")
    c_qz.buy_order_book.create_order(
        owner_account=aid("city", "quanzhou"),
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="h_city_1",
        good_id="timber",
        quantity=Quantity.from_whole(10, QTY_SCALE),
        max_unit_price=base_prices["timber"] * cfg.buy_order_price_multiplier,
        priority_rank=0,
        created_day=1,
        construction_kind="housing",
    )

    p1 = aid("player", "p1")
    t1 = aid("trader", "t1")

    world.set_round_tick(1, 2)
    # 下三單：o1（深吃水帶 cannons -> target_fleet_id="fl_p1"），o2（深吃水不指定目標船隊），o3（淺吃水）
    o1 = mgr.place_order(
        world=cast(Any, world),
        port_id="quanzhou",
        buyer_account=p1,
        ship_type_id=deep_ship,
        target_fleet_id="fl_p1",
        approved_day=0,
    )
    o2 = mgr.place_order(
        world=cast(Any, world),
        port_id="quanzhou",
        buyer_account=p1,
        ship_type_id=deep_ship,
    )
    o3 = mgr.place_order(
        world=cast(Any, world),
        port_id="quanzhou",
        buyer_account=t1,
        ship_type_id=shallow_ship,
    )
    ev_place_3 = acct.pop_events()
    o1_init_snap = _order_json(o1)
    o2_init_snap = _order_json(o2)
    o3_init_snap = _order_json(o3)

    # 激活 PENDING -> GATHERING_MATERIALS（timber 被城建禮讓而掛出 SHIPBUILDING 急單）
    activated_ids = mgr.activate_pending_orders(cast(Any, world), current_day=1, current_tick=2)
    ev_activate = acct.pop_events()
    consumed_activate = dict(sorted(c_qz.pending_consumed_raw.items()))
    c_qz.pending_consumed_raw.clear()

    # Day 1 步驟 9.5：帶入步驟 6 新產 tools=1（護欄 ② 擋下 tools 直購，保持等料狀態）
    qz_wh_id = c_qz.city_warehouse.warehouse_id
    from types import SimpleNamespace
    settle_day1 = SimpleNamespace(
        inventory_conservation=(
            InventoryConservationRecord(
                warehouse_id=qz_wh_id,
                good_id="tools",
                start_stock=Quantity.from_whole(5, QTY_SCALE),
                resident_used=Quantity.zero(QTY_SCALE),
                workshop_inputs=Quantity.zero(QTY_SCALE),
                construction_used=Quantity.zero(QTY_SCALE),
                new_output=Quantity.from_whole(1, QTY_SCALE),
                end_stock=Quantity.from_whole(6, QTY_SCALE),
            ),
        ),
    )
    world.set_round_tick(1, 24)
    mgr.run_daily_settlement_step(
        cast(Any, world),
        day_index=1,
        pre_step9_by_city={"quanzhou": cast(Any, SimpleNamespace(settlement=settle_day1))},
    )
    ev_day1_s95 = acct.pop_events()
    o1_tools_after_d1_yield = o1.remaining_material_raw("tools")
    c_qz.pending_consumed_raw.clear()

    # 第 2 天起解除 timber 城建遮罩並於無新產情況下執行等待階梯追價（一直跑到 day 24）
    # 但先把 o2 與 o3 的急單給齊，讓 o2, o3 先齊料搶佔 2 座船台，逼出 WAITING_SLIPWAY 排隊！
    # 先讓 o1 卡在缺少 timber，把 o2/o3 缺的實體料補滿 -> o2, o3 上 2 座船台
    fl_car = world.fleet_registry.get_fleet("fl_carrier")
    for gid in ("timber", "cloth", "tools", "tung_oil", "hemp"):
        fl_car.cargo_hold.deposit_with_total_cost(
            gid, Quantity.from_whole(500, QTY_SCALE), Money.from_whole(500 * 20, MONEY_SCALE), loaded_tick=0
        )

    def _deliver_all_except_o1_timber(day: int) -> list[dict[str, Any]]:
        for ord_obj in (o2, o3):
            for gid in sorted(ord_obj.physical_required_raw.keys()):
                rem = ord_obj.remaining_material_raw(gid)
                bo_id = ord_obj.buy_order_ids_by_good.get(gid)
                if rem > 0 and bo_id is not None:
                    c_qz.buy_order_book.execute_fleet_delivery_to_order(
                        order_id=bo_id,
                        fleet=fl_car,
                        market=c_qz.market,
                        round_index=day,
                        quantity=Quantity(raw=rem, scale=QTY_SCALE),
                        on_shipbuilding_delivery=_make_sb_delivery_cb(mgr, world, c_qz, day),
                    )
        return acct.pop_events()

    world.set_round_tick(2, 26)
    ev_deliver_o2_o3 = _deliver_all_except_o1_timber(2)
    c_qz.pending_consumed_raw.clear()

    # 同時把 o1 非 timber 料補齊，僅留 timber 卡住等待追價（直到第 23 天，steps = 2：1.15 -> 1.45）
    # 而城建 timber 急單在全過程中必須保持 1.15 原價不被造船追價污染
    for gid in sorted(o1.physical_required_raw.keys()):
        if gid == "timber":
            continue
        rem = o1.remaining_material_raw(gid)
        bo_id = o1.buy_order_ids_by_good.get(gid)
        if rem > 0 and bo_id is not None:
            c_qz.buy_order_book.execute_fleet_delivery_to_order(
                order_id=bo_id,
                fleet=fl_car,
                market=c_qz.market,
                round_index=2,
                quantity=Quantity(raw=rem, scale=QTY_SCALE),
                on_shipbuilding_delivery=_make_sb_delivery_cb(mgr, world, c_qz, 2),
            )
    ev_deliver_o1_nontimber = acct.pop_events()
    c_qz.pending_consumed_raw.clear()

    # 驗證第 2～23 天 step 9.5 推進（o2, o3 陸續推進／完工，o1 等待 timber 並於 Day 16 與 Day 23 追價）
    escalation_trace: dict[str, Any] = {}
    day_events_trace: dict[str, Any] = {}
    for d in range(2, 24):
        world.set_round_tick(d, d * 24)
        mgr.run_daily_settlement_step(cast(Any, world), day_index=d, pre_step9_by_city={})
        d_evs = acct.pop_events()
        if d in (15, 16, 18, 23):
            bo_o1_t = c_qz.buy_order_book.get_order(o1.buy_order_ids_by_good["timber"])
            bo_const_t = c_qz.buy_order_book.get_order("pbo_quanzhou_000001")
            escalation_trace[str(d)] = {
                "o1_timber_max_px": _big_pair(bo_o1_t.max_unit_price),
                "const_timber_max_px": _big_pair(bo_const_t.max_unit_price),
                "o2_status": o2.status.value,
                "o3_status": o3.status.value,
                "o3_ready_day": o3.ready_day,
            }
        if d_evs:
            day_events_trace[str(d)] = d_evs

    # Day 24：補齊 o1 的 timber -> 立馬上船台 BUILDING + 扣付軍械外包給 MARS_POOL！
    world.set_round_tick(24, 24 * 24 + 5)
    c_qz.gathering_city_goods.clear()
    bo_o1_timber_id = o1.buy_order_ids_by_good["timber"]
    rem_t = o1.remaining_material_raw("timber")
    c_qz.buy_order_book.execute_fleet_delivery_to_order(
        order_id=bo_o1_timber_id,
        fleet=fl_car,
        market=c_qz.market,
        round_index=24,
        quantity=Quantity(raw=rem_t, scale=QTY_SCALE),
        on_shipbuilding_delivery=_make_sb_delivery_cb(mgr, world, c_qz, 24),
    )
    ev_o1_enter_building = acct.pop_events()
    c_qz.pending_consumed_raw.clear()
    cancel_building_error = _cap(
        lambda: mgr.cancel_player_order(
            world=cast(Any, world),
            order_id=o1.order_id,
            player_account=p1,
            round_index=24,
        )
    )

    # 推進直到 o1 與 o2 全部完工轉 READY_FOR_PICKUP（確認完工釋放船台與淨利分帳）
    finish_evs: list[dict[str, Any]] = []
    cur_d = 24
    while o1.status.value != "ready_for_pickup" or o2.status.value != "ready_for_pickup":
        world.set_round_tick(cur_d, cur_d * 24 + 24)
        mgr.run_daily_settlement_step(cast(Any, world), day_index=cur_d, pre_step9_by_city={})
        finish_evs.extend(acct.pop_events())
        cur_d += 1

    snap_after_ready = _snapshot_json(mgr.inspect_shipyard("quanzhou", harbor_depth=HarborDepth.DEEP))

    # 非法領船測試（錯業主、航行中、錯港口 -> 違規計數 = 3；修船中不累加違規計數）
    fl_sailing = world.fleet_registry.create_fleet(
        "fl_p1_sail",
        owner_account=p1,
        port_id="quanzhou",
        ships=(Ship("sh_p1_s", ships[shallow_ship], hull_scale=HULL_SCALE),),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    fl_sailing.start_voyage(
        VoyageState.start(
            world.sea_chart.shortest_route("quanzhou", "naha"),
            departed_tick=cur_d * 24,
            speed_cells_per_tick=fl_sailing.speed_cells_per_tick,
            min_voyage_ticks=1,
        )
    )
    fl_wrong_port = world.fleet_registry.create_fleet(
        "fl_p1_nh",
        owner_account=p1,
        port_id="naha",
        ships=(Ship("sh_p1_nh", ships[shallow_ship], hull_scale=HULL_SCALE),),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    fl_repairing = world.fleet_registry.create_fleet(
        "fl_p1_rep",
        owner_account=p1,
        port_id="quanzhou",
        ships=(Ship("sh_p1_rep", ships[shallow_ship], hull_scale=HULL_SCALE),),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    fl_repairing.set_dock_timing_state(arrived_tick=0, repair_complete_tick=cur_d * 24 + 50, min_depart_tick_floor=0)
    del fl_wrong_port

    claim_errors = {
        "claim_wrong_owner": _cap(
            lambda: mgr.claim_order(
                world=cast(Any, world),
                order_id=o1.order_id,
                claimant_account=p1,
                target_fleet_id="fl_carrier",
                current_day=cur_d,
                current_tick=cur_d * 24 + 1,
            )
        ),
        "claim_not_docked": _cap(
            lambda: mgr.claim_order(
                world=cast(Any, world),
                order_id=o1.order_id,
                claimant_account=p1,
                target_fleet_id="fl_p1_sail",
                current_day=cur_d,
                current_tick=cur_d * 24 + 1,
            )
        ),
        "claim_wrong_port": _cap(
            lambda: mgr.claim_order(
                world=cast(Any, world),
                order_id=o1.order_id,
                claimant_account=p1,
                target_fleet_id="fl_p1_nh",
                current_day=cur_d,
                current_tick=cur_d * 24 + 1,
            )
        ),
        "claim_repairing": _cap(
            lambda: mgr.claim_order(
                world=cast(Any, world),
                order_id=o1.order_id,
                claimant_account=p1,
                target_fleet_id="fl_p1_rep",
                current_day=cur_d,
                current_tick=cur_d * 24 + 1,
            )
        ),
    }

    # 合法領船：o1 併入原 target_fleet_id="fl_p1"（無 reattribute）；o2 領船成立新船隊（觸發 reattribute）
    claim_o1 = mgr.claim_order(
        world=cast(Any, world),
        order_id=o1.order_id,
        claimant_account=p1,
        target_fleet_id="fl_p1",
        current_day=cur_d,
        current_tick=cur_d * 24 + 1,
    )
    ev_claim_o1 = acct.pop_events()

    claim_o2 = mgr.claim_order(
        world=cast(Any, world),
        order_id=o2.order_id,
        claimant_account=p1,
        new_fleet_id="fl_p1_new",
        current_day=cur_d,
        current_tick=cur_d * 24 + 1,
        home_port_id="quanzhou",
    )
    ev_claim_o2 = acct.pop_events()

    # 額外追價先轉貨幣進位（round-before-ceiling）與天花板夾制雙重驗證（以 Fraction(31, 3) 單價貨）
    custom_bp = dict(base_prices)
    custom_bp["timber"] = Fraction(31, 3)  # 10.3333... * 1.30 = 13.4333 -> CITY_RECEIVES ceil = 13.44 (1344 raw)
    world_esc, acct_esc = _setup_world_base(
        daily_cons, price_model, ships, init_qz_stocks={"rice": 100}, init_nh_stocks={"rice": 100}
    )
    mgr_esc = ShipbuildingManager(
        config=cfg,
        facilities={"quanzhou": fac_nh.__class__(
            port_id="quanzhou",
            tier=ShipyardTier.SMALL,
            shipyard_regions=frozenset({"fujian", "ming_coastal"}),
            owner_account=aid("dockyard", "quanzhou_dockyard"),
            city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
            gov_account=aid("gov", "ming"),
            price_multiplier=Fraction(1),
            speed_multiplier=Fraction(1),
            city_share=Fraction(0),
            gov_share=Fraction(0),
            mars_share=Fraction(0),
            dockyard_share=Fraction(1),
        )},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=active_goods,
        base_prices=custom_bp,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )
    world_esc.set_round_tick(1, 2)
    o_esc = mgr_esc.place_order(
        world=cast(Any, world_esc), port_id="quanzhou", buyer_account=p1, ship_type_id=shallow_ship
    )
    mgr_esc.activate_pending_orders(cast(Any, world_esc), current_day=1, current_tick=2)
    acct_esc.pop_events()
    world_esc.set_round_tick(16, 16 * 24)
    mgr_esc.run_daily_settlement_step(cast(Any, world_esc), day_index=16, pre_step9_by_city={})
    bo_esc_16 = world_esc.cities["quanzhou"].buy_order_book.get_order(o_esc.buy_order_ids_by_good["timber"])
    world_esc.set_round_tick(51, 51 * 24)
    mgr_esc.run_daily_settlement_step(cast(Any, world_esc), day_index=51, pre_step9_by_city={})
    bo_esc_51 = world_esc.cities["quanzhou"].buy_order_book.get_order(o_esc.buy_order_ids_by_good["timber"])

    return {
        "shallow_ship_id": shallow_ship,
        "deep_ship_id": deep_ship,
        "o1_init": o1_init_snap,
        "o2_init": o2_init_snap,
        "o3_init": o3_init_snap,
        "ev_place_3": ev_place_3,
        "activated_ids": list(activated_ids),
        "ev_activate": ev_activate,
        "consumed_activate": consumed_activate,
        "o1_tools_after_d1_yield": o1_tools_after_d1_yield,
        "ev_day1_s95": ev_day1_s95,
        "ev_deliver_o2_o3": ev_deliver_o2_o3,
        "ev_deliver_o1_nontimber": ev_deliver_o1_nontimber,
        "escalation_trace": escalation_trace,
        "day_events_trace": day_events_trace,
        "ev_o1_enter_building": ev_o1_enter_building,
        "cancel_building_error": cancel_building_error,
        "finish_day": cur_d,
        "finish_evs": finish_evs,
        "snap_after_ready": snap_after_ready,
        "claim_errors": claim_errors,
        "claim_o1": _claim_receipt_json(claim_o1),
        "ev_claim_o1": ev_claim_o1,
        "claim_o2": _claim_receipt_json(claim_o2),
        "ev_claim_o2": ev_claim_o2,
        "o1_final": _order_json(o1),
        "o2_final": _order_json(o2),
        "o3_final": _order_json(o3),
        "fl_p1_ship_ids": [s.ship_id for s in world.fleet_registry.get_fleet("fl_p1").ships],
        "fl_p1_new_ship_ids": [s.ship_id for s in world.fleet_registry.get_fleet("fl_p1_new").ships],
        "round_before_ceiling_proof": {
            "day16_timber_max_px": _big_pair(bo_esc_16.max_unit_price),
            "day51_timber_max_px": _big_pair(bo_esc_51.max_unit_price),
        },
        "balances_after": {
            "p1": world.ledger.balance_of(p1).raw,
            "dockyard_qz": world.ledger.balance_of(aid("dockyard", "quanzhou_dockyard")).raw,
            "treasury_qz": world.ledger.balance_of(aid("city_treasury", "quanzhou_treasury")).raw,
            "gov": world.ledger.balance_of(aid("gov", "ming")).raw,
            "mars": world.ledger.balance_of(MARS_POOL_ACCOUNT).raw,
        },
        "telemetry": _tel_json(mgr.telemetry),
    }


def _build_cancel_and_conservation_section(
    cfg: ShipbuildingConfig,
    ships: dict[str, ShipTypeSpec],
    mats: dict[str, dict[str, Fraction]],
    active_goods: frozenset[str],
    base_prices: dict[str, Fraction],
    daily_cons: dict[str, Fraction],
    price_model: FiveBandPriceModel,
) -> dict[str, Any]:
    shallow_ship = _pick_ship_for(
        ships, draft=DraftClass.SHALLOW, has_unactivated=False, mats=mats, active_goods=active_goods
    )
    world, acct = _setup_world_base(
        daily_cons,
        price_model,
        ships,
        init_qz_stocks={"rice": 100, "timber": 30},  # safety=10 -> 20 timber direct-bought (<40 req)
        init_nh_stocks={"rice": 100},
    )
    fac_qz = PortShipyardFacility(
        port_id="quanzhou",
        tier=ShipyardTier.LARGE,
        shipyard_regions=frozenset({"fujian", "ming_coastal"}),
        owner_account=aid("dockyard", "quanzhou_dockyard"),
        city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1),
        speed_multiplier=Fraction(1),
        city_share=Fraction(0),
        gov_share=Fraction(0),
        mars_share=Fraction(0),
        dockyard_share=Fraction(1),
    )
    mgr = ShipbuildingManager(
        config=cfg,
        facilities={"quanzhou": fac_qz},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=active_goods,
        base_prices=base_prices,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )
    c_qz = world.cities["quanzhou"]
    fl_car = world.fleet_registry.get_fleet("fl_carrier")
    fl_car.cargo_hold.deposit_with_total_cost(
        "hemp", Quantity.from_whole(10, QTY_SCALE), Money.from_whole(120, MONEY_SCALE), loaded_tick=0
    )

    # 記錄初盤全世界庫存快照
    all_whs = [c_qz.city_warehouse, world.cities["naha"].city_warehouse]
    all_fleets = list(world.fleet_registry.list_fleets())
    before_totals = {
        gid: qty.raw
        for gid, qty in sorted(
            {
                g: sum(
                    (
                        [w.quantity_of(g) for w in all_whs]
                        + [f.cargo_hold.quantity_of(g) for f in all_fleets]
                    ),
                    Quantity.zero(QTY_SCALE),
                )
                for g in ("rice", "timber", "hemp")
            }.items()
        )
        if qty.raw > 0
    }

    p1 = aid("player", "p1")
    dock_qz = aid("dockyard", "quanzhou_dockyard")
    dock_init = world.ledger.balance_of(dock_qz).raw

    world.set_round_tick(1, 2)
    o_a = mgr.place_order(
        world=cast(Any, world),
        port_id="quanzhou",
        buyer_account=p1,
        ship_type_id=shallow_ship,
        target_fleet_id="fl_p1",
    )
    mgr.activate_pending_orders(cast(Any, world), current_day=1, current_tick=2)
    ev_a_act = acct.pop_events()

    # 商船再交貨 5 單位 hemp 讓 C > 0 並保持仍在籌料中
    bo_hemp_id = o_a.buy_order_ids_by_good["hemp"]
    c_qz.buy_order_book.execute_fleet_delivery_to_order(
        order_id=bo_hemp_id,
        fleet=fl_car,
        market=c_qz.market,
        round_index=1,
        quantity=Quantity.from_whole(5, QTY_SCALE),
        on_shipbuilding_delivery=_make_sb_delivery_cb(mgr, world, c_qz, 1),
    )
    ev_a_deliv = acct.pop_events()

    # Case A：C < P 部分退款退單
    rcpt_cancel_a = mgr.cancel_player_order(
        world=cast(Any, world),
        order_id=o_a.order_id,
        player_account=p1,
        round_index=1,
    )
    ev_a_cancel = acct.pop_events()

    # Case B：極端情境 C > P 退單（以極高市價直購耗材超過預付價 -> R = 0, L = P）
    # 直接利用價格極低的船廠 multiplier 1/100 讓 prepaid < spent_material_cost
    fac_cheap = PortShipyardFacility(
        port_id="quanzhou",
        tier=ShipyardTier.LARGE,
        shipyard_regions=frozenset({"fujian", "ming_coastal"}),
        owner_account=dock_qz,
        city_treasury_account=aid("city_treasury", "quanzhou_treasury"),
        gov_account=aid("gov", "ming"),
        price_multiplier=Fraction(1, 50),
        speed_multiplier=Fraction(1),
        city_share=Fraction(0),
        gov_share=Fraction(0),
        mars_share=Fraction(0),
        dockyard_share=Fraction(1),
    )
    mgr_b = ShipbuildingManager(
        config=cfg,
        facilities={"quanzhou": fac_cheap},
        ship_types=ships,
        build_materials_by_ship_type=mats,
        active_goods=active_goods,
        base_prices=base_prices,
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        hull_scale=HULL_SCALE,
    )
    c_qz.city_warehouse.deposit_with_total_cost(
        "timber", Quantity.from_whole(40, QTY_SCALE), Money.from_whole(400, MONEY_SCALE)
    )
    before_b_timber_add = 40 * QTY_SCALE
    world.set_round_tick(2, 30)
    o_b = mgr_b.place_order(
        world=cast(Any, world), port_id="quanzhou", buyer_account=p1, ship_type_id=shallow_ship
    )
    mgr_b.activate_pending_orders(cast(Any, world), current_day=2, current_tick=30)
    ev_b_act = acct.pop_events()
    rcpt_cancel_b = mgr_b.cancel_player_order(
        world=cast(Any, world), order_id=o_b.order_id, player_account=p1, round_index=2
    )
    ev_b_cancel = acct.pop_events()

    after_totals = {
        gid: qty.raw
        for gid, qty in sorted(
            {
                g: sum(
                    (
                        [w.quantity_of(g) for w in all_whs]
                        + [f.cargo_hold.quantity_of(g) for f in all_fleets]
                    ),
                    Quantity.zero(QTY_SCALE),
                )
                for g in ("rice", "timber", "hemp")
            }.items()
        )
        if qty.raw > 0
    }
    cons_report = verify_global_goods_conservation(
        before_totals={
            g: Quantity(raw=v, scale=QTY_SCALE) for g, v in before_totals.items()
        },
        after_totals={g: Quantity(raw=v, scale=QTY_SCALE) for g, v in after_totals.items()},
        qty_scale=QTY_SCALE,
        produced={"timber": Quantity(raw=before_b_timber_add, scale=QTY_SCALE)},
        shipbuilding_consumed={
            g: Quantity(raw=v, scale=QTY_SCALE)
            for g, v in c_qz.shipbuilding_consumed_raw.items()
        },
    )
    assert all(rec.imbalance.raw == 0 for rec in cons_report.records)

    dock_actual_net = world.ledger.balance_of(dock_qz).raw - dock_init
    dock_expected_net = (
        mgr.telemetry.dockyard_wallet_expected_net_raw
        + mgr_b.telemetry.dockyard_wallet_expected_net_raw
    )
    assert dock_actual_net == dock_expected_net

    return {
        "shallow_ship_id": shallow_ship,
        "ev_a_act": ev_a_act,
        "ev_a_deliv": ev_a_deliv,
        "cancel_a_receipt": _cancel_receipt_json(rcpt_cancel_a),
        "ev_a_cancel": ev_a_cancel,
        "book_empty_after_a": c_qz.buy_order_book.is_empty(),
        "ev_b_act": ev_b_act,
        "cancel_b_receipt": _cancel_receipt_json(rcpt_cancel_b),
        "ev_b_cancel": ev_b_cancel,
        "before_totals": before_totals,
        "after_totals": after_totals,
        "produced_raw": {"timber": before_b_timber_add},
        "shipbuilding_consumed_raw": dict(sorted(c_qz.shipbuilding_consumed_raw.items())),
        "dockyard_actual_net_raw": dock_actual_net,
        "dockyard_expected_net_raw": dock_expected_net,
    }


def build() -> dict[str, Any]:
    (
        sb_raw,
        cfg,
        ships,
        mats,
        active_goods,
        base_prices,
        daily_cons,
        price_model,
    ) = _load_real_world_specs()
    active_goods_no_ordnance = active_goods - frozenset({"weapons", "cannons"})
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "money_scale": MONEY_SCALE,
        "qty_scale": QTY_SCALE,
        "hull_scale": HULL_SCALE,
        "shipbuilding_rules": sb_raw,
        "daily_consumption": {g: _if_pair(f) for g, f in sorted(daily_cons.items())},
        "config_facility_and_eligibility": _build_config_and_eligibility_section(
            sb_raw, cfg, ships, mats, active_goods_no_ordnance, base_prices
        ),
        "pending_and_same_tick_cancel": _build_pending_and_error_section(
            cfg, ships, mats, active_goods_no_ordnance, base_prices, daily_cons, price_model
        ),
        "full_lifecycle_step95_escalation_and_claim": _build_full_lifecycle_section(
            cfg, ships, mats, active_goods_no_ordnance, base_prices, daily_cons, price_model
        ),
        "mid_gathering_partial_cancel_and_conservation": _build_cancel_and_conservation_section(
            cfg, ships, mats, active_goods_no_ordnance, base_prices, daily_cons, price_model
        ),
    }


def main() -> None:
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(build(), ensure_ascii=False, separators=(",", ":"))
    OUTPUT_PATH.write_text(text, encoding="utf-8")
    print(f"已寫出 {OUTPUT_PATH.name}（{len(text.encode('utf-8'))} 位元組）")


if __name__ == "__main__":
    main()
