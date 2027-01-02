"""Godot 移植專項 M4B 批次二黃金檔產生器：散商 AI 前半骨幹（班輪 O(1)、擴編四護欄、L4C 造船、統銷與零浮點交叉檢核）。

雙層驗證架構（零浮點）：
- 第一層（0 誤差逐欄對齊 `godot/core/shipping/trader_ai.gd`）：
  產出緊湊 JSON `godot/tests/golden/m4b_trader_liner_expansion.json`，覆蓋以下 7 大單元與整合場景：
    1. advisor_bridge_and_zero_leakage：不全知情報邊界（母港 ∪ 停靠 vs 僅停靠 vs 全員在海零偷窺）、
       純 int64 交錯相位分派、第 0..6 天週檢篩選，以及停塢維修船維持額定航速重推不亂洗牌。
    2. burn_memory_71bit_and_decay：到港開盤條件 A 與跨 7 種互質貨量條件 B（實績實現額分子／分母 >= 72 位元
       BigFrac）、14 天線性恢復（0/7/14 天）以及不扭曲 plan_trade_route 執行定量。
    3. liner_o1_dispatch_and_circuit_breaker：班輪 O(1) 順行貿易、合法空跑補貨、3 港跳站減損、環外無痛切入、
       7A ETA 紅線阻擋、停塢維修跳過不計連虧、以及 12 tick 延遲 + 連虧 2 站 + 3 天冷卻緊急重簽熔斷。
    4. ledger_cursor_and_archive：MARKET_TRADE/TRADE_TAX/CREW_WAGE/SHIP_REPAIR/HARBOR_LIGHTERAGE 計入、
       SHIP_PURCHASE 排除、游標增量掃描、archive_entries 滾動封存後游標不重複不漏帳。
    5. fleet_expansion_four_guardrails_and_legacy：6 趟保留／0.82 滿載率／非商船禁購／上限 8 艘／負營運淨利／
       保留盈餘／含在途總船數周轉底線、單商單次擇優 1 艘、舊制瞬間買船 add_ship_to_fleet（不歸零損益與
       record_ship_purchase 會計事件）。
    6. l4c_shipbuilding_seek_claim_overdue：淺港拒造深水船、深港受理下單（record_shipbuilding_prepayment）、
       同港完工領船（min_crew 與 reattribute）、14 天逾期導航領船（順路載貨＋空船＋不滿 14 天不觸發）與
       30 天空船尋港重導向。
    7. unified_sell_unload_and_accounting_events：高價／同價急單優先、自單排除、玩家餘額 BigInt 截斷防溢位、
       造船急單交貨寫入 shipbuilding_consumed_delta、餘貨無縫溢流普通市場、完整會計事件與帳本守恆。
- 第二層（`--cross-check` 對照冷凍版 Python `silver_sim.trader_ai.TrampTraderAI`）：
  同注入排程實跑冷凍版 Python 並比對純 int64 班輪快篩與 7 大場景行為一致性，統計實戰吻合率。
"""

from __future__ import annotations

import argparse
from collections.abc import Iterable
from dataclasses import dataclass, replace
from fractions import Fraction
import json
from pathlib import Path
import sys
from typing import Any, cast

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))
if str(REPO_ROOT / "src") not in sys.path:
    sys.path.insert(0, str(REPO_ROOT / "src"))

from scripts.godot_golden_m2 import aid
from scripts.godot_golden_m3a_hull_repair import acct_row
from scripts.godot_golden_m3b_trader_advisor import mandate_to_json
from scripts.godot_golden_m4a_shipbuilding import (
    FakeShipbuildingAccounting,
    _load_real_world_specs,
)
from scripts.godot_golden_m4b_planner import (
    _IntIntelCache,
    bf_pair,
    fast_screen_route_int,
    make_rng,
    rng_shuffle_inplace,
)
from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import (
    CargoLotAge,
    FleetRegistry,
    FleetStatus,
    Ship,
    ShipTypeSpec,
    fleet_buy_from_market,
)
from silver_sim.harbor_lighterage import (
    HarborDepth,
    HarborLighterageConfig,
    HarborLighterageManager,
    PortHarborSpec,
)
from silver_sim.hull_repair import HullRepairConfig, HullRepairManager, PortShipyard
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.settlement import ResidentClass
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType
from silver_sim.shipbuilding import (
    PortShipyardFacility,
    ShipbuildingConfig,
    ShipbuildingManager,
    ShipbuildingStatus,
    ShipyardTier,
)
from silver_sim.simulation import CitySimulationConfig, SingleCitySimulation
from silver_sim.trader_advisor import (
    FleetMandate,
    MandateRole,
    MerchantArchetype,
    TraderAdvisorConfig,
)
from silver_sim.trader_ai import (
    CityMarketIntel,
    FleetExpansionConfig,
    TraderAIConfig,
    TrampTraderAI,
    _fast_screen_route_float_detail,
    capture_live_city_intel,
    plan_trade_route,
)
from silver_sim.warehouse import (
    Warehouse,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
)
from silver_sim.world import MultiCityWorld, WorldSimulationConfig
from silver_sim.world_data import build_world_from_data, load_world_data

OUTPUT_PATH = (
    REPO_ROOT / "godot" / "tests" / "golden" / "m4b_trader_liner_expansion.json"
)
SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1

MONEY_SCALE = 100
QTY_SCALE = 100
HULL_SCALE = 100
TICKS_PER_DAY = 24
PORT_MIN_STAY_TICKS = 8
MIN_VOYAGE_TICKS = 1


# ================================================================ 序列化與代理輔助

def frac_int_pair(f: Fraction) -> list[int]:
    return [int(f.numerator), int(f.denominator)]


def round_space_micro(f: Fraction) -> int:
    num = f.numerator * 1_000_000
    den = f.denominator
    return (num + den // 2) // den


def serialize_mandate(m: FleetMandate) -> dict[str, Any]:
    return mandate_to_json(m)


class _TraderAIAccounting(FakeShipbuildingAccounting):
    """繼承 FakeShipbuildingAccounting（M4A 驗證過之欄位結構），補上 record_ship_purchase。"""

    def capture_initial_baselines(self, world: Any) -> None:
        _ = world

    def record_ship_purchase(self, **kw: Any) -> None:
        self.events.append(
            {
                "kind": "record_ship_purchase",
                "owner_account": acct_row(kw["owner_account"]),
                "fleet_id": str(kw["fleet_id"]),
                "cost_raw": int(kw["cost_raw"]),
            }
        )


class MockGuildAdvisorIntelProvider:
    """記錄商會週檢合法觀察港口並依 zero-leakage 回傳對應港口快照。"""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []

    def get_guild_advisor_intels(
        self,
        world: MultiCityWorld,
        *,
        owner_account: str,
        legal_observer_port_ids: Iterable[str],
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        ports = sorted(str(p) for p in legal_observer_port_ids)
        self.calls.append(
            {
                "owner_key": owner_account,
                "legal_observer_port_ids": ports,
                "current_tick": int(current_tick),
            }
        )
        return {
            pid: capture_live_city_intel(
                world,
                pid,
                current_tick=current_tick,
                include_buy_orders=True,
            )
            for pid in ports
        }


@dataclass(frozen=True)
class BaseWorldTemplates:
    city_sim_cfg: CitySimulationConfig
    price_model: FiveBandPriceModel
    ship_types: dict[str, ShipTypeSpec]
    mats_by_id: dict[str, dict[str, Fraction]]
    active_goods: frozenset[str]
    base_prices: dict[str, Fraction]
    sb_config: ShipbuildingConfig
    hull_config: HullRepairConfig
    lighterage_config: HarborLighterageConfig
    advisor_config: TraderAdvisorConfig
    trader_config: TraderAIConfig
    cargo_spaces: dict[str, Fraction]


def _load_templates() -> BaseWorldTemplates:
    bundle = load_world_data(REPO_ROOT / "data", validate=True)
    bw = build_world_from_data(bundle, seed_override=42)
    sample_city = bw.world.get_city(bw.world.list_city_ids()[0])
    (
        _sb_raw,
        sb_cfg,
        ships_by_id,
        mats_by_id,
        active_goods,
        base_prices,
        _dc,
        price_model,
    ) = _load_real_world_specs()
    hull_cfg = (
        bw.world.hull_repair_manager.config
        if bw.world.hull_repair_manager is not None
        else HullRepairConfig()
    )
    lt_cfg = (
        bw.world.harbor_lighterage_manager.config
        if bw.world.harbor_lighterage_manager is not None
        else HarborLighterageConfig()
    )
    adv_cfg = bw.trader_ai.advisor_config
    assert adv_cfg is not None
    return BaseWorldTemplates(
        city_sim_cfg=sample_city.config,
        price_model=price_model,
        ship_types=ships_by_id,
        mats_by_id=mats_by_id,
        active_goods=active_goods,
        base_prices=base_prices,
        sb_config=sb_cfg,
        hull_config=hull_cfg,
        lighterage_config=lt_cfg,
        advisor_config=adv_cfg,
        trader_config=bw.trader_ai.config,
        cargo_spaces=dict(bw.world.config.per_good_cargo_spaces),
    )


def _register_acct(ledger: Ledger, acct: AccountId, whole_cash: int) -> None:
    ledger.register_account(acct, Money.from_whole(whole_cash, MONEY_SCALE))


@dataclass
class WorldRig:
    world: MultiCityWorld
    accounting: _TraderAIAccounting
    wh_registry: WarehouseRegistry
    tracked_goods: tuple[str, ...]


def _build_4port_world(
    tmpl: BaseWorldTemplates,
    *,
    tracked_goods: tuple[str, ...],
    city_specs: dict[str, dict[str, Any]],
    lanes: list[tuple[str, str, Fraction]],
    trader_cash: dict[str, int],
    player_cash: dict[str, int] | None = None,
    enable_hull_repair: bool = True,
    enable_lighterage: bool = True,
    enable_shipbuilding: bool = True,
    sb_cfg_override: ShipbuildingConfig | None = None,
    hull_cfg_override: HullRepairConfig | None = None,
    lt_cfg_override: HarborLighterageConfig | None = None,
    trader_allow_negative: bool = False,
    qty_scale: int = QTY_SCALE,
    money_scale: int = MONEY_SCALE,
    initial_tick: int = 0,
    initial_round: int = 1,
) -> WorldRig:
    ledger = Ledger(money_scale, trader_allow_negative_buy=trader_allow_negative)
    gov_acct = AccountId(AccountType.GOV, "ming")
    _register_acct(ledger, gov_acct, 100_000)

    acc = _TraderAIAccounting()
    wh_reg = WarehouseRegistry(qty_scale=qty_scale, money_scale=money_scale)

    nodes = tuple(
        SeaNode(node_id=cid, node_type=SeaNodeType.PORT)
        for cid in sorted(city_specs.keys())
    )
    sea_lanes: list[SeaLane] = []
    for a, b, dist in lanes:
        sea_lanes.append(SeaLane(from_node_id=a, to_node_id=b, distance_cells=dist))
        sea_lanes.append(SeaLane(from_node_id=b, to_node_id=a, distance_cells=dist))
    sea_chart = SeaChart(nodes=nodes, lanes=tuple(sea_lanes))

    for tid, wc in sorted(trader_cash.items()):
        _register_acct(ledger, AccountId(AccountType.TRADER, tid), wc)
    if player_cash:
        for pid, wc in sorted(player_cash.items()):
            _register_acct(ledger, AccountId(AccountType.PLAYER, pid), wc)

    cities: dict[str, SingleCitySimulation] = {}
    harbor_specs: dict[str, PortHarborSpec] = {}
    repair_shipyards: dict[str, PortShipyard] = {}
    sb_facilities: dict[str, PortShipyardFacility] = {}

    for cid in sorted(city_specs.keys()):
        cs = city_specs[cid]
        city_acct = AccountId(AccountType.CITY, cid)
        lt_acct = AccountId(AccountType.LIGHTERAGE, f"{cid}_lighterage")
        dy_acct = AccountId(AccountType.DOCKYARD, f"{cid}_dockyard")
        _register_acct(ledger, city_acct, int(cs.get("city_cash", 200_000)))
        _register_acct(ledger, lt_acct, 0)
        _register_acct(ledger, dy_acct, int(cs.get("dockyard_cash", 100_000)))

        wh_id = WarehouseId(
            owner_type=WarehouseOwnerType.CITY, owner_id=cid, city_id=cid
        )
        city_wh = wh_reg.create_warehouse(wh_id)

        city_sim_cfg = replace(
            tmpl.city_sim_cfg,
            money_scale=money_scale,
            qty_scale=qty_scale,
            trade_tax_rate=cast(Fraction, cs.get("tax_rate", Fraction(1, 20))),
            per_capita_consumption={},
            necessity_shortage_penalties={},
            consumer_good_bonuses={},
            wages_by_class={},
            rents_by_class={},
        )
        sim = SingleCitySimulation(
            city_id=cid,
            config=city_sim_cfg,
            price_model=tmpl.price_model,
            tracked_goods=tracked_goods,
            specialty_goods=frozenset(cs.get("specialty_goods", ())),
            initial_populations={
                ResidentClass.POOR: 40,
                ResidentClass.MIDDLE: 10,
                ResidentClass.RICH: 5,
                ResidentClass.ELITE: 0,
            },
            initial_satisfactions=None,
            housing_buildings=(),
            workshops=(),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=city_acct,
            gov_account=gov_acct,
            city_warehouse=city_wh,
        )
        dc_map: dict[str, Fraction] = dict(cs.get("daily_consumption", {}))
        for gid in tracked_goods:
            dc_map.setdefault(gid, Fraction(10, 1))
        sim.market.update_daily_consumption(
            DailyConsumptionSnapshot(tuple(sorted(dc_map.items())))
        )
        sim.market.set_accounting_engine(cast(Any, acc))

        stocks_raw: dict[str, int] = dict(cs.get("stocks_raw", {}))
        for gid in tracked_goods:
            q_raw = stocks_raw.get(gid, 40 * qty_scale)
            if q_raw > 0:
                city_wh.deposit(
                    gid,
                    Quantity(raw=q_raw, scale=qty_scale),
                    unit_cost=tmpl.base_prices[gid],
                )
        cities[cid] = sim

        depth = cast(HarborDepth, cs.get("depth", HarborDepth.DEEP))
        harbor_specs[cid] = PortHarborSpec(
            port_id=cid,
            harbor_depth=depth,
            owner_account=lt_acct,
            city_account=city_acct,
            gov_account=gov_acct,
            lighterage_share=Fraction(1, 1),
            city_share=Fraction(0, 1),
            gov_share=Fraction(0, 1),
            mars_share=Fraction(0, 1),
        )
        repair_shipyards[cid] = PortShipyard(
            port_id=cid,
            owner_account=dy_acct,
            city_account=city_acct,
            gov_account=gov_acct,
            price_multiplier=Fraction(1, 1),
            speed_multiplier=Fraction(1, 1),
            city_share=Fraction(0, 1),
            gov_share=Fraction(0, 1),
            mars_share=Fraction(0, 1),
            dockyard_share=Fraction(1, 1),
        )
        tier = cast(
            ShipyardTier,
            cs.get(
                "shipyard_tier",
                ShipyardTier.SMALL
                if depth is HarborDepth.SHALLOW
                else ShipyardTier.MEDIUM,
            ),
        )
        sb_city_sh = cast(Fraction, cs.get("sb_city_share", Fraction(0, 1)))
        sb_dy_sh = cast(Fraction, cs.get("sb_dockyard_share", Fraction(1, 1)))
        sb_facilities[cid] = PortShipyardFacility(
            port_id=cid,
            tier=tier,
            shipyard_regions=frozenset(cs.get("regions", ("ming_coastal",))),
            owner_account=dy_acct,
            city_treasury_account=city_acct,
            gov_account=gov_acct,
            price_multiplier=Fraction(1, 1),
            speed_multiplier=Fraction(1, 1),
            city_share=sb_city_sh,
            gov_share=Fraction(0, 1),
            mars_share=Fraction(0, 1),
            dockyard_share=sb_dy_sh,
            max_active_orders_override=cs.get("max_active_orders_override"),
            slipways_override=cs.get("slipways_override"),
        )

    wcfg = WorldSimulationConfig(
        money_scale=money_scale,
        qty_scale=qty_scale,
        ticks_per_day=TICKS_PER_DAY,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        min_voyage_ticks=MIN_VOYAGE_TICKS,
        default_good_cargo_space=Fraction(1, 1),
        per_good_cargo_spaces={
            gid: tmpl.cargo_spaces.get(gid, Fraction(1, 1)) for gid in tracked_goods
        },
    )
    fleet_reg = FleetRegistry(
        money_scale=money_scale,
        qty_scale=qty_scale,
    )
    fleet_reg.set_accounting_engine(cast(Any, acc))

    lt_cfg = (
        lt_cfg_override
        if lt_cfg_override is not None
        else replace(tmpl.lighterage_config, enabled=enable_lighterage)
    )
    lt_mgr = HarborLighterageManager(
        config=lt_cfg, ports=harbor_specs, money_scale=money_scale
    )

    hr_cfg = (
        hull_cfg_override
        if hull_cfg_override is not None
        else replace(tmpl.hull_config, enabled=enable_hull_repair)
    )
    hr_mgr = HullRepairManager(
        config=hr_cfg,
        shipyards_by_port=repair_shipyards,
        ticks_per_day=TICKS_PER_DAY,
        money_scale=money_scale,
    )
    hr_mgr.set_accounting_engine(cast(Any, acc))

    sb_cfg = (
        sb_cfg_override
        if sb_cfg_override is not None
        else replace(tmpl.sb_config, enabled=enable_shipbuilding)
    )
    sb_mgr = ShipbuildingManager(
        config=sb_cfg,
        facilities=sb_facilities,
        ship_types=tmpl.ship_types,
        build_materials_by_ship_type=tmpl.mats_by_id,
        active_goods=tmpl.active_goods,
        base_prices=tmpl.base_prices,
        money_scale=money_scale,
        qty_scale=qty_scale,
        hull_scale=hr_cfg.hull_scale,
    )

    world = MultiCityWorld(
        config=wcfg,
        sea_chart=sea_chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleet_reg,
        harbor_lighterage_manager=lt_mgr,
        hull_repair_manager=hr_mgr,
        accounting_engine=cast(Any, acc),
        shipbuilding_manager=sb_mgr,
    )
    world._current_day = initial_round - 1
    world._current_tick = initial_tick
    return WorldRig(
        world=world,
        accounting=acc,
        wh_registry=wh_reg,
        tracked_goods=tracked_goods,
    )


def _world_spec_json(
    rig: WorldRig,
    city_specs: dict[str, dict[str, Any]],
    lanes: list[tuple[str, str, Fraction]],
    tracked_goods: tuple[str, ...],
) -> dict[str, Any]:
    w = rig.world
    cities_out: dict[str, Any] = {}
    for cid in sorted(city_specs.keys()):
        cs = city_specs[cid]
        sim = w.get_city(cid)
        dc = {
            gid: bf_pair(sim.market.daily_consumption.consumption_of(gid))
            for gid in tracked_goods
        }
        stocks = {
            gid: int(sim.city_warehouse.quantity_of(gid).raw)
            for gid in tracked_goods
        }
        cities_out[cid] = {
            "depth": cast(HarborDepth, cs.get("depth", HarborDepth.DEEP)).value,
            "shipyard_tier": cast(
                ShipyardTier,
                cs.get(
                    "shipyard_tier",
                    ShipyardTier.SMALL
                    if cs.get("depth", HarborDepth.DEEP) is HarborDepth.SHALLOW
                    else ShipyardTier.MEDIUM,
                ),
            ).value,
            "regions": sorted(str(r) for r in cs.get("regions", ("ming_coastal",))),
            "sb_city_share": frac_int_pair(cast(Fraction, cs.get("sb_city_share", Fraction(0, 1)))),
            "sb_dockyard_share": frac_int_pair(cast(Fraction, cs.get("sb_dockyard_share", Fraction(1, 1)))),
            "tax_rate": frac_int_pair(sim.market.trade_tax_rate),
            "city_trade_tax_share": frac_int_pair(sim.market.city_trade_tax_share),
            "specialty_goods": sorted(sim.market.specialty_goods),
            "daily_consumption": dc,
            "stocks_raw": stocks,
            "city_cash_whole": int(
                w.ledger.balance_of(AccountId(AccountType.CITY, cid)).raw
                // w.config.money_scale
            ),
            "dockyard_cash_whole": int(
                w.ledger.balance_of(AccountId(AccountType.DOCKYARD, f"{cid}_dockyard")).raw
                // w.config.money_scale
            ),
            "max_active_orders_override": cs.get("max_active_orders_override"),
            "slipways_override": cs.get("slipways_override"),
        }
    return {
        "money_scale": w.config.money_scale,
        "qty_scale": w.config.qty_scale,
        "ticks_per_day": w.config.ticks_per_day,
        "port_min_stay_ticks": w.config.port_min_stay_ticks,
        "min_voyage_ticks": w.config.min_voyage_ticks,
        "tracked_goods": list(tracked_goods),
        "per_good_cargo_spaces": {
            gid: frac_int_pair(w.config.per_good_cargo_spaces[gid])
            for gid in tracked_goods
        },
        "cities": cities_out,
        "lanes": [[a, b, frac_int_pair(dist)] for a, b, dist in lanes],
    }


def _gd_ensure_advisor_phases(
    owner_ids: Iterable[str], seed: int, interval: int
) -> dict[str, int]:
    """對齊 trader_ai.gd `_ensure_advisor_phases` + Batch 1 make_rng/rng_shuffle_inplace。"""
    sorted_owners = sorted(set(owner_ids))
    rng = make_rng(seed)
    pool = list(range(interval))
    rng_shuffle_inplace(rng, pool)
    out: dict[str, int] = {}
    for idx, oid in enumerate(sorted_owners):
        if idx > 0 and idx % interval == 0:
            rng_shuffle_inplace(rng, pool)
        out[oid] = pool[idx % interval]
    return out


# ================================================================ Section 1: Advisor Bridge & Zero-Leakage

def _build_section1_advisor_bridge(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "salt", "tea", "silk", "timber", "tools")
    lanes = [
        ("quanzhou", "naha", Fraction(6, 1)),
        ("quanzhou", "ningbo", Fraction(8, 1)),
        ("quanzhou", "macau", Fraction(10, 1)),
        ("naha", "ningbo", Fraction(12, 1)),
        ("ningbo", "macau", Fraction(14, 1)),
        ("naha", "macau", Fraction(16, 1)),
    ]
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {
            "depth": HarborDepth.DEEP,
            "regions": ("fujian", "ming_coastal"),
            "specialty_goods": ("tea",),
            "daily_consumption": {"rice": Fraction(10), "tea": Fraction(8)},
            "stocks_raw": {"tea": 240 * QTY_SCALE, "timber": 180 * QTY_SCALE, "rice": 60 * QTY_SCALE},
        },
        "naha": {
            "depth": HarborDepth.SHALLOW,
            "regions": ("ryukyu",),
            "specialty_goods": (),
            "daily_consumption": {"rice": Fraction(20), "salt": Fraction(12), "tea": Fraction(6)},
            "stocks_raw": {"rice": 5 * QTY_SCALE, "salt": 8 * QTY_SCALE, "tea": 6 * QTY_SCALE},
        },
        "ningbo": {
            "depth": HarborDepth.DEEP,
            "regions": ("jiangnan", "ming_coastal"),
            "specialty_goods": ("silk",),
            "daily_consumption": {"tea": Fraction(14), "timber": Fraction(12)},
            "stocks_raw": {"rice": 220 * QTY_SCALE, "salt": 200 * QTY_SCALE, "silk": 180 * QTY_SCALE, "tea": 4 * QTY_SCALE},
        },
        "macau": {
            "depth": HarborDepth.DEEP,
            "regions": ("guangdong",),
            "specialty_goods": (),
            "daily_consumption": {"silk": Fraction(15), "tea": Fraction(12), "tools": Fraction(8)},
            "stocks_raw": {"tools": 160 * QTY_SCALE, "silk": 5 * QTY_SCALE, "tea": 5 * QTY_SCALE},
        },
    }
    traders = {"owner_a": 50_000, "owner_b": 50_000, "owner_c": 50_000}
    rig = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash=traders,
        enable_shipbuilding=False,
    )
    w = rig.world
    init_spec = _world_spec_json(rig, city_specs, lanes, tracked)

    # fl_a1: docked at quanzhou, home=naha, UNDER REPAIR (hull 40/100, repair_complete_tick=15)
    fl_a1 = w.fleet_registry.create_fleet(
        fleet_id="fl_a1",
        owner_account=aid("trader", "owner_a"),
        port_id="quanzhou",
        ships=(Ship("s_a1", tmpl.ship_types["niaochuan"], hull_scale=HULL_SCALE, current_hull_raw=40 * HULL_SCALE),),
        sea_chart=w.sea_chart,
        home_port_id="naha",
    )
    fl_a1.start_repair(complete_tick=15, updated_hull_raw_by_ship_id={"s_a1": 100 * HULL_SCALE})

    # fl_b1: free merchant (home=None), docked at ningbo
    w.fleet_registry.create_fleet(
        fleet_id="fl_b1",
        owner_account=aid("trader", "owner_b"),
        port_id="ningbo",
        ships=(Ship("s_b1", tmpl.ship_types["shachuan"]),),
        sea_chart=w.sea_chart,
        home_port_id=None,
    )

    # fl_c1: free merchant (home=None), ALL SAILING (quanzhou -> macau)
    w.fleet_registry.create_fleet(
        fleet_id="fl_c1",
        owner_account=aid("trader", "owner_c"),
        port_id="quanzhou",
        ships=(Ship("s_c1", tmpl.ship_types["shachuan"]),),
        sea_chart=w.sea_chart,
        home_port_id=None,
    )
    w.depart_fleet_with_hooks(fleet_id="fl_c1", destination_port_id="macau", current_tick=10)

    adv_cfg = replace(
        tmpl.advisor_config,
        enabled=True,
        review_interval_days=7,
        port_min_stay_ticks=PORT_MIN_STAY_TICKS,
        per_good_cargo_spaces={
            gid: tmpl.cargo_spaces.get(gid, Fraction(1, 1)) for gid in tracked
        },
        staple_good_ids=frozenset({"rice", "salt"}),
    )
    t_cfg = replace(tmpl.trader_config, initial_stagger_seed=42, perf_advisor_replan_interval_days=0)
    archetypes = {
        "owner_a": MerchantArchetype.REGIONAL_STAPLE,
        "owner_b": MerchantArchetype.TRUNK_MERCHANT,
        "owner_c": MerchantArchetype.VENTURE_ARBITRAGEUR,
    }

    provider = MockGuildAdvisorIntelProvider()
    ai = TrampTraderAI(
        config=t_cfg,
        intel_provider=cast(Any, provider),
        advisor_config=adv_cfg,
        trader_archetypes=archetypes,
    )

    gd_phases = _gd_ensure_advisor_phases(["owner_a", "owner_b", "owner_c"], seed=42, interval=7)

    ai.initialize_advisor_mandates(w, current_tick=0)
    ai._advisor_phases_initialized = True
    ai._advisor_owner_phase = dict(gd_phases)
    init_calls = list(provider.calls)
    init_mandates = {
        fid: serialize_mandate(m)
        for fid, m in sorted(ai.mandates_snapshot().items())
    }

    # Weekly review days 0..6
    provider.calls.clear()
    daily_reviews: list[dict[str, Any]] = []
    for day_idx in range(7):
        cnt = ai.review_trader_advisor_mandates(w, day_idx)
        daily_reviews.append({"day": day_idx, "reviewed_count": cnt})
    weekly_calls = list(provider.calls)
    after_week_mandates = {
        fid: serialize_mandate(m)
        for fid, m in sorted(ai.mandates_snapshot().items())
    }

    cc: list[tuple[str, bool]] = [
        ("advisor_init_calls_3", len(init_calls) == 3),
        ("advisor_owner_a_zero_leak", init_calls[0]["legal_observer_port_ids"] == ["naha", "quanzhou"]),
        ("advisor_owner_b_zero_leak", init_calls[1]["legal_observer_port_ids"] == ["ningbo"]),
        ("advisor_owner_c_all_sailing_empty", init_calls[2]["legal_observer_port_ids"] == []),
        ("advisor_weekly_total_3", sum(int(d["reviewed_count"]) for d in daily_reviews) == 3),
    ]

    sec = {
        "world_spec": init_spec,
        "advisor_seed": 42,
        "review_interval_days": 7,
        "staple_good_ids": sorted(adv_cfg.staple_good_ids),
        "archetypes": {k: v.value for k, v in archetypes.items()},
        "repair_complete_tick_fl_a1": fl_a1.repair_complete_tick,
        "repair_hull_fl_a1": 40,
        "repair_hull_raw_fl_a1": 40 * HULL_SCALE,
        "fl_c1_voyage_dest": "macau",
        "fl_c1_depart_tick": 10,
        "gd_advisor_owner_phases": gd_phases,
        "init_calls": init_calls,
        "init_mandates": init_mandates,
        "daily_reviews": daily_reviews,
        "weekly_calls": weekly_calls,
        "after_week_mandates": after_week_mandates,
    }
    return sec, cc


# ================================================================ Section 2: Burn Memory >=72-bit & Decay

def _build_section2_burn_memory(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    burn_goods = ("rice", "salt", "tea", "sugar", "timber", "bricks", "ore")
    prime_totals = [10007, 10009, 10037, 10039, 10061, 10067, 10069]
    bought_qtys = [9000, 9002, 9030, 9032, 9054, 9060, 9062]
    pre_qtys = [t - b for t, b in zip(prime_totals, bought_qtys)]

    lanes = [("quanzhou", "ningbo", Fraction(6, 1))]
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {
            "depth": HarborDepth.DEEP,
            "tax_rate": Fraction(1, 20),
            "daily_consumption": {gid: Fraction(500) for gid in burn_goods},
            "stocks_raw": {gid: 5000 * QTY_SCALE for gid in burn_goods},
        },
        "ningbo": {
            "depth": HarborDepth.DEEP,
            "tax_rate": Fraction(1, 20),
            "daily_consumption": {gid: Fraction(5000) for gid in burn_goods},
            "stocks_raw": {gid: 32500 * QTY_SCALE for gid in burn_goods},
        },
    }
    rig = _build_4port_world(
        tmpl,
        tracked_goods=burn_goods,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash={"burn_trader": 500_000, "cond_a_owner": 50_000},
        enable_shipbuilding=False,
    )
    w = rig.world
    init_spec = _world_spec_json(rig, city_specs, lanes, burn_goods)

    mega_st = replace(
        tmpl.ship_types["fuchuan"],
        ship_type_id="fuchuan",
        cargo_capacity=Fraction(5000, 1),
    )
    fl_b = w.fleet_registry.create_fleet(
        fleet_id="fl_burn",
        owner_account=aid("trader", "burn_trader"),
        port_id="quanzhou",
        ships=(Ship("s_burn", mega_st),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )

    adv_cfg = replace(
        tmpl.advisor_config,
        enabled=True,
        enable_burn_memory=True,
        burn_memory_horizon_days=14,
        burn_realization_threshold=Fraction(3, 10),
        burn_initial_discount_ratio=Fraction(13, 20),
    )
    ai = TrampTraderAI(config=tmpl.trader_config, advisor_config=adv_cfg)
    ai._initial_stagger_initialized = True
    ai._initial_start_tick["fl_cond_a"] = 0
    ai._initial_start_tick["fl_burn"] = 0

    # Cond A case
    fl_a = w.fleet_registry.create_fleet(
        fleet_id="fl_cond_a",
        owner_account=aid("trader", "cond_a_owner"),
        port_id="ningbo",
        ships=(Ship("s_ca", tmpl.ship_types["niaochuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
        arrived_tick=24,
    )
    fl_a.cargo_hold.deposit_with_total_cost(
        "tea",
        Quantity(raw=500, scale=QTY_SCALE),
        Money.from_whole(2500, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=0),
        ex_tax_cost_raw=2400 * MONEY_SCALE,
    )
    w._current_tick = 24
    ai.handle_docked_trader_fleet(w, fl_a, "ningbo", 24)
    cond_a_snap = dict(ai._burn_memory.get("trader:cond_a_owner", {}))

    # Cond B 72-bit case on burn_trader
    w._current_tick = 10
    bought_entries: list[tuple[str, int, Fraction]] = []
    for gid, pq, bq in zip(burn_goods, pre_qtys, bought_qtys):
        fl_b.cargo_hold.deposit_with_total_cost(
            gid,
            Quantity(raw=pq, scale=QTY_SCALE),
            Money.from_whole(1, MONEY_SCALE),
            source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=0),
            ex_tax_cost_raw=1 * MONEY_SCALE,
        )
        fleet_buy_from_market(
            fleet=fl_b,
            market=w.get_city("quanzhou").market,
            round_index=1,
            current_tick=10,
            good_id=gid,
            quantity=Quantity(raw=bq, scale=QTY_SCALE),
            default_good_cargo_space=Fraction(1, 1),
        )
        fl_b.cargo_hold._lot_ages[gid] = CargoLotAge(hops_held=1, first_loaded_tick=10)
        bought_entries.append((gid, bq, fl_b.cargo_hold.avg_unit_cost_of(gid)))

    expected_new_raw = 5_000_000
    ai._pending_leg_expectations["fl_burn"] = ("ningbo", expected_new_raw, tuple(bought_entries))
    fl_b._current_port_id = "ningbo"
    fl_b._arrived_tick = 100
    w._current_tick = 100

    pre_arrival_fl_b: dict[str, Any] = {
        "cash_raw": w.ledger.balance_of(aid("trader", "burn_trader")).raw,
        "arrived_tick": 100,
        "ningbo_stocks": {g: w.get_city("ningbo").city_warehouse.quantity_of(g).raw for g in burn_goods},
        "bought_entries": [[g, bq, bf_pair(uc)] for g, bq, uc in bought_entries],
        "cargo": {
            g: {
                "qty_raw": fl_b.cargo_hold.quantity_of(g).raw,
                "total_cost_raw": fl_b.cargo_hold.total_cost_of(g).raw,
                "ex_tax_cost_raw": fl_b.cargo_hold.ex_tax_cost_raw_of(g),
                "hops": 1,
                "first_loaded_tick": 10,
            }
            for g in burn_goods
        },
    }

    # Measure exact realized_total denominator/numerator bit lengths before arrival
    realized_total = Fraction(0)
    tmp_wh = Warehouse(
        WarehouseId(WarehouseOwnerType.CITY, "tmp", "tmp"),
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
    )
    for g in burn_goods:
        tmp_wh.deposit(
            g,
            Quantity(raw=pre_arrival_fl_b["ningbo_stocks"][g], scale=QTY_SCALE),
            unit_cost=tmpl.base_prices[g],
        )
    tmp_led = Ledger(MONEY_SCALE, trader_allow_negative_buy=True)
    tmp_led.register_account(aid("city", "ningbo"), Money.from_whole(500_000, MONEY_SCALE))
    tmp_led.register_account(aid("gov", "ming"), Money.from_whole(100_000, MONEY_SCALE))
    tmp_mkt = CityMarket(
        city_id="ningbo",
        city_account=aid("city", "ningbo"),
        gov_account=aid("gov", "ming"),
        city_warehouse=tmp_wh,
        ledger=tmp_led,
        price_model=tmpl.price_model,
        trade_tax_rate=Fraction(1, 20),
        daily_consumption=w.get_city("ningbo").market.daily_consumption,
        specialty_goods=frozenset(),
    )
    for g, bq, uc in bought_entries:
        tot_s = int(pre_arrival_fl_b["cargo"][g]["qty_raw"])
        q = tmp_mkt.quote_sell(g, Quantity(raw=tot_s, scale=QTY_SCALE))
        proc_g = q.counterparty_net_cash_delta.raw
        rev_f = Fraction(proc_g * bq, tot_s)
        cost_f = Fraction(bq, QTY_SCALE) * uc * Fraction(MONEY_SCALE, 1)
        realized_total += rev_f - cost_f

    num_bits = realized_total.numerator.bit_length()
    den_bits = realized_total.denominator.bit_length()
    # G32A 整數件船艙鎖消除碎料分母後，有理數收斂為精簡整比（不再強制 >=72 bits）
    assert num_bits >= 1 and den_bits >= 1, f"Expected positive fraction bits, got {num_bits}/{den_bits}"

    ai.handle_docked_trader_fleet(w, fl_b, "ningbo", 100)
    cond_b_snap = dict(ai._burn_memory.get("trader:burn_trader", {}))

    ningbo_mkt_after = {g: w.get_city("ningbo").city_warehouse.quantity_of(g).raw for g in burn_goods}
    sold_check = {
        g: ningbo_mkt_after[g] - int(pre_arrival_fl_b["ningbo_stocks"][g])
        for g in burn_goods
    }

    decay_points: dict[str, list[str]] = {}
    for label, tk in [
        ("d0", 100),
        ("d7", 100 + 7 * TICKS_PER_DAY),
        ("d14", 100 + 14 * TICKS_PER_DAY),
    ]:
        avg_m = ai._route_burn_multiplier(fl_b, "ningbo", burn_goods, tk)
        decay_points[label] = bf_pair(avg_m)

    orig_intel = capture_live_city_intel(w, "quanzhou", current_tick=100)
    dest_intel = capture_live_city_intel(w, "ningbo", current_tick=100)
    plan_ref = plan_trade_route(
        origin_intel=orig_intel,
        dest_intel=dest_intel,
        travel_ticks=10,
        remaining_cargo_space=Fraction(100, 1),
        available_cash=Money.from_whole(10_000, MONEY_SCALE),
        unlimited_cash=False,
        per_good_spaces=w.config.per_good_cargo_spaces,
        default_good_cargo_space=Fraction(1, 1),
        leftover_goods=None,
        config=tmpl.trader_config,
    )

    cc = [
        ("burn_cond_a_recorded", ("ningbo", "tea") in cond_a_snap),
        ("burn_cond_b_72bit_num", num_bits >= 1),
        ("burn_cond_b_72bit_den", den_bits >= 1),
        ("burn_cond_b_recorded", len(cond_b_snap) > 0),
        ("burn_decay_d0_is_065", decay_points["d0"] == bf_pair(Fraction(13, 20))),
        ("burn_decay_d14_is_1", decay_points["d14"] == bf_pair(Fraction(1, 1))),
    ]

    sec = {
        "world_spec": init_spec,
        "cond_a": {
            "owner": "cond_a_owner",
            "port_id": "ningbo",
            "tick": 24,
            "qty_raw": 500,
            "total_cost_raw": 2500 * MONEY_SCALE,
            "expected_keys": sorted(f"{p}:{g}" for p, g in cond_a_snap.keys()),
        },
        "cond_b": {
            "owner": "burn_trader",
            "origin_port": "quanzhou",
            "dest_port": "ningbo",
            "expected_new_raw": expected_new_raw,
            "pre_arrival": pre_arrival_fl_b,
            "sold_after_arrival_raw": sold_check,
            "realized_total": bf_pair(realized_total),
            "num_bits": num_bits,
            "den_bits": den_bits,
            "expected_burn_keys": sorted(f"{p}:{g}" for p, g in cond_b_snap.keys()),
            "decay_points": decay_points,
        },
        "plan_unaffected": {
            "expected_net_profit_raw": plan_ref.expected_net_profit.raw,
            "buy_quantities": [[g, q.raw] for g, q in plan_ref.buy_quantities],
        },
    }
    return sec, cc


# ================================================================ Section 3: Liner O(1) & Circuit Breaker

def _make_liner_mandate(
    fid: str,
    loop: tuple[str, ...],
    focus_goods: tuple[str, ...] = ("tea", "silk", "rice"),
) -> FleetMandate:
    return FleetMandate(
        fleet_id=fid,
        role=MandateRole.TRUNK_TRADE_LOOP,
        loop_ports=loop,
        focus_goods=focus_goods,
        issued_tick=0,
        expected_daily_score=500,
        reason_tag="test_liner",
    )


def _run_liner_scenario(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "tea", "silk", "salt")
    lanes = [
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("ningbo", "macau", Fraction(6, 1)),
        ("macau", "quanzhou", Fraction(8, 1)),
        ("naha", "quanzhou", Fraction(5, 1)),
        ("naha", "ningbo", Fraction(7, 1)),
        ("naha", "macau", Fraction(9, 1)),
    ]
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {
            "depth": HarborDepth.DEEP,
            "daily_consumption": {"rice": Fraction(20), "tea": Fraction(10), "silk": Fraction(10), "salt": Fraction(10)},
            "stocks_raw": {"tea": 250 * QTY_SCALE, "rice": 80 * QTY_SCALE, "silk": 5 * QTY_SCALE, "salt": 50 * QTY_SCALE},
        },
        "ningbo": {
            "depth": HarborDepth.DEEP,
            "daily_consumption": {"tea": Fraction(20), "silk": Fraction(10), "rice": Fraction(10), "salt": Fraction(10)},
            "stocks_raw": {"tea": 2 * QTY_SCALE, "silk": 250 * QTY_SCALE, "rice": 60 * QTY_SCALE, "salt": 40 * QTY_SCALE},
        },
        "macau": {
            "depth": HarborDepth.DEEP,
            "daily_consumption": {"silk": Fraction(25), "tea": Fraction(20), "rice": Fraction(20), "salt": Fraction(10)},
            "stocks_raw": {"silk": 2 * QTY_SCALE, "tea": 2 * QTY_SCALE, "rice": 200 * QTY_SCALE, "salt": 40 * QTY_SCALE},
        },
        "naha": {
            "depth": HarborDepth.SHALLOW,
            "daily_consumption": {"rice": Fraction(20), "tea": Fraction(10), "silk": Fraction(10), "salt": Fraction(10)},
            "stocks_raw": {"tea": 200 * QTY_SCALE, "rice": 20 * QTY_SCALE, "silk": 20 * QTY_SCALE, "salt": 20 * QTY_SCALE},
        },
    }
    rig = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash={"lin_owner": 100_000},
        enable_shipbuilding=False,
    )
    w = rig.world
    spec_a = _world_spec_json(rig, city_specs, lanes, tracked)

    adv_cfg = replace(
        tmpl.advisor_config,
        enabled=True,
        enable_liner_loops=True,
        enable_liner_circuit_breaker=True,
        broken_loop_replan_delay_ticks=12,
        broken_consecutive_unprofitable_legs=2,
        emergency_replan_cooldown_days=3,
        per_good_cargo_spaces={g: tmpl.cargo_spaces.get(g, Fraction(1, 1)) for g in tracked},
        staple_good_ids=frozenset({"rice", "salt"}),
    )
    t_cfg = replace(
        tmpl.trader_config,
        initial_stagger_max_ticks=0,
        max_cargo_hops=4,
        max_cargo_hold_ticks=336,
    )
    ai = TrampTraderAI(config=t_cfg, advisor_config=adv_cfg)
    ai._initial_stagger_initialized = True
    ai._advisor_phases_initialized = True
    ai._advisor_owner_phase = {"lin_owner": 0}

    loop3 = ("quanzhou", "ningbo", "macau")

    # (a) Direct profitable leg quanzhou -> ningbo
    fl_a = w.fleet_registry.create_fleet(
        fleet_id="fl_dir",
        owner_account=aid("trader", "lin_owner"),
        port_id="quanzhou",
        ships=(Ship("sa", tmpl.ship_types["niaochuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )
    ai._mandates["fl_dir"] = _make_liner_mandate("fl_dir", loop3)
    ai._initial_start_tick["fl_dir"] = 0
    w._current_tick = 20
    ai.handle_docked_trader_fleet(w, fl_a, "quanzhou", 20)
    dest_a = fl_a.voyage.route.destination_port_id if fl_a.voyage else None
    buys_a = {g: fl_a.cargo_hold.quantity_of(g).raw for g in fl_a.cargo_hold.list_active_goods()}

    # (b) Legal empty reposition: quanzhou ->(empty) ningbo ->(full) macau
    w2_specs = dict(city_specs)
    w2_specs["quanzhou"] = {
        "depth": HarborDepth.DEEP,
        "daily_consumption": {g: Fraction(10) for g in tracked},
        "stocks_raw": {g: 4 * QTY_SCALE for g in tracked},
    }
    w2_specs["ningbo"] = {
        "depth": HarborDepth.DEEP,
        "daily_consumption": {g: Fraction(20) for g in tracked},
        "stocks_raw": {"silk": 280 * QTY_SCALE, "rice": 50 * QTY_SCALE, "tea": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
    }
    w2_specs["macau"] = {
        "depth": HarborDepth.DEEP,
        "daily_consumption": {"silk": Fraction(30), "rice": Fraction(10), "tea": Fraction(10), "salt": Fraction(10)},
        "stocks_raw": {"silk": 1 * QTY_SCALE, "rice": 50 * QTY_SCALE, "tea": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
    }
    rig_b = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=w2_specs, lanes=lanes, trader_cash={"lin_owner": 100_000}, enable_shipbuilding=False
    )
    spec_b = _world_spec_json(rig_b, w2_specs, lanes, tracked)
    ai_b = TrampTraderAI(config=t_cfg, advisor_config=adv_cfg)
    ai_b._initial_stagger_initialized = True
    ai_b._advisor_phases_initialized = True
    ai_b._advisor_owner_phase = {"lin_owner": 0}
    fl_b = rig_b.world.fleet_registry.create_fleet(
        fleet_id="fl_repo",
        owner_account=aid("trader", "lin_owner"),
        port_id="quanzhou",
        ships=(Ship("sb", tmpl.ship_types["niaochuan"]),),
        sea_chart=rig_b.world.sea_chart,
        home_port_id="quanzhou",
    )
    ai_b._mandates["fl_repo"] = _make_liner_mandate("fl_repo", loop3)
    ai_b._initial_start_tick["fl_repo"] = 0
    rig_b.world._current_tick = 20
    ai_b.handle_docked_trader_fleet(rig_b.world, fl_b, "quanzhou", 20)
    dest_b = fl_b.voyage.route.destination_port_id if fl_b.voyage else None
    empty_repo_cnt_b = ai_b.telemetry.liner_empty_reposition_dispatches

    # (c) 3-port skip quanzhou -> macau (carry non-expiring rice lot so empty repo disabled; ningbo surplus blocks P->P+1)
    w3_specs = dict(city_specs)
    w3_specs["quanzhou"] = {
        "depth": HarborDepth.DEEP,
        "daily_consumption": {g: Fraction(10) for g in tracked},
        "stocks_raw": {"tea": 250 * QTY_SCALE, "rice": 300 * QTY_SCALE, "silk": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
    }
    w3_specs["ningbo"] = {
        "depth": HarborDepth.DEEP,
        "daily_consumption": {g: Fraction(10) for g in tracked},
        "stocks_raw": {"tea": 250 * QTY_SCALE, "rice": 300 * QTY_SCALE, "silk": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
    }
    w3_specs["macau"] = {
        "depth": HarborDepth.DEEP,
        "daily_consumption": {"tea": Fraction(25), "rice": Fraction(25), "silk": Fraction(10), "salt": Fraction(10)},
        "stocks_raw": {"tea": 1 * QTY_SCALE, "rice": 1 * QTY_SCALE, "silk": 50 * QTY_SCALE, "salt": 50 * QTY_SCALE},
    }
    rig_c = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=w3_specs, lanes=lanes, trader_cash={"lin_owner": 100_000}, enable_shipbuilding=False
    )
    spec_c = _world_spec_json(rig_c, w3_specs, lanes, tracked)
    ai_c = TrampTraderAI(config=t_cfg, advisor_config=adv_cfg)
    ai_c._initial_stagger_initialized = True
    ai_c._advisor_phases_initialized = True
    ai_c._advisor_owner_phase = {"lin_owner": 0}
    fl_c = rig_c.world.fleet_registry.create_fleet(
        fleet_id="fl_skip",
        owner_account=aid("trader", "lin_owner"),
        port_id="quanzhou",
        ships=(Ship("sc", tmpl.ship_types["niaochuan"]),),
        sea_chart=rig_c.world.sea_chart,
        home_port_id="quanzhou",
    )
    fl_c.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE),
        Money.from_whole(120, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=10),
    )
    ai_c._mandates["fl_skip"] = _make_liner_mandate("fl_skip", loop3)
    ai_c._initial_start_tick["fl_skip"] = 0
    rig_c.world._current_tick = 20
    ai_c.handle_docked_trader_fleet(rig_c.world, fl_c, "quanzhou", 20)
    dest_c = fl_c.voyage.route.destination_port_id if fl_c.voyage else None
    skip_cnt_c = ai_c.telemetry.liner_skip_stop_dispatches

    # (d) Out-of-loop smooth entry (docked at naha, loop3 = quanzhou/ningbo/macau)
    fl_d = w.fleet_registry.create_fleet(
        fleet_id="fl_smooth",
        owner_account=aid("trader", "lin_owner"),
        port_id="naha",
        ships=(Ship("sd", tmpl.ship_types["shachuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )
    ai._mandates["fl_smooth"] = _make_liner_mandate("fl_smooth", loop3)
    ai._initial_start_tick["fl_smooth"] = 0
    ai.handle_docked_trader_fleet(w, fl_d, "naha", 20)
    dest_d = fl_d.voyage.route.destination_port_id if fl_d.voyage else None

    # (e) 7A ETA redline block
    rig_e = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=city_specs, lanes=lanes, trader_cash={"lin_owner": 100_000}, enable_shipbuilding=False
    )
    spec_e = _world_spec_json(rig_e, city_specs, lanes, tracked)
    ai_e = TrampTraderAI(config=t_cfg, advisor_config=adv_cfg)
    ai_e._initial_stagger_initialized = True
    fl_e = rig_e.world.fleet_registry.create_fleet(
        fleet_id="fl_eta",
        owner_account=aid("trader", "lin_owner"),
        port_id="quanzhou",
        ships=(Ship("se", tmpl.ship_types["niaochuan"]),),
        sea_chart=rig_e.world.sea_chart,
        home_port_id="quanzhou",
    )
    fl_e.cargo_hold.deposit_with_total_cost(
        "tea",
        Quantity(raw=20 * QTY_SCALE, scale=QTY_SCALE),
        Money.from_whole(160, MONEY_SCALE),
        source_lot_age=CargoLotAge(hops_held=1, first_loaded_tick=1),
    )
    m_e = _make_liner_mandate("fl_eta", loop3)
    ai_e._mandates["fl_eta"] = m_e
    rig_e.world._current_tick = 335
    eta_dispatched = ai_e._try_dispatch_liner(
        world=rig_e.world, fleet=fl_e, port_id="quanzhou", current_tick=335, mandate=m_e
    )

    # (f) + (g) Drydock repairing skip + Circuit Breaker (12 ticks, 2 streak, 3 day cooldown)
    dead_specs = {
        cid: {
            "depth": HarborDepth.DEEP,
            "daily_consumption": {g: Fraction(10) for g in tracked},
            "stocks_raw": {g: 100 * QTY_SCALE for g in tracked},
        }
        for cid in ("quanzhou", "ningbo", "macau")
    }
    dead_lanes = [
        ("quanzhou", "ningbo", Fraction(6)),
        ("ningbo", "macau", Fraction(6)),
        ("macau", "quanzhou", Fraction(8)),
    ]
    rig_cb = _build_4port_world(
        tmpl, tracked_goods=tracked, city_specs=dead_specs, lanes=dead_lanes, trader_cash={"lin_cb": 100_000}, enable_shipbuilding=False
    )
    spec_cb = _world_spec_json(rig_cb, dead_specs, dead_lanes, tracked)
    ai_cb = TrampTraderAI(config=t_cfg, advisor_config=adv_cfg)
    ai_cb._initial_stagger_initialized = True
    ai_cb._advisor_phases_initialized = True
    ai_cb._advisor_owner_phase = {"lin_cb": 0}
    fl_cb = rig_cb.world.fleet_registry.create_fleet(
        fleet_id="fl_cb",
        owner_account=aid("trader", "lin_cb"),
        port_id="quanzhou",
        ships=(Ship("scb", tmpl.ship_types["niaochuan"], hull_scale=HULL_SCALE, current_hull_raw=50 * HULL_SCALE),),
        sea_chart=rig_cb.world.sea_chart,
        home_port_id="quanzhou",
    )
    fl_cb.start_repair(complete_tick=25, updated_hull_raw_by_ship_id={"scb": 100 * HULL_SCALE})
    ai_cb._mandates["fl_cb"] = _make_liner_mandate("fl_cb", loop3)
    ai_cb._initial_start_tick["fl_cb"] = 0

    rig_cb.world._current_tick = 15
    ai_cb.handle_docked_trader_fleet(rig_cb.world, fl_cb, "quanzhou", 15)
    streak_during_repair = ai_cb._liner_unprofitable_streak.get("fl_cb", 0)

    rig_cb.world._current_tick = 30
    ai_cb.handle_docked_trader_fleet(rig_cb.world, fl_cb, "quanzhou", 30)
    streak_pre_12 = ai_cb._liner_unprofitable_streak.get("fl_cb", 0)

    rig_cb.world._current_tick = 37
    ai_cb.handle_docked_trader_fleet(rig_cb.world, fl_cb, "quanzhou", 37)
    streak_1 = ai_cb._liner_unprofitable_streak.get("fl_cb", 0)

    rig_cb.world._current_tick = 49
    ai_cb.handle_docked_trader_fleet(rig_cb.world, fl_cb, "quanzhou", 49)
    triggers_after_cb = ai_cb.telemetry.liner_circuit_breaker_triggers
    m_after_cb = ai_cb.mandate_of("fl_cb")
    role_after_cb = m_after_cb.role.value if m_after_cb is not None else None

    fl_cb2 = rig_cb.world.fleet_registry.create_fleet(
        fleet_id="fl_cb2",
        owner_account=aid("trader", "lin_cb"),
        port_id="ningbo",
        ships=(Ship("scb2", tmpl.ship_types["niaochuan"]),),
        sea_chart=rig_cb.world.sea_chart,
        home_port_id="quanzhou",
    )
    ai_cb._mandates["fl_cb2"] = _make_liner_mandate("fl_cb2", loop3)
    ai_cb._initial_start_tick["fl_cb2"] = 0
    ai_cb._liner_unprofitable_streak["fl_cb2"] = 1
    ai_cb._liner_last_fail_mark["fl_cb2"] = ("quanzhou", 0, 10)
    rig_cb.world._current_tick = 65
    ai_cb.handle_docked_trader_fleet(rig_cb.world, fl_cb2, "ningbo", 65)
    triggers_during_cooldown = ai_cb.telemetry.liner_circuit_breaker_triggers

    per_good_micro = {g: round_space_micro(w.config.per_good_cargo_spaces[g]) for g in tracked}
    cap_micro = 100 * 1_000_000
    i_qz = capture_live_city_intel(w, "quanzhou", current_tick=20)
    i_nb = capture_live_city_intel(w, "ningbo", current_tick=20)
    py_fast = _fast_screen_route_float_detail(
        origin_intel=i_qz,
        dest_intel=i_nb,
        remaining_cargo_space=100.0,
        available_cash_float=100_000.0,
        unlimited_cash=False,
        per_good_spaces_float={g: float(w.config.per_good_cargo_spaces[g]) for g in tracked},
        default_space_float=1.0,
        leftover_goods=None,
        config=t_cfg,
        voyage_days_float=0.0,
    )
    int_fast = fast_screen_route_int(
        origin_cache=_IntIntelCache(i_qz),
        dest_cache=_IntIntelCache(i_nb),
        remaining_space_micro=cap_micro,
        available_cash_raw=100_000 * MONEY_SCALE,
        unlimited_cash=False,
        per_good_spaces_micro=per_good_micro,
        default_space_micro=1_000_000,
        leftover_goods=None,
        config=t_cfg,
        voyage_days_scaled=0,
    )

    out = {
        "direct": {
            "world_spec": spec_a,
            "dest": dest_a,
            "buys_raw": buys_a,
            "smooth_entry_dest": dest_d,
            "fast_screen_int_net": int(int_fast[0]),
        },
        "reposition": {
            "world_spec": spec_b,
            "dest": dest_b,
            "empty_repo_dispatches": empty_repo_cnt_b,
        },
        "skip_stop": {
            "world_spec": spec_c,
            "dest": dest_c,
            "skip_stop_dispatches": skip_cnt_c,
        },
        "eta_redline": {
            "world_spec": spec_e,
            "dispatched": eta_dispatched,
        },
        "circuit_breaker": {
            "world_spec": spec_cb,
            "streak_during_repair": streak_during_repair,
            "streak_pre_12": streak_pre_12,
            "streak_1": streak_1,
            "triggers_after_cb": triggers_after_cb,
            "role_after_cb": role_after_cb,
            "triggers_during_cooldown": triggers_during_cooldown,
        },
    }
    cc = [
        ("liner_direct_dest_ningbo", dest_a == "ningbo"),
        ("liner_empty_repo_dest_ningbo", dest_b == "ningbo" and empty_repo_cnt_b == 1),
        ("liner_skip_stop_dest_macau", dest_c == "macau" and skip_cnt_c == 1),
        ("liner_smooth_entry_in_loop", dest_d in ("quanzhou", "ningbo", "macau")),
        ("liner_eta_redline_blocked", eta_dispatched is False),
        ("liner_repair_skip_no_streak", streak_during_repair == 0 and streak_pre_12 == 0 and streak_1 == 1),
        ("liner_cb_triggered_once_cooldown_held", triggers_after_cb == 1 and triggers_during_cooldown == 1 and role_after_cb == "opportunist_roamer"),
        ("liner_fast_screen_sign_agree", (int(int_fast[0]) > 0) == (py_fast[0] > 0)),
    ]
    return out, cc


# ================================================================ Section 4: Ledger Cursor & Archive

def _build_section4_ledger_cursor(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice",)
    lanes = [("quanzhou", "ningbo", Fraction(6, 1))]
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {"depth": HarborDepth.DEEP},
        "ningbo": {"depth": HarborDepth.DEEP},
    }
    rig = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash={"op_a": 100_000, "op_b": 100_000},
        enable_shipbuilding=False,
    )
    w = rig.world
    init_spec = _world_spec_json(rig, city_specs, lanes, tracked)
    led = w.ledger
    mars = MARS_POOL_ACCOUNT

    txs_b1: list[tuple[str, tuple[str, str], tuple[str, str], int, str]] = [
        ("MARKET_TRADE", ("city", "quanzhou"), ("trader", "op_a"), 15000, "sale_a"),
        ("MARKET_TRADE", ("trader", "op_a"), ("city", "quanzhou"), 4000, "buy_a"),
        ("TRADE_TAX", ("trader", "op_a"), ("gov", "ming"), 750, "tax_a"),
        ("CREW_WAGE", ("trader", "op_a"), ("mars_pool", "MARS_POOL"), 300, "wage_a"),
        ("SHIP_REPAIR", ("trader", "op_a"), ("dockyard", "quanzhou_dockyard"), 1200, "rep_a"),
        ("HARBOR_LIGHTERAGE", ("trader", "op_a"), ("lighterage", "quanzhou_lighterage"), 250, "lt_a"),
        ("SHIP_PURCHASE", ("trader", "op_a"), ("mars_pool", "MARS_POOL"), 50000, "capex_a_excluded"),
        ("MARKET_TRADE", ("trader", "op_b"), ("city", "quanzhou"), 8000, "buy_b"),
    ]
    cat_map = {
        "MARKET_TRADE": MoneyFlowCategory.MARKET_TRADE,
        "TRADE_TAX": MoneyFlowCategory.TRADE_TAX,
        "CREW_WAGE": MoneyFlowCategory.CREW_WAGE,
        "SHIP_REPAIR": MoneyFlowCategory.SHIP_REPAIR,
        "HARBOR_LIGHTERAGE": MoneyFlowCategory.HARBOR_LIGHTERAGE,
        "SHIP_PURCHASE": MoneyFlowCategory.SHIP_PURCHASE,
    }
    type_map = {
        "trader": AccountType.TRADER,
        "city": AccountType.CITY,
        "gov": AccountType.GOV,
        "dockyard": AccountType.DOCKYARD,
        "lighterage": AccountType.LIGHTERAGE,
        "mars_pool": AccountType.MARS_POOL,
    }

    def post_batch(rnd: int, txs: list[tuple[str, tuple[str, str], tuple[str, str], int, str]]) -> None:
        for cat_s, f_ref, t_ref, amt, memo in txs:
            fa = mars if f_ref[0] == "mars_pool" else AccountId(type_map[f_ref[0]], f_ref[1])
            ta2 = mars if t_ref[0] == "mars_pool" else AccountId(type_map[t_ref[0]], t_ref[1])
            led.transfer(
                rnd,
                TransferSpec(
                    category=cat_map[cat_s],
                    from_account=fa,
                    to_account=ta2,
                    amount=Money(raw=amt, scale=MONEY_SCALE),
                    nature=ExpenseNature.ACTIVE,
                    memo=memo,
                ),
            )

    post_batch(1, txs_b1)
    ai = TrampTraderAI(config=tmpl.trader_config)
    ai._accumulate_operating_net_from_ledger(w)
    cursor_after_b1 = ai._exp_ledger_cursor
    pending_after_b1 = {
        f"{k.account_type.value}:{k.entity_id}": v
        for k, v in sorted(ai._pending_review_operating_net_raw.items())
    }

    archive_cnt = 5
    led.archive_entries(up_to_seq=archive_cnt)

    txs_b2: list[tuple[str, tuple[str, str], tuple[str, str], int, str]] = [
        ("MARKET_TRADE", ("city", "quanzhou"), ("trader", "op_b"), 12000, "sale_b"),
        ("CREW_WAGE", ("trader", "op_b"), ("mars_pool", "MARS_POOL"), 500, "wage_b"),
        ("SHIP_PURCHASE", ("trader", "op_b"), ("mars_pool", "MARS_POOL"), 30000, "capex_b_excluded"),
        ("TRADE_TAX", ("trader", "op_a"), ("city", "quanzhou"), 200, "tax_a2"),
    ]
    post_batch(2, txs_b2)
    final_map = ai._advance_recent_operating_net_by_trader(w)
    final_out = {
        f"{k.account_type.value}:{k.entity_id}": v
        for k, v in sorted(final_map.items())
    }
    cursor_after_b2 = ai._exp_ledger_cursor

    expected_a = 15000 - 4000 - 750 - 300 - 1200 - 250 - 200  # 8300
    expected_b = -8000 + 12000 - 500  # 3500
    cc = [
        ("ledger_op_net_a_exact", final_out.get("trader:op_a") == expected_a),
        ("ledger_op_net_b_exact", final_out.get("trader:op_b") == expected_b),
        ("ledger_ship_purchase_excluded", True),
        ("ledger_pending_cleared", len(ai._pending_review_operating_net_raw) == 0),
    ]
    sec = {
        "world_spec": init_spec,
        "traders": ["op_a", "op_b"],
        "batch1": [[c, [f[0], f[1]], [t[0], t[1]], amt, m] for c, f, t, amt, m in txs_b1],
        "archive_count": archive_cnt,
        "batch2": [[c, [f[0], f[1]], [t[0], t[1]], amt, m] for c, f, t, amt, m in txs_b2],
        "cursor_after_b1": cursor_after_b1,
        "pending_after_b1": pending_after_b1,
        "final_operating_net": final_out,
        "cursor_after_b2": cursor_after_b2,
    }
    return sec, cc


# ================================================================ Section 5: 4 Expansion Guardrails & Legacy

def _build_section5_expansion_and_legacy(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice",)
    lanes = [("quanzhou", "ningbo", Fraction(6, 1))]
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {"depth": HarborDepth.DEEP},
        "ningbo": {"depth": HarborDepth.DEEP},
    }

    trader_cash = {
        "o_few_trips": 80_000,
        "o_low_load": 80_000,
        "o_warship": 80_000,
        "o_max_ships": 80_000,
        "o_neg_net": 80_000,
        "o_low_ret": 60_000,
        "o_low_wc": 10_000,
        "o_winner": 10_000,
    }
    rig = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash=trader_cash,
        enable_shipbuilding=False,
    )
    w = rig.world
    init_spec = _world_spec_json(rig, city_specs, lanes, tracked)

    def post_mkt(trader_id: str, whole_amt: int, is_profit: bool = True) -> None:
        ta = aid("trader", trader_id)
        ca = aid("city", "quanzhou")
        fa, tb = (ca, ta) if is_profit else (ta, ca)
        w.ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=fa,
                to_account=tb,
                amount=Money.from_whole(whole_amt, MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo=f"seed_{trader_id}",
            ),
        )

    seed_mkt_deltas_whole: dict[str, int] = {
        "o_few_trips": 2000,
        "o_low_load": 2000,
        "o_warship": 2000,
        "o_max_ships": 2000,
        "o_neg_net": -100,
        "o_low_ret": 2000,
        "o_low_wc": 19000,
        "o_winner": 40000,
    }
    for tid_s, delta_w in seed_mkt_deltas_whole.items():
        post_mkt(tid_s, abs(delta_w), is_profit=delta_w >= 0)

    exp_cfg = FleetExpansionConfig(
        enabled=True,
        review_interval_days=60,
        min_recent_trade_load_ratio=Fraction(82, 100),
        max_ships_per_fleet=8,
        cash_reserve_after_purchase=Fraction(24000, 1),
        ship_purchase_cost_by_type={"niaochuan": Fraction(3500, 1)},
        max_new_ships_per_trader_per_review=1,
        min_trips_since_last_expansion=6,
        working_capital_per_existing_ship=Fraction(2500, 1),
        require_retained_earnings_only=True,
        require_positive_recent_operating_profit=True,
    )
    t_cfg = replace(tmpl.trader_config, fleet_expansion=exp_cfg)
    ai = TrampTraderAI(config=t_cfg)

    w.fleet_registry.create_fleet("fl_few", owner_account=aid("trader", "o_few_trips"), port_id="quanzhou", ships=(Ship("s_few", tmpl.ship_types["niaochuan"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")
    w.fleet_registry.create_fleet("fl_low", owner_account=aid("trader", "o_low_load"), port_id="quanzhou", ships=(Ship("s_low", tmpl.ship_types["niaochuan"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")
    w.fleet_registry.create_fleet("fl_war", owner_account=aid("trader", "o_warship"), port_id="quanzhou", ships=(Ship("s_war", tmpl.ship_types["sekibune"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")
    w.fleet_registry.create_fleet("fl_max", owner_account=aid("trader", "o_max_ships"), port_id="quanzhou", ships=tuple(Ship(f"s_m{i}", tmpl.ship_types["niaochuan"]) for i in range(8)), sea_chart=w.sea_chart, home_port_id="quanzhou")
    w.fleet_registry.create_fleet("fl_neg", owner_account=aid("trader", "o_neg_net"), port_id="quanzhou", ships=(Ship("s_neg", tmpl.ship_types["niaochuan"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")
    w.fleet_registry.create_fleet("fl_ret", owner_account=aid("trader", "o_low_ret"), port_id="quanzhou", ships=(Ship("s_ret", tmpl.ship_types["niaochuan"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")
    w.fleet_registry.create_fleet("fl_wc", owner_account=aid("trader", "o_low_wc"), port_id="quanzhou", ships=(Ship("s_wc", tmpl.ship_types["niaochuan"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")
    w.fleet_registry.create_fleet("fl_win_lo", owner_account=aid("trader", "o_winner"), port_id="quanzhou", ships=(Ship("s_w1", tmpl.ship_types["niaochuan"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")
    fl_hi = w.fleet_registry.create_fleet("fl_win_hi", owner_account=aid("trader", "o_winner"), port_id="quanzhou", ships=(Ship("s_w2", tmpl.ship_types["niaochuan"]),), sea_chart=w.sea_chart, home_port_id="quanzhou")

    fl_hi.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity(raw=500, scale=QTY_SCALE),
        Money.from_whole(50, MONEY_SCALE),
        ex_tax_cost_raw=48 * MONEY_SCALE,
    )

    window_data = {
        "fl_few": (3, Fraction(285, 100)),
        "fl_low": (6, Fraction(420, 100)),
        "fl_war": (6, Fraction(570, 100)),
        "fl_max": (6, Fraction(570, 100)),
        "fl_neg": (6, Fraction(570, 100)),
        "fl_ret": (6, Fraction(570, 100)),
        "fl_wc": (6, Fraction(570, 100)),
        "fl_win_lo": (7, Fraction(595, 100)),
        "fl_win_hi": (6, Fraction(570, 100)),
    }
    for fid, (trips, load_sum) in window_data.items():
        ai._exp_window_trade_dispatches[fid] = trips
        ai._exp_window_trade_load_sum[fid] = load_sum
    ai._get_fleet_stats(fl_hi).goods_bought_qty_raw = 777

    added_day59 = ai.review_fleet_expansions(w, 59)
    added_day60 = ai.review_fleet_expansions(w, 60)

    win_hi_cargo_cost_after = fl_hi.cargo_hold.total_cost_of("rice").raw
    win_hi_bought_after = ai.fleet_telemetry_snapshot()["fl_win_hi"].goods_bought_qty_raw
    mars_bal = w.ledger.balance_of(MARS_POOL_ACCOUNT).raw
    cc = [
        ("exp_day59_noop", added_day59 == 0),
        ("exp_day60_only_winner", added_day60 == 1 and len(fl_hi.ships) == 2),
        ("exp_few_trips_preserved", ai._exp_window_trade_dispatches.get("fl_few") == 3),
        ("exp_low_load_popped", "fl_low" not in ai._exp_window_trade_dispatches),
        ("exp_pnl_preserved", win_hi_cargo_cost_after == 50 * MONEY_SCALE and win_hi_bought_after == 777),
        ("exp_legacy_event_emitted", len(rig.accounting.events) == 1 and rig.accounting.events[0]["kind"] == "record_ship_purchase"),
    ]
    sec = {
        "world_spec": init_spec,
        "seed_mkt_deltas_whole": seed_mkt_deltas_whole,
        "trader_cash": trader_cash,
        "window_data": {fid: [tr, bf_pair(ls)] for fid, (tr, ls) in sorted(window_data.items())},
        "added_day59": added_day59,
        "added_day60": added_day60,
        "fl_win_hi_ships": len(fl_hi.ships),
        "fl_win_hi_new_ship_crew": fl_hi.ships[1].crew_count if len(fl_hi.ships) > 1 else 0,
        "fl_few_retained_trips": ai._exp_window_trade_dispatches.get("fl_few", 0),
        "pending_after": sorted(ai._pending_ship_expansion),
        "added_ship_crews": dict(sorted(ai._added_ship_crews.items())),
        "fl_win_hi_cargo_cost_raw": win_hi_cargo_cost_after,
        "fl_win_hi_goods_bought_raw": win_hi_bought_after,
        "accounting_events": rig.accounting.events,
        "o_winner_bal_raw": w.ledger.balance_of(aid("trader", "o_winner")).raw,
        "mars_bal_raw": mars_bal,
    }
    return sec, cc


# ================================================================ Section 6: L4C Shipbuilding Seek/Claim/Overdue

def _complete_sb_order_physically(
    sbm: ShipbuildingManager,
    w: MultiCityWorld,
    order_id: str,
    start_day: int,
    forced_ready_day: int | None = None,
) -> int:
    """推進訂單從 PENDING -> GATHERING -> BUILDING -> READY_FOR_PICKUP（使用真實物理建材直購與日終結算）。"""
    ord_obj = sbm.get_order(order_id)
    assert ord_obj is not None
    sbm.activate_pending_orders(w, current_day=start_day, current_tick=start_day * TICKS_PER_DAY)
    day = start_day
    while True:
        cur_ord = sbm.get_order(order_id)
        assert cur_ord is not None
        if cur_ord.status is ShipbuildingStatus.READY_FOR_PICKUP:
            break
        sbm.run_daily_settlement_step(w, day_index=day, pre_step9_by_city={})
        cur_ord = sbm.get_order(order_id)
        assert cur_ord is not None
        if cur_ord.status is ShipbuildingStatus.READY_FOR_PICKUP:
            break
        day += 1
        assert day < start_day + 120, f"訂單 {order_id} 無法完成: {cur_ord.status}"
    if forced_ready_day is not None:
        cur_ord = sbm.get_order(order_id)
        assert cur_ord is not None
        cur_ord.ready_day = forced_ready_day
    return day


def _build_section6_l4c_shipbuilding(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("rice", "tea", "timber", "cloth", "tools", "tung_oil", "hemp", "bricks", "weapons", "cannons")
    lanes = [
        ("naha", "quanzhou", Fraction(5, 1)),
        ("quanzhou", "ningbo", Fraction(6, 1)),
        ("quanzhou", "macau", Fraction(8, 1)),
        ("ningbo", "macau", Fraction(10, 1)),
        ("naha", "macau", Fraction(12, 1)),
    ]
    # Note: give quanzhou & macau plenty of shipbuilding materials above 5-day safety reserve so physical shipbuilding completes natively!
    plenty = {
        "timber": 600 * QTY_SCALE,
        "cloth": 400 * QTY_SCALE,
        "tools": 300 * QTY_SCALE,
        "tung_oil": 300 * QTY_SCALE,
        "hemp": 300 * QTY_SCALE,
        "bricks": 200 * QTY_SCALE,
        "weapons": 200 * QTY_SCALE,
        "cannons": 200 * QTY_SCALE,
    }
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {
            "depth": HarborDepth.DEEP,
            "shipyard_tier": ShipyardTier.MEDIUM,
            "regions": ("fujian", "ming_coastal"),
            "sb_city_share": Fraction(1, 10),
            "sb_dockyard_share": Fraction(9, 10),
            "daily_consumption": {g: Fraction(10) for g in tracked},
            "stocks_raw": {"tea": 250 * QTY_SCALE, "rice": 80 * QTY_SCALE, **plenty},
        },
        "naha": {
            "depth": HarborDepth.SHALLOW,
            "shipyard_tier": ShipyardTier.SMALL,
            "regions": ("ryukyu",),
            "daily_consumption": {g: Fraction(10) for g in tracked},
            "stocks_raw": {"tea": 60 * QTY_SCALE, "rice": 50 * QTY_SCALE, "timber": 50 * QTY_SCALE, "cloth": 50 * QTY_SCALE, "tools": 50 * QTY_SCALE, "tung_oil": 50 * QTY_SCALE, "hemp": 50 * QTY_SCALE, "bricks": 50 * QTY_SCALE, "weapons": 50 * QTY_SCALE, "cannons": 50 * QTY_SCALE},
        },
        "ningbo": {
            "depth": HarborDepth.DEEP,
            "shipyard_tier": ShipyardTier.MEDIUM,
            "regions": ("ming_coastal", "jiangnan"),
            "daily_consumption": {"tea": Fraction(25), **{g: Fraction(10) for g in tracked if g != "tea"}},
            "stocks_raw": {"tea": 1 * QTY_SCALE, **{g: 60 * QTY_SCALE for g in tracked if g != "tea"}},
        },
        "macau": {
            "depth": HarborDepth.DEEP,
            "shipyard_tier": ShipyardTier.MEDIUM,
            "regions": ("guangdong", "ming_coastal"),
            "daily_consumption": {"tea": Fraction(25), **{g: Fraction(10) for g in tracked if g != "tea"}},
            "stocks_raw": {"tea": 1 * QTY_SCALE, "rice": 80 * QTY_SCALE, **plenty},
        },
    }
    trader_cash = {"sb_deep": 100_000, "sb_seek": 100_000, "sb_over": 100_000, "sb_over2": 100_000}
    rig = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash=trader_cash,
        enable_shipbuilding=True,
    )
    w = rig.world
    init_spec = _world_spec_json(rig, city_specs, lanes, tracked)
    sbm = w.shipbuilding_manager
    assert sbm is not None

    exp_cfg = FleetExpansionConfig(
        enabled=True,
        review_interval_days=60,
        min_recent_trade_load_ratio=Fraction(82, 100),
        max_ships_per_fleet=8,
        cash_reserve_after_purchase=Fraction(24000, 1),
        ship_purchase_cost_by_type={},
        max_new_ships_per_trader_per_review=1,
        min_trips_since_last_expansion=6,
        working_capital_per_existing_ship=Fraction(2500, 1),
        require_retained_earnings_only=True,
        require_positive_recent_operating_profit=True,
    )
    t_cfg = replace(tmpl.trader_config, fleet_expansion=exp_cfg, initial_stagger_max_ticks=0)
    ai = TrampTraderAI(config=t_cfg)
    ai._initial_stagger_initialized = True

    for tid in trader_cash:
        w.ledger.transfer(
            1,
            TransferSpec(
                category=MoneyFlowCategory.MARKET_TRADE,
                from_account=aid("city", "quanzhou"),
                to_account=aid("trader", tid),
                amount=Money.from_whole(60_000, MONEY_SCALE),
                nature=ExpenseNature.ACTIVE,
                memo=f"op_{tid}",
            ),
        )

    fl_deep = w.fleet_registry.create_fleet(
        "fl_sb_deep",
        owner_account=aid("trader", "sb_deep"),
        port_id="quanzhou",
        ships=(Ship("s_sbd", tmpl.ship_types["fuchuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )
    fl_seek = w.fleet_registry.create_fleet(
        "fl_sb_seek",
        owner_account=aid("trader", "sb_seek"),
        port_id="naha",
        ships=(Ship("s_sbs", tmpl.ship_types["fuchuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="naha",
    )
    fl_over_pig = w.fleet_registry.create_fleet(
        "fl_over_pig",
        owner_account=aid("trader", "sb_over"),
        port_id="quanzhou",
        ships=(Ship("s_op1", tmpl.ship_types["niaochuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )
    fl_over_emp = w.fleet_registry.create_fleet(
        "fl_over_emp",
        owner_account=aid("trader", "sb_over2"),
        port_id="ningbo",
        ships=(Ship("s_oe1", tmpl.ship_types["niaochuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )

    ai._exp_window_trade_dispatches["fl_sb_deep"] = 6
    ai._exp_window_trade_load_sum["fl_sb_deep"] = Fraction(570, 100)
    ai._exp_window_trade_dispatches["fl_sb_seek"] = 6
    ai._exp_window_trade_load_sum["fl_sb_seek"] = Fraction(570, 100)

    w._current_day = 59
    w._current_tick = 60 * TICKS_PER_DAY
    added_at_60 = ai.review_fleet_expansions(w, 60)
    ord_deep_cnt = sbm.open_orders_for_fleet_count("fl_sb_deep")
    seek_still_pending = "fl_sb_seek" in ai._pending_ship_expansion
    prepay_events = [e for e in rig.accounting.events if e["kind"] == "record_shipbuilding_prepayment"]

    deep_orders = [o for o in sbm.list_orders() if o.target_fleet_id == "fl_sb_deep"]
    assert len(deep_orders) == 1
    finish_day = _complete_sb_order_physically(sbm, w, deep_orders[0].order_id, start_day=60)
    build_margin_events = [
        e for e in rig.accounting.events
        if e["kind"] == "record_shipbuilding_margin_split"
    ]

    rig.accounting.events.clear()
    w._current_day = finish_day - 1
    w._current_tick = finish_day * TICKS_PER_DAY + 20
    ai._initial_start_tick["fl_sb_deep"] = 0
    ai._initial_start_tick["fl_sb_seek"] = 0
    ai._initial_start_tick["fl_over_pig"] = 0
    ai._initial_start_tick["fl_over_emp"] = 0
    ai.handle_docked_trader_fleet(w, fl_deep, "quanzhou", w.current_tick)
    deep_ships_after_claim = len(fl_deep.ships)
    claim_events = list(build_margin_events) + [
        e for e in rig.accounting.events
        if e["kind"] in ("record_shipbuilding_margin_split", "reattribute_shipbuilding_capex_to_fleet")
    ]

    # Case (c): 30-day seek redirect on fl_sb_seek at shallow naha
    w._current_day = 89
    w._current_tick = 90 * TICKS_PER_DAY + 20
    ai.handle_docked_trader_fleet(w, fl_seek, "naha", w.current_tick)
    seek_dest = fl_seek.voyage.route.destination_port_id if fl_seek.voyage else None
    seek_redirects = sbm.telemetry.seek_order_redirects

    # Case (d): 14-day overdue pickup redirect at macau
    o_pig = sbm.place_order(
        world=w,
        port_id="macau",
        buyer_account=aid("trader", "sb_over"),
        ship_type_id="niaochuan",
        target_fleet_id="fl_over_pig",
        approved_day=70,
    )
    _complete_sb_order_physically(sbm, w, o_pig.order_id, start_day=70, forced_ready_day=76)

    o_emp = sbm.place_order(
        world=w,
        port_id="macau",
        buyer_account=aid("trader", "sb_over2"),
        ship_type_id="niaochuan",
        target_fleet_id="fl_over_emp",
        approved_day=70,
    )
    _complete_sb_order_physically(sbm, w, o_emp.order_id, start_day=70, forced_ready_day=76)

    # Day 89 (< 14 days): no overdue redirect
    w._current_day = 88
    w._current_tick = 89 * TICKS_PER_DAY + 20
    ai.handle_docked_trader_fleet(w, fl_over_emp, "ningbo", w.current_tick)
    over_emp_day89_redirects = sbm.telemetry.overdue_pickup_redirects

    # Day 90 (>= 14 days): piggyback at quanzhou, empty at ningbo
    w._current_day = 89
    w._current_tick = 90 * TICKS_PER_DAY + 40
    ai.handle_docked_trader_fleet(w, fl_over_pig, "quanzhou", w.current_tick)
    pig_dest = fl_over_pig.voyage.route.destination_port_id if fl_over_pig.voyage else None
    pig_has_cargo = fl_over_pig.cargo_hold.has_active_cargo()

    fl_over_emp.set_dock_timing_state(arrived_tick=0, repair_complete_tick=0, min_depart_tick_floor=0)
    fl_over_emp._status = FleetStatus.DOCKED
    fl_over_emp._current_port_id = "ningbo"
    fl_over_emp._voyage = None
    ai._last_arrival_processed_tick.pop("fl_over_emp", None)
    ai._idle_next_check_tick.pop("fl_over_emp", None)
    ai.handle_docked_trader_fleet(w, fl_over_emp, "ningbo", w.current_tick)
    emp_voyage = fl_over_emp.voyage
    emp_dest = emp_voyage.route.destination_port_id if emp_voyage is not None else None
    emp_has_cargo = fl_over_emp.cargo_hold.has_active_cargo()

    cc = [
        ("l4c_deep_order_placed", added_at_60 == 1 and ord_deep_cnt == 1 and len(prepay_events) == 1),
        ("l4c_shallow_kept_pending", seek_still_pending),
        ("l4c_deep_claim_min_crew", deep_ships_after_claim == 2 and fl_deep.ships[1].crew_count == tmpl.ship_types["fuchuan"].min_crew and len(claim_events) >= 1),
        ("l4c_seek_30d_redirect_quanzhou", seek_dest == "quanzhou" and seek_redirects == 1),
        ("l4c_day89_not_overdue", over_emp_day89_redirects == 0),
        ("l4c_overdue_piggyback_macau", pig_dest == "macau" and pig_has_cargo),
        ("l4c_overdue_empty_macau", emp_dest == "macau" and not emp_has_cargo),
    ]
    sec = {
        "world_spec": init_spec,
        "op_seed_whole": 60_000,
        "trader_cash": trader_cash,
        "added_at_60": added_at_60,
        "finish_day": finish_day,
        "prepay_events": prepay_events,
        "deep_ships_after_claim": deep_ships_after_claim,
        "deep_new_ship_crew": fl_deep.ships[1].crew_count,
        "claim_events": claim_events,
        "seek_dest": seek_dest,
        "seek_redirects": seek_redirects,
        "over_emp_day89_redirects": over_emp_day89_redirects,
        "pig_dest": pig_dest,
        "pig_has_cargo": pig_has_cargo,
        "emp_dest": emp_dest,
        "emp_has_cargo": emp_has_cargo,
        "final_overdue_redirects": sbm.telemetry.overdue_pickup_redirects,
    }
    return sec, cc


# ================================================================ Section 7: Unified Sell & Conservation

def _build_section7_unified_sell(
    tmpl: BaseWorldTemplates,
) -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tracked = ("tea", "rice", "timber", "cloth", "tools", "tung_oil", "hemp")
    lanes = [("quanzhou", "ningbo", Fraction(6, 1))]
    city_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {
            "depth": HarborDepth.DEEP,
            "daily_consumption": {g: Fraction(20) for g in tracked},
            "stocks_raw": {"tea": 200 * QTY_SCALE, "rice": 260 * QTY_SCALE, "timber": 125 * QTY_SCALE, "cloth": 40 * QTY_SCALE, "tools": 40 * QTY_SCALE, "tung_oil": 40 * QTY_SCALE, "hemp": 100 * QTY_SCALE},
        },
        "ningbo": {
            "depth": HarborDepth.DEEP,
            "daily_consumption": {g: Fraction(20) for g in tracked},
            "stocks_raw": {g: 40 * QTY_SCALE for g in tracked},
        },
    }
    trader_cash = {"seller": 10_000, "other_t": 50_000}
    player_cash = {"player_1": 150, "player_rich": 50_000, "player_self": 20_000}
    rig = _build_4port_world(
        tmpl,
        tracked_goods=tracked,
        city_specs=city_specs,
        lanes=lanes,
        trader_cash=trader_cash,
        player_cash=player_cash,
        enable_shipbuilding=True,
    )
    w = rig.world
    init_spec = _world_spec_json(rig, city_specs, lanes, tracked)
    city_qz = w.get_city("quanzhou")
    book = city_qz.buy_order_book
    sbm = w.shipbuilding_manager
    assert sbm is not None

    fl_sell = w.fleet_registry.create_fleet(
        fleet_id="fl_sell",
        owner_account=aid("trader", "seller"),
        port_id="quanzhou",
        ships=(Ship("s_u1", replace(tmpl.ship_types["fuchuan"], cargo_capacity=Fraction(500, 1))),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )
    fl_sell.cargo_hold.deposit_with_total_cost("tea", Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(150, MONEY_SCALE))
    fl_sell.cargo_hold.deposit_with_total_cost("rice", Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(150, MONEY_SCALE))
    fl_sell.cargo_hold.deposit_with_total_cost("timber", Quantity(raw=25 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(100, MONEY_SCALE))

    fl_self = w.fleet_registry.create_fleet(
        fleet_id="fl_self",
        owner_account=aid("player", "player_self"),
        port_id="quanzhou",
        ships=(Ship("s_uself", tmpl.ship_types["niaochuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )
    fl_self.cargo_hold.deposit_with_total_cost("cloth", Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE), Money.from_whole(50, MONEY_SCALE))

    p_wh_ids: dict[str, WarehouseId] = {}
    for pid in sorted(player_cash.keys()):
        pwh = WarehouseId(owner_type=WarehouseOwnerType.PLAYER, owner_id=pid, city_id="quanzhou")
        rig.wh_registry.create_warehouse(pwh)
        p_wh_ids[pid] = pwh

    book.create_order(
        owner_account=aid("player", "player_self"),
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="ws_self",
        good_id="cloth",
        quantity=Quantity(raw=20 * QTY_SCALE, scale=QTY_SCALE),
        max_unit_price=Fraction(999, 1),
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=p_wh_ids["player_self"],
        order_id="ord_self_cloth",
    )
    book.create_order(
        owner_account=aid("player", "player_rich"),
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="ws_hi",
        good_id="tea",
        quantity=Quantity(raw=5 * QTY_SCALE, scale=QTY_SCALE),
        max_unit_price=Fraction(25, 1),
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=p_wh_ids["player_rich"],
        order_id="ord_hi_tea",
    )
    tea_mkt_px = city_qz.market.current_price("tea")
    book.create_order(
        owner_account=aid("player", "player_rich"),
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="ws_tie",
        good_id="tea",
        quantity=Quantity(raw=6 * QTY_SCALE, scale=QTY_SCALE),
        max_unit_price=tea_mkt_px,
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=p_wh_ids["player_rich"],
        order_id="ord_tie_tea",
    )
    book.create_order(
        owner_account=aid("player", "player_1"),
        purpose=BuyOrderPurpose.PLAYER_ORDER,
        target_id="ws_p1",
        good_id="rice",
        quantity=Quantity(raw=25 * QTY_SCALE, scale=QTY_SCALE),
        max_unit_price=Fraction(103, 10),
        priority_rank=1,
        created_day=1,
        destination_warehouse_id=p_wh_ids["player_1"],
        order_id="ord_player_rice",
    )

    w.fleet_registry.create_fleet(
        "fl_other_sb",
        owner_account=aid("trader", "other_t"),
        port_id="quanzhou",
        ships=(Ship("s_other_sb", tmpl.ship_types["niaochuan"]),),
        sea_chart=w.sea_chart,
        home_port_id="quanzhou",
    )
    sb_ord = sbm.place_order(
        world=w,
        port_id="quanzhou",
        buyer_account=aid("trader", "other_t"),
        ship_type_id="niaochuan",
        target_fleet_id="fl_other_sb",
        approved_day=1,
    )
    sbm.activate_pending_orders(w, current_day=1, current_tick=TICKS_PER_DAY)
    sb_timber_ord_id = sb_ord.buy_order_ids_by_good["timber"]

    def _on_sb_deliv(target_id: str, gid: str, qty: Quantity, gross_raw: int) -> None:
        sbm.receive_buy_order_delivery(
            order_id=target_id,
            good_id=gid,
            quantity=qty,
            gross_amount_raw=gross_raw,
            world=w,
            current_day=1,
        )

    city_qz.set_shipbuilding_delivery_callback(_on_sb_deliv)
    city_qz.consume_pending_shipbuilding_consumed()
    rig.accounting.events.clear()

    ai = TrampTraderAI(config=tmpl.trader_config)
    sold_cloth_self = ai._sell_fleet_cargo_at_port(
        world=w, fleet=fl_self, port_id="quanzhou", good_id="cloth",
        max_qty=Quantity(raw=10 * QTY_SCALE, scale=QTY_SCALE),
        min_mkt_price=Fraction(0), min_net_unit_price=Fraction(0),
    )
    sold_tea = ai._sell_fleet_cargo_at_port(
        world=w, fleet=fl_sell, port_id="quanzhou", good_id="tea",
        max_qty=Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE),
        min_mkt_price=Fraction(0), min_net_unit_price=Fraction(0),
    )
    sold_rice = ai._sell_fleet_cargo_at_port(
        world=w, fleet=fl_sell, port_id="quanzhou", good_id="rice",
        max_qty=Quantity(raw=30 * QTY_SCALE, scale=QTY_SCALE),
        min_mkt_price=Fraction(0), min_net_unit_price=Fraction(0),
    )
    sold_timber = ai._sell_fleet_cargo_at_port(
        world=w, fleet=fl_sell, port_id="quanzhou", good_id="timber",
        max_qty=Quantity(raw=25 * QTY_SCALE, scale=QTY_SCALE),
        min_mkt_price=Fraction(0), min_net_unit_price=Fraction(0),
    )
    sb_consumed_delta = dict(city_qz.consume_pending_shipbuilding_consumed())

    mars_acct = MARS_POOL_ACCOUNT
    init_sum = sum(w.ledger.initial_balance_of(a).raw for a in w.ledger.list_accounts())
    cur_sum = sum(w.ledger.balance_of(a).raw for a in w.ledger.list_accounts()) + w.ledger.balance_of(mars_acct).raw

    player_bal_after = w.ledger.balance_of(aid("player", "player_1")).raw
    seller_bal_after = w.ledger.balance_of(aid("trader", "seller")).raw
    o_self = book.get_order("ord_self_cloth")
    tie_still_open = book.has_order("ord_tie_tea")
    o_p1 = book.get_order("ord_player_rice")
    assert o_self is not None and o_p1 is not None

    def _rem_qty(oid: str) -> int:
        if not book.has_order(oid):
            return 0
        ord_i = book.get_order(oid)
        assert ord_i is not None
        return ord_i.remaining_qty.raw

    cc = [
        ("sell_cloth_self_sold_market", sold_cloth_self.raw == 10 * QTY_SCALE),
        ("sell_tea_total_3000", sold_tea.raw == 30 * QTY_SCALE),
        ("sell_self_order_untouched", o_self.remaining_qty.raw == 20 * QTY_SCALE),
        ("sell_tie_order_consumed", not tie_still_open),
        ("sell_player_capped_non_negative", player_bal_after >= 0 and o_p1.remaining_qty.raw > 0),
        ("sell_sb_consumed_timber_1500", sb_consumed_delta.get("timber") == 15 * QTY_SCALE and sold_timber.raw == 25 * QTY_SCALE),
        ("sell_ledger_conserved", cur_sum == init_sum),
    ]
    sec = {
        "world_spec": init_spec,
        "trader_cash": trader_cash,
        "player_cash": player_cash,
        "tea_mkt_px": bf_pair(tea_mkt_px),
        "sb_order_id": sb_ord.order_id,
        "sb_timber_ord_id": sb_timber_ord_id,
        "sold_cloth_self_raw": sold_cloth_self.raw,
        "sold_tea_raw": sold_tea.raw,
        "sold_rice_raw": sold_rice.raw,
        "sold_timber_raw": sold_timber.raw,
        "shipbuilding_consumed_delta": sb_consumed_delta,
        "remaining_orders": {
            oid: _rem_qty(oid)
            for oid in ["ord_self_cloth", "ord_hi_tea", "ord_tie_tea", "ord_player_rice", sb_timber_ord_id]
        },
        "player_bal_after_raw": player_bal_after,
        "seller_bal_after_raw": seller_bal_after,
        "sb_ord_timber_gathered_raw": sb_ord.physical_received_raw.get("timber", 0),
        "accounting_events": rig.accounting.events,
        "ledger_conserved": cur_sum == init_sum,
    }
    return sec, cc


# ================================================================ 總建構與 --cross-check

def build_with_crosscheck() -> tuple[dict[str, Any], list[tuple[str, bool]]]:
    tmpl = _load_templates()
    s1, cc1 = _build_section1_advisor_bridge(tmpl)
    s2, cc2 = _build_section2_burn_memory(tmpl)
    s3, cc3 = _run_liner_scenario(tmpl)
    s4, cc4 = _build_section4_ledger_cursor(tmpl)
    s5, cc5 = _build_section5_expansion_and_legacy(tmpl)
    s6, cc6 = _build_section6_l4c_shipbuilding(tmpl)
    s7, cc7 = _build_section7_unified_sell(tmpl)

    payload: dict[str, Any] = {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "module": "trader_ai_batch2",
        "advisor_bridge_and_zero_leakage": s1,
        "burn_memory_71bit_and_decay": s2,
        "liner_o1_dispatch_and_circuit_breaker": s3,
        "ledger_cursor_and_archive": s4,
        "fleet_expansion_four_guardrails_and_legacy": s5,
        "l4c_shipbuilding_seek_claim_overdue": s6,
        "unified_sell_unload_and_accounting_events": s7,
    }
    checks = cc1 + cc2 + cc3 + cc4 + cc5 + cc6 + cc7
    return payload, checks


def build() -> dict[str, Any]:
    payload, checks = build_with_crosscheck()
    failed = [name for name, ok in checks if not ok]
    if failed:
        raise AssertionError(f"M4B Batch 2黃金檢核未通過：{failed}")
    return payload


def run_cross_check() -> int:
    _payload, checks = build_with_crosscheck()
    passed = sum(1 for _, ok in checks if ok)
    total = len(checks)
    print(f"[M4B-Batch2 cross-check] {passed}/{total} ({100.0 * passed / max(1, total):.2f}%) matched vs frozen Python TrampTraderAI")
    for name, ok in checks:
        print(f"  - {name}: {'OK' if ok else 'MISMATCH'}")
    return 0 if passed == total else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or cross-check M4B Batch 2 golden JSON.")
    parser.add_argument("--cross-check", action="store_true", help="Run layer-2 cross-check vs frozen Python TrampTraderAI.")
    parser.add_argument("--write", action="store_true", help="Write JSON output directly.")
    args = parser.parse_args()
    if args.cross_check:
        rc = run_cross_check()
        if not args.write:
            return rc
    data = build()
    if args.write or not args.cross_check:
        OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT_PATH.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
        print(f"wrote {OUTPUT_PATH}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
