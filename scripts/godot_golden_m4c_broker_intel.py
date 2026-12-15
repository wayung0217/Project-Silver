"""Godot 移植專項 M4C 批次一黃金檔產生器：F2 牙行延遲情報網（broker_intel.py）。

以冷凍版 Python silver_sim.broker_intel.BrokerIntelNetwork 與 silver_sim.trader_ai.TrampTraderAI
為標準答案（Oracle），產出 godot/tests/golden/m4c_broker_intel.json（緊湊 JSON，零浮點）：
1. config_validation_and_seeding：合法／非法參數矩陣 ＋ 第 0 天基準播撒開／關對照
2. sync_zero_leakage_and_no_zero_tick_relay：靠港／出航郵袋雙向同步、嚴守跨商零洩漏與禁 0-tick 接力
3. mean_reversion_and_large_64bit_overflow：0／中段／飽和均值回歸、產地 28d vs 非產地 15d、急單快取失效與 >2^63 連乘壓測
4. local_departure_chalkboard：出港粉筆註記開／關、同商防雙扣、7 天逾期失效、新郵袋覆蓋修剪
5. guild_advisor_isolation_and_trader_ai_integration：商會顧問母港／自由商隔離 ＋ 實接 TrampTraderAI 停港派發對照
"""

from __future__ import annotations

from dataclasses import dataclass, field
from fractions import Fraction
import json
from pathlib import Path
from typing import Any, cast

from scripts.godot_golden_m2 import _decimal, aid
from scripts.godot_golden_m3a_hull_repair import acct_row
from scripts.godot_golden_m3b_fleet import ship_type_json
from scripts.godot_golden_m4b_planner import _good_profile, bf_pair, intel_to_json
from silver_sim.broker_intel import (
    BrokerIntelConfig,
    BrokerIntelNetwork,
    BrokerIntelTelemetry,
)
from silver_sim.buy_orders import BuyOrderPurpose, PortBuyOrderBook
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import DraftClass, Fleet, FleetRegistry, Ship, ShipRole, ShipTypeSpec
from silver_sim.harbor_lighterage import HarborLighterageManager
from silver_sim.hull_repair import HullRepairManager
from silver_sim.ledger import AccountId, Ledger
from silver_sim.market import CityMarket
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType, VoyageState
from silver_sim.trader_ai import (
    CityMarketIntel,
    TraderAIConfig,
    TrampTraderAI,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4c_broker_intel.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
MONEY_SCALE = 100
QTY_SCALE = 1000
TICKS_PER_DAY = 24
MIN_VOYAGE_TICKS = 1


def _req_decimal(val: Any) -> Fraction:
    parsed = _decimal(str(val))
    assert parsed is not None
    return parsed


@dataclass
class _MockWorldCfg:
    qty_scale: int = QTY_SCALE
    money_scale: int = MONEY_SCALE
    ticks_per_day: int = TICKS_PER_DAY
    port_min_stay_ticks: int = 0
    min_voyage_ticks: int = MIN_VOYAGE_TICKS
    default_good_cargo_space: Fraction = Fraction(1, 1)
    per_good_cargo_spaces: dict[str, Fraction] = field(default_factory=dict)


class _MockCity:
    def __init__(
        self,
        *,
        city_id: str,
        city_account: AccountId,
        tracked_goods: list[str],
        market: CityMarket,
        city_warehouse: Warehouse,
        buy_order_book: PortBuyOrderBook,
        total_population: int = 1200,
        local_prod: dict[str, Fraction] | None = None,
        ws_counts: dict[str, int] | None = None,
    ) -> None:
        self.city_id = city_id
        self.city_account = city_account
        self.tracked_goods = tuple(tracked_goods)
        self.market = market
        self.city_warehouse = city_warehouse
        self.buy_order_book = buy_order_book
        self.total_population = total_population
        self._local_prod = dict(local_prod) if local_prod is not None else None
        self._ws_counts = dict(ws_counts) if ws_counts is not None else None

    @property
    def active_daily_production_by_good(self) -> dict[str, Fraction] | None:
        return self._local_prod

    @property
    def active_workshop_counts_by_good(self) -> dict[str, int] | None:
        return self._ws_counts


class _MockWorld:
    def __init__(
        self,
        *,
        ledger: Ledger,
        sea_chart: SeaChart,
        cities: dict[str, _MockCity],
        fleet_registry: FleetRegistry,
        config: _MockWorldCfg | None = None,
    ) -> None:
        self.ledger = ledger
        self.sea_chart = sea_chart
        self._cities = cities
        self.fleet_registry = fleet_registry
        self.config = config or _MockWorldCfg()
        self.current_tick = 0
        self.settlement_round = 1
        self.active_round_index = 1
        self.harbor_lighterage_manager: HarborLighterageManager | None = None
        self.hull_repair_manager: HullRepairManager | None = None
        self.shipbuilding_manager: Any = None
        self.accounting_engine: Any = None
        self.intel_network: BrokerIntelNetwork | None = None

    def list_city_ids(self) -> list[str]:
        return sorted(self._cities.keys())

    def get_city(self, cid: str) -> _MockCity:
        return self._cities[cid]

    def get_city_daily_settlement_consumption(self, cid: str) -> DailyConsumptionSnapshot:
        return self._cities[cid].market.daily_consumption

    def fleet_effective_speed(self, fleet: Fleet) -> Fraction:
        return fleet.speed_cells_per_tick

    def fleet_requires_mandatory_repair(self, fleet: Fleet) -> bool:
        _ = fleet
        return False

    def depart_fleet_with_hooks(
        self,
        *,
        fleet_id: str,
        destination_port_id: str,
        current_tick: int | None = None,
    ) -> VoyageState:
        tick = self.current_tick if current_tick is None else current_tick
        fleet = self.fleet_registry.get_fleet(fleet_id)
        origin_port_id = fleet.current_port_id
        voyage = self.fleet_registry.depart_fleet(
            fleet_id=fleet_id,
            destination_port_id=destination_port_id,
            sea_chart=self.sea_chart,
            current_tick=tick,
            port_min_stay_ticks=self.config.port_min_stay_ticks,
            min_voyage_ticks=self.config.min_voyage_ticks,
        )
        if self.intel_network is not None and origin_port_id is not None:
            self.intel_network.on_fleet_departure(
                cast(Any, self), fleet, origin_port_id, current_tick=tick
            )
        return voyage


def _dispatch(
    world: _MockWorld,
    fleet: Fleet,
    dest_port_id: str,
    *,
    current_tick: int,
) -> None:
    world.fleet_registry.depart_fleet(
        fleet_id=fleet.fleet_id,
        destination_port_id=dest_port_id,
        sea_chart=world.sea_chart,
        current_tick=current_tick,
        port_min_stay_ticks=0,
        min_voyage_ticks=MIN_VOYAGE_TICKS,
    )


def _advance_to_arrival(fleet: Fleet, target_tick: int) -> None:
    assert fleet.voyage is not None
    arrived = False
    for t in range(fleet.voyage.departed_tick + 1, target_tick + 1):
        arrived = fleet.advance_voyage_tick(current_tick=t, min_voyage_ticks=MIN_VOYAGE_TICKS)
        if arrived:
            assert t == target_tick
            break
    assert arrived


def _make_3port_chart() -> tuple[SeaChart, list[dict[str, Any]]]:
    nodes = (
        SeaNode("quanzhou", SeaNodeType.PORT),
        SeaNode("fuzhou", SeaNodeType.PORT),
        SeaNode("ningbo", SeaNodeType.PORT),
    )
    bidir_specs = [
        ("quanzhou", "fuzhou", 100),
        ("fuzhou", "ningbo", 120),
        ("quanzhou", "ningbo", 220),
    ]
    lanes: list[SeaLane] = []
    lanes_json: list[dict[str, Any]] = []
    for a, b, d in bidir_specs:
        lanes.extend(SeaChart.bidirectional_lane(a, b, Fraction(d, 1)))
        lanes_json.append({"from": a, "to": b, "distance_cells": d})
    chart = SeaChart(nodes=nodes, lanes=tuple(lanes))
    return chart, lanes_json


def _make_ship_spec(stid: str = "niaochuan") -> ShipTypeSpec:
    return ShipTypeSpec(
        ship_type_id=stid,
        speed_cells_per_tick=Fraction(10, 1),
        cargo_capacity=Fraction(20, 1),
        crew_wage_per_day=Fraction(20, 1),
        min_crew=4,
        standard_crew=4,
        max_crew=8,
        sailor_wage_per_day=Fraction(5, 1),
        max_hull=Fraction(100, 1),
        base_wear_rate_per_sailing_day=Fraction(1, 200),
        rough_sea_wear_factor=Fraction(1, 1),
        base_price=Fraction(2000, 1),
        ship_role=ShipRole.TRADE,
        buildable=True,
        capturable=False,
        draft_class=DraftClass.SHALLOW,
        origin_region="fujian",
        repair_cost_multiplier=Fraction(1, 1),
        reference_price=Fraction(2000, 1),
        build_days=14,
    )


def _build_3port_fixture(
    *,
    extra_traders: tuple[str, ...] = ("alpha", "beta"),
    city_stocks: dict[str, dict[str, int]] | None = None,
) -> tuple[_MockWorld, list[dict[str, Any]], dict[str, Any], ShipTypeSpec, dict[str, Any]]:
    chart, lanes_json = _make_3port_chart()
    led = Ledger(money_scale=MONEY_SCALE)
    gov = aid("gov", "ming")
    led.register_account(gov, Money._from_trusted_raw(1_000_000, MONEY_SCALE))

    good_profiles = {
        "rice": _good_profile(100),
        "silk": _good_profile(300),
        "salt": _good_profile(80),
    }
    pm = FiveBandPriceModel(profiles=good_profiles)
    pm_json = {
        gid: {
            "base_price": bf_pair(p.base_price),
            "price_floor": bf_pair(p.price_floor),
            "price_ceiling": bf_pair(p.price_ceiling),
            "elasticity": bf_pair(p.elasticity),
            "band0_width_days": bf_pair(p.band0_width_days),
            "band1_width_days": bf_pair(p.band1_width_days),
            "band2_base_width_days": bf_pair(p.band2_base_width_days),
            "specialty_band2_multiplier": bf_pair(p.specialty_band2_multiplier),
            "band2_half_swing_ratio": bf_pair(p.band2_half_swing_ratio),
            "band1_swing_ratio": bf_pair(p.band1_swing_ratio),
        }
        for gid, p in sorted(good_profiles.items())
    }

    default_stocks: dict[str, dict[str, int]] = {
        "quanzhou": {"rice": 6_000, "silk": 25_000, "salt": 3_000},
        "fuzhou": {"rice": 20_000, "silk": 1_000, "salt": 4_000},
        "ningbo": {"rice": 12_000, "silk": 5_000, "salt": 8_000},
    }
    if city_stocks is not None:
        default_stocks = city_stocks

    port_specs: dict[str, dict[str, Any]] = {
        "quanzhou": {
            "specialties": ["silk"],
            "cons": {"rice": Fraction(2), "silk": Fraction(2), "salt": Fraction(0)},
            "local_prod": {"silk": Fraction(4)},
            "ws_counts": {"silk": 2},
            "pop": 1500,
        },
        "fuzhou": {
            "specialties": ["rice"],
            "cons": {"rice": Fraction(2), "silk": Fraction(3), "salt": Fraction(0)},
            "local_prod": {"rice": Fraction(5)},
            "ws_counts": {"rice": 2},
            "pop": 1800,
        },
        "ningbo": {
            "specialties": ["salt"],
            "cons": {"rice": Fraction(2), "silk": Fraction(2), "salt": Fraction(2)},
            "local_prod": {"salt": Fraction(3)},
            "ws_counts": {"salt": 1},
            "pop": 1400,
        },
    }

    cities: dict[str, _MockCity] = {}
    cities_json: dict[str, Any] = {}
    for cid, spec in sorted(port_specs.items()):
        ca = aid("city", cid)
        led.register_account(ca, Money._from_trusted_raw(50_000_000, MONEY_SCALE))
        wh = Warehouse(
            WarehouseId(WarehouseOwnerType.CITY, cid, cid),
            qty_scale=QTY_SCALE,
            money_scale=MONEY_SCALE,
        )
        for gid, q_raw in sorted(default_stocks[cid].items()):
            if q_raw > 0:
                wh.deposit_with_total_cost(
                    gid,
                    Quantity._from_trusted_raw(q_raw, QTY_SCALE),
                    Money._from_trusted_raw(q_raw, MONEY_SCALE),
                    accounting_cost_raw=q_raw,
                )
        cons_map = cast(dict[str, Fraction], spec["cons"])
        dc_snap = DailyConsumptionSnapshot.from_mapping(cons_map)
        mkt = CityMarket(
            city_id=cid,
            city_account=ca,
            gov_account=gov,
            city_warehouse=wh,
            ledger=led,
            price_model=pm,
            daily_consumption=dc_snap,
            specialty_goods=frozenset(cast(list[str], spec["specialties"])),
            trade_tax_rate=Fraction(1, 20),
            city_trade_tax_share=Fraction(1, 2),
        )
        book = PortBuyOrderBook(city_id=cid, qty_scale=QTY_SCALE)
        cities[cid] = _MockCity(
            city_id=cid,
            city_account=ca,
            tracked_goods=["rice", "salt", "silk"],
            market=mkt,
            city_warehouse=wh,
            buy_order_book=book,
            total_population=cast(int, spec["pop"]),
            local_prod=cast(dict[str, Fraction], spec["local_prod"]),
            ws_counts=cast(dict[str, int], spec["ws_counts"]),
        )
        cities_json[cid] = {
            "city_account": acct_row(ca),
            "tracked_goods": ["rice", "salt", "silk"],
            "specialties": list(cast(list[str], spec["specialties"])),
            "daily_consumption": {g: bf_pair(v) for g, v in sorted(cons_map.items())},
            "stocks_raw": dict(sorted(default_stocks[cid].items())),
            "local_daily_production": {
                g: bf_pair(v)
                for g, v in sorted(cast(dict[str, Fraction], spec["local_prod"]).items())
            },
            "active_workshop_counts": dict(
                sorted(cast(dict[str, int], spec["ws_counts"]).items())
            ),
            "total_population": cast(int, spec["pop"]),
        }

    for tid in extra_traders:
        ta = aid("trader", tid)
        led.register_account(ta, Money._from_trusted_raw(1_000_000, MONEY_SCALE))

    ship_spec = _make_ship_spec()
    reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    world = _MockWorld(ledger=led, sea_chart=chart, cities=cities, fleet_registry=reg)
    spec_bundle = {
        "qty_scale": QTY_SCALE,
        "money_scale": MONEY_SCALE,
        "ticks_per_day": TICKS_PER_DAY,
        "gov_account": acct_row(gov),
        "trade_tax_rate": bf_pair(Fraction(1, 20)),
        "city_tax_share": bf_pair(Fraction(1, 2)),
        "lanes": lanes_json,
        "price_model": pm_json,
        "cities": cities_json,
        "traders": list(extra_traders),
        "ship_type": ship_type_json(ship_spec),
    }
    return world, lanes_json, spec_bundle, ship_spec, cities_json


def _telemetry_to_json(t: BrokerIntelTelemetry) -> dict[str, Any]:
    return {
        "arrival_sync_count": t.arrival_sync_count,
        "departure_sync_count": t.departure_sync_count,
        "mailbag_deliveries": t.mailbag_deliveries,
        "port_snapshots_updated_by_mailbag": t.port_snapshots_updated_by_mailbag,
        "owner_snapshots_pulled_from_port": t.owner_snapshots_pulled_from_port,
        "known_external_pairs": t.known_external_pairs,
        "total_external_pairs": t.total_external_pairs,
        "unknown_external_pairs": t.unknown_external_pairs,
        "avg_external_age_days": bf_pair(t.avg_external_age_days),
        "max_external_age_days": bf_pair(t.max_external_age_days),
        "owner_count": t.owner_count,
        "avg_owner_known_ports": bf_pair(t.avg_owner_known_ports),
        "per_port_stats": {
            pid: {
                "port_id": s.port_id,
                "known_external_ports": s.known_external_ports,
                "total_external_ports": s.total_external_ports,
                "avg_external_age_days": bf_pair(s.avg_external_age_days),
                "max_external_age_days": bf_pair(s.max_external_age_days),
                "oldest_external_port_id": s.oldest_external_port_id,
            }
            for pid, s in sorted(t.per_port_stats.items())
        },
    }


def _cfg_to_raw(cfg: BrokerIntelConfig) -> dict[str, Any]:
    return {
        "enabled": cfg.enabled,
        "seed_initial_world_snapshots": cfg.seed_initial_world_snapshots,
        "reversion_horizon_days": cfg.reversion_horizon_days,
        "stale_specialty_target_days": bf_pair(cfg.stale_specialty_target_days),
        "stale_non_specialty_target_days": bf_pair(cfg.stale_non_specialty_target_days),
        "unknown_port_fallback_daily_demand": bf_pair(cfg.unknown_port_fallback_daily_demand),
        "global_broadcast_buy_orders": cfg.global_broadcast_buy_orders,
        "enable_local_departure_chalkboard": cfg.enable_local_departure_chalkboard,
        "local_departure_projection_weight": bf_pair(cfg.local_departure_projection_weight),
        "local_departure_horizon_days": cfg.local_departure_horizon_days,
    }


def _load_real_broker_cfg() -> BrokerIntelConfig:
    rules = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))
    bi = rules["broker_intel"]
    return BrokerIntelConfig(
        enabled=bool(bi["enabled"]),
        seed_initial_world_snapshots=bool(bi["seed_initial_world_snapshots"]),
        reversion_horizon_days=int(bi["reversion_horizon_days"]),
        stale_specialty_target_days=_req_decimal(bi["stale_specialty_target_days"]),
        stale_non_specialty_target_days=_req_decimal(bi["stale_non_specialty_target_days"]),
        unknown_port_fallback_daily_demand=_req_decimal(bi["unknown_port_fallback_daily_demand"]),
        global_broadcast_buy_orders=bool(bi["global_broadcast_buy_orders"]),
        enable_local_departure_chalkboard=bool(bi["enable_local_departure_chalkboard"]),
        local_departure_projection_weight=_req_decimal(bi["local_departure_projection_weight"]),
        local_departure_horizon_days=int(bi["local_departure_horizon_days"]),
    )


def _snap_map_ticks(m: dict[str, CityMarketIntel]) -> dict[str, int]:
    return {k: v.observed_tick for k, v in sorted(m.items())}


def _build_section1_config_and_seeding() -> dict[str, Any]:
    real_cfg = _load_real_broker_cfg()
    base_raw = _cfg_to_raw(real_cfg)
    invalid_cases: list[dict[str, Any]] = []
    bad_patches: list[tuple[str, dict[str, Any]]] = [
        ("rev_horizon_zero", {"reversion_horizon_days": 0}),
        ("stale_spec_neg", {"stale_specialty_target_days": ["-1", "1"]}),
        ("stale_non_spec_neg", {"stale_non_specialty_target_days": ["-1", "2"]}),
        ("unk_demand_zero", {"unknown_port_fallback_daily_demand": ["0", "1"]}),
        ("chalk_weight_gt_1", {"local_departure_projection_weight": ["3", "2"]}),
        ("chalk_weight_neg", {"local_departure_projection_weight": ["-1", "4"]}),
        ("chalk_horizon_zero", {"local_departure_horizon_days": 0}),
        ("enabled_bad_type", {"enabled": "true"}),
    ]
    for bname, patch in bad_patches:
        bad = dict(base_raw)
        bad.update(patch)
        invalid_cases.append({"name": bname, "raw": bad})

    world_on, _, spec, ship_spec, _ = _build_3port_fixture()
    world_on.fleet_registry.create_fleet(
        "f1", owner_account=aid("trader", "alpha"), port_id="quanzhou",
        ships=(Ship("s1", ship_spec),), sea_chart=world_on.sea_chart,
    )
    net_on = BrokerIntelNetwork(real_cfg)
    net_on.initialize_world(cast(Any, world_on), current_tick=0)

    cfg_off = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=False,
        reversion_horizon_days=real_cfg.reversion_horizon_days,
        stale_specialty_target_days=real_cfg.stale_specialty_target_days,
        stale_non_specialty_target_days=real_cfg.stale_non_specialty_target_days,
        unknown_port_fallback_daily_demand=real_cfg.unknown_port_fallback_daily_demand,
        global_broadcast_buy_orders=True,
        enable_local_departure_chalkboard=False,
    )
    net_off = BrokerIntelNetwork(cfg_off)
    net_off.initialize_world(cast(Any, world_on), current_tick=0)

    return {
        "real_config": base_raw,
        "invalid_configs": invalid_cases,
        "world_spec": spec,
        "seeded_health": _telemetry_to_json(
            net_on.world_intel_health_snapshot(cast(Any, world_on), current_tick=12)
        ),
        "unseeded_health": _telemetry_to_json(
            net_off.world_intel_health_snapshot(cast(Any, world_on), current_tick=12)
        ),
        "seeded_quanzhou_ticks": _snap_map_ticks(net_on.port_ledger_snapshot("quanzhou")),
        "unseeded_quanzhou_ticks": _snap_map_ticks(net_off.port_ledger_snapshot("quanzhou")),
    }


def _build_section2_sync_zero_leakage() -> dict[str, Any]:
    real_cfg = _load_real_broker_cfg()
    cfg = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=False,
        reversion_horizon_days=real_cfg.reversion_horizon_days,
        stale_specialty_target_days=real_cfg.stale_specialty_target_days,
        stale_non_specialty_target_days=real_cfg.stale_non_specialty_target_days,
        unknown_port_fallback_daily_demand=real_cfg.unknown_port_fallback_daily_demand,
        global_broadcast_buy_orders=True,
        enable_local_departure_chalkboard=False,
    )
    world, _, spec, ship_spec, _ = _build_3port_fixture()
    f_alpha = world.fleet_registry.create_fleet(
        "f_alpha", owner_account=aid("trader", "alpha"), port_id="quanzhou",
        ships=(Ship("sa", ship_spec),), sea_chart=world.sea_chart,
    )
    f_beta = world.fleet_registry.create_fleet(
        "f_beta", owner_account=aid("trader", "beta"), port_id="fuzhou",
        ships=(Ship("sb", ship_spec),), sea_chart=world.sea_chart,
    )
    net = BrokerIntelNetwork(cfg)
    net.initialize_world(cast(Any, world), current_tick=0)

    # Tick 0: f_alpha departs quanzhou -> fuzhou
    _dispatch(world, f_alpha, "fuzhou", current_tick=0)
    net.on_fleet_departure(cast(Any, world), f_alpha, "quanzhou", current_tick=0)
    mailbag_t0 = _snap_map_ticks(net.fleet_mailbag_snapshot("f_alpha"))

    # Tick 10: f_alpha arrives at fuzhou (delivers quanzhou@0 to fuzhou port ledger; no self leakage)
    beta_in_qz_get_all_before = sorted(
        net.get_all_city_intel(cast(Any, world), observer_port_id="quanzhou", current_tick=10).keys()
    )
    unk_ningbo_via_get_city = net.get_city_intel(
        cast(Any, world), "ningbo", observer_port_id="quanzhou", current_tick=10
    )

    _advance_to_arrival(f_alpha, 10)
    net.on_fleet_arrival(cast(Any, world), f_alpha, "fuzhou", current_tick=10)
    mailbag_after_arr = _snap_map_ticks(net.fleet_mailbag_snapshot("f_alpha"))

    # f_alpha 接著在 tick 15 由 fuzhou 出航去 ningbo（arrive tick 27）
    _dispatch(world, f_alpha, "ningbo", current_tick=15)
    net.on_fleet_departure(cast(Any, world), f_alpha, "fuzhou", current_tick=15)
    _advance_to_arrival(f_alpha, 27)
    net.on_fleet_arrival(cast(Any, world), f_alpha, "ningbo", current_tick=27)

    # 真正的 0-tick 接力測試：alpha 擁兩船 f_alpha 與 f_alpha2
    f_alpha2 = world.fleet_registry.create_fleet(
        "f_alpha2", owner_account=aid("trader", "alpha"), port_id="fuzhou",
        ships=(Ship("sa2", ship_spec),), sea_chart=world.sea_chart,
    )
    _dispatch(world, f_alpha, "quanzhou", current_tick=28)
    net.on_fleet_departure(cast(Any, world), f_alpha, "ningbo", current_tick=28)
    world.get_city("quanzhou").city_warehouse.deposit_with_total_cost(
        "silk",
        Quantity._from_trusted_raw(5_000, QTY_SCALE),
        Money._from_trusted_raw(5_000, MONEY_SCALE),
        accounting_cost_raw=5_000,
    )
    _advance_to_arrival(f_alpha, 50)
    net.on_fleet_arrival(cast(Any, world), f_alpha, "quanzhou", current_tick=50)
    # 同 tick 50：alpha 的第二艘船 f_alpha2 從 fuzhou 出航去 ningbo，嚴禁倒寫 quanzhou@50 進 fuzhou 牙行
    _dispatch(world, f_alpha2, "ningbo", current_tick=50)
    net.on_fleet_departure(cast(Any, world), f_alpha2, "fuzhou", current_tick=50)

    fuzhou_port_after_a2_dep = _snap_map_ticks(net.port_ledger_snapshot("fuzhou"))
    alpha_owner_ticks = _snap_map_ticks(net.owner_ledger_snapshot(aid("trader", "alpha")))
    beta_owner_ticks = _snap_map_ticks(net.owner_ledger_snapshot("beta"))
    beta_view_qz_from_fz = net.get_trader_city_intel(
        cast(Any, world), "quanzhou", observer_port_id="fuzhou", owner_account="trader:beta", current_tick=50
    )
    alpha_view_qz_from_fz = net.get_trader_city_intel(
        cast(Any, world), "quanzhou", observer_port_id="fuzhou", owner_account="alpha", current_tick=50
    )
    fuzhou_all_b1 = sorted(
        net.get_all_city_intel(cast(Any, world), observer_port_id="fuzhou", current_tick=50).keys()
    )

    return {
        "world_spec": spec,
        "beta_quanzhou_all_before_t10": beta_in_qz_get_all_before,
        "unknown_ningbo_get_city": intel_to_json(unk_ningbo_via_get_city),
        "mailbag_alpha_t0": mailbag_t0,
        "mailbag_alpha_after_arrival_t10": mailbag_after_arr,
        "fuzhou_port_ticks_t50": fuzhou_port_after_a2_dep,
        "alpha_owner_ticks_t50": alpha_owner_ticks,
        "beta_owner_ticks_t50": beta_owner_ticks,
        "fuzhou_all_b1_t50": fuzhou_all_b1,
        "beta_view_qz_from_fz_t50": intel_to_json(beta_view_qz_from_fz),
        "alpha_view_qz_from_fz_t50": intel_to_json(alpha_view_qz_from_fz),
        "health_t50": _telemetry_to_json(
            net.world_intel_health_snapshot(cast(Any, world), current_tick=50)
        ),
    }


def _build_section3_mean_reversion_and_overflow() -> dict[str, Any]:
    real_cfg = _load_real_broker_cfg()
    cfg_glob = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=True,
        reversion_horizon_days=real_cfg.reversion_horizon_days,
        stale_specialty_target_days=real_cfg.stale_specialty_target_days,
        stale_non_specialty_target_days=real_cfg.stale_non_specialty_target_days,
        unknown_port_fallback_daily_demand=real_cfg.unknown_port_fallback_daily_demand,
        global_broadcast_buy_orders=True,
        enable_local_departure_chalkboard=False,
    )
    cfg_no_glob = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=True,
        reversion_horizon_days=real_cfg.reversion_horizon_days,
        stale_specialty_target_days=real_cfg.stale_specialty_target_days,
        stale_non_specialty_target_days=real_cfg.stale_non_specialty_target_days,
        unknown_port_fallback_daily_demand=real_cfg.unknown_port_fallback_daily_demand,
        global_broadcast_buy_orders=False,
        enable_local_departure_chalkboard=False,
    )
    world, _, spec, _, _ = _build_3port_fixture()
    net = BrokerIntelNetwork(cfg_glob)
    net.initialize_world(cast(Any, world), current_tick=0)

    qz = world.get_city("quanzhou")
    o1 = qz.buy_order_book.create_order(
        owner_account=aid("city", "quanzhou"),
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="c1",
        good_id="rice",
        quantity=Quantity._from_trusted_raw(2_000, QTY_SCALE),
        max_unit_price=Fraction(100),
        priority_rank=0,
        created_day=1,
        construction_kind="housing",
    )
    snap_t0 = net.get_trader_city_intel(
        cast(Any, world), "quanzhou", observer_port_id="fuzhou", owner_account="trader:alpha", current_tick=0
    )
    snap_t360 = net.get_trader_city_intel(
        cast(Any, world), "quanzhou", observer_port_id="fuzhou", owner_account="trader:alpha", current_tick=360
    )
    snap_t720 = net.get_trader_city_intel(
        cast(Any, world), "quanzhou", observer_port_id="fuzhou", owner_account="trader:alpha", current_tick=720
    )
    qz.buy_order_book.update_order_max_unit_price(o1.order_id, Fraction(135, 1))
    snap_t360_updated_order = net.get_trader_city_intel(
        cast(Any, world), "quanzhou", observer_port_id="fuzhou", owner_account="trader:alpha", current_tick=360
    )

    net_noglob = BrokerIntelNetwork(cfg_no_glob)
    net_noglob.initialize_world(cast(Any, world), current_tick=0)
    snap_noglob_t360 = net_noglob.get_trader_city_intel(
        cast(Any, world), "quanzhou", observer_port_id="fuzhou", owner_account="trader:alpha", current_tick=360
    )

    huge_cons_frac = Fraction(1234567, 99991)
    huge_target_days = Fraction(1000001, 3571)
    huge_cfg = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=True,
        reversion_horizon_days=30,
        stale_specialty_target_days=huge_target_days,
        stale_non_specialty_target_days=Fraction(15),
        unknown_port_fallback_daily_demand=Fraction(1),
        global_broadcast_buy_orders=False,
    )
    huge_world, _, _, _, _ = _build_3port_fixture(
        city_stocks={
            "quanzhou": {"rice": 6_000, "silk": 50_000_000_000_000, "salt": 3_000},
            "fuzhou": {"rice": 20_000, "silk": 1_000, "salt": 4_000},
            "ningbo": {"rice": 12_000, "silk": 5_000, "salt": 8_000},
        }
    )
    huge_qz = huge_world.get_city("quanzhou")
    huge_dc = DailyConsumptionSnapshot.from_mapping(
        {"rice": Fraction(2), "silk": huge_cons_frac, "salt": Fraction(0)}
    )
    huge_qz.market.update_daily_consumption(huge_dc)
    net_huge = BrokerIntelNetwork(huge_cfg)
    net_huge.initialize_world(cast(Any, huge_world), current_tick=0)
    huge_snap_t220 = net_huge.get_trader_city_intel(
        cast(Any, huge_world), "quanzhou", observer_port_id="fuzhou", owner_account="trader:alpha", current_tick=220
    )

    return {
        "world_spec": spec,
        "real_config": _cfg_to_raw(cfg_glob),
        "no_glob_config": _cfg_to_raw(cfg_no_glob),
        "order_initial_max_price": bf_pair(Fraction(100)),
        "order_updated_max_price": bf_pair(Fraction(135)),
        "snap_t0": intel_to_json(snap_t0),
        "snap_t360": intel_to_json(snap_t360),
        "snap_t720": intel_to_json(snap_t720),
        "snap_t360_updated_order": intel_to_json(snap_t360_updated_order),
        "snap_noglob_t360": intel_to_json(snap_noglob_t360),
        "huge_config": _cfg_to_raw(huge_cfg),
        "huge_silk_cons": bf_pair(huge_cons_frac),
        "huge_silk_stock_raw": 50_000_000_000_000,
        "huge_snap_t220": intel_to_json(huge_snap_t220),
    }


def _build_section4_chalkboard() -> dict[str, Any]:
    cfg_off = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=True,
        reversion_horizon_days=30,
        stale_specialty_target_days=Fraction(28),
        stale_non_specialty_target_days=Fraction(15),
        unknown_port_fallback_daily_demand=Fraction(1),
        global_broadcast_buy_orders=True,
        enable_local_departure_chalkboard=False,
    )
    cfg_on = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=True,
        reversion_horizon_days=30,
        stale_specialty_target_days=Fraction(28),
        stale_non_specialty_target_days=Fraction(15),
        unknown_port_fallback_daily_demand=Fraction(1),
        global_broadcast_buy_orders=True,
        enable_local_departure_chalkboard=True,
        local_departure_projection_weight=Fraction(3, 4),
        local_departure_horizon_days=7,
    )
    world, _, spec, ship_spec, _ = _build_3port_fixture()
    f_a = world.fleet_registry.create_fleet(
        "f_chalk_a", owner_account=aid("trader", "alpha"), port_id="quanzhou",
        ships=(Ship("sca", ship_spec),), sea_chart=world.sea_chart,
    )
    f_a.cargo_hold.deposit_with_total_cost(
        "rice",
        Quantity._from_trusted_raw(4_000, QTY_SCALE),
        Money._from_trusted_raw(400_000, MONEY_SCALE),
        loaded_tick=0,
    )
    world.get_city("fuzhou").buy_order_book.create_order(
        owner_account=aid("city", "fuzhou"),
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="ws1",
        good_id="silk",
        quantity=Quantity._from_trusted_raw(1_000, QTY_SCALE),
        max_unit_price=Fraction(300),
        priority_rank=1,
        created_day=1,
        construction_kind="workshop",
    )

    net_off = BrokerIntelNetwork(cfg_off)
    net_off.initialize_world(cast(Any, world), current_tick=0)
    net_on = BrokerIntelNetwork(cfg_on)
    net_on.initialize_world(cast(Any, world), current_tick=0)

    _dispatch(world, f_a, "fuzhou", current_tick=12)
    net_off.on_fleet_departure(cast(Any, world), f_a, "quanzhou", current_tick=12)
    net_on.on_fleet_departure(cast(Any, world), f_a, "quanzhou", current_tick=12)

    chalk_t12 = [
        [t, ok, dp, [[g, q] for g, q in items]]
        for t, ok, dp, items in net_on.local_departure_chalkboard_snapshot("quanzhou")
    ]
    beta_view_off_t12 = net_off.get_trader_city_intel(
        cast(Any, world), "fuzhou", observer_port_id="quanzhou", owner_account="trader:beta", current_tick=12
    )
    beta_view_on_t12 = net_on.get_trader_city_intel(
        cast(Any, world), "fuzhou", observer_port_id="quanzhou", owner_account="trader:beta", current_tick=12
    )
    alpha_view_on_t12 = net_on.get_trader_city_intel(
        cast(Any, world), "fuzhou", observer_port_id="quanzhou", owner_account="trader:alpha", current_tick=12
    )
    beta_view_on_expired = net_on.get_trader_city_intel(
        cast(Any, world), "fuzhou", observer_port_id="quanzhou", owner_account="trader:beta", current_tick=181
    )
    f_c = world.fleet_registry.create_fleet(
        "f_mail_c", owner_account=aid("trader", "alpha"), port_id="fuzhou",
        ships=(Ship("scc", ship_spec),), sea_chart=world.sea_chart,
    )
    _dispatch(world, f_c, "quanzhou", current_tick=14)
    net_on.on_fleet_departure(cast(Any, world), f_c, "fuzhou", current_tick=14)
    _advance_to_arrival(f_c, 24)
    net_on.on_fleet_arrival(cast(Any, world), f_c, "quanzhou", current_tick=24)
    chalk_after_prune = [
        [t, ok, dp, [[g, q] for g, q in items]]
        for t, ok, dp, items in net_on.local_departure_chalkboard_snapshot("quanzhou")
    ]

    return {
        "world_spec": spec,
        "cfg_off": _cfg_to_raw(cfg_off),
        "cfg_on": _cfg_to_raw(cfg_on),
        "chalk_t12": chalk_t12,
        "beta_view_off_t12": intel_to_json(beta_view_off_t12),
        "beta_view_on_t12": intel_to_json(beta_view_on_t12),
        "alpha_view_on_t12": intel_to_json(alpha_view_on_t12),
        "beta_view_on_expired_t181": intel_to_json(beta_view_on_expired),
        "chalk_after_prune_t24": chalk_after_prune,
    }


def _build_section5_guild_and_trader_ai() -> dict[str, Any]:
    real_cfg = _load_real_broker_cfg()
    cfg = BrokerIntelConfig(
        enabled=True,
        seed_initial_world_snapshots=False,
        reversion_horizon_days=real_cfg.reversion_horizon_days,
        stale_specialty_target_days=real_cfg.stale_specialty_target_days,
        stale_non_specialty_target_days=real_cfg.stale_non_specialty_target_days,
        unknown_port_fallback_daily_demand=real_cfg.unknown_port_fallback_daily_demand,
        global_broadcast_buy_orders=True,
        enable_local_departure_chalkboard=False,
    )
    world, _, spec, ship_spec, _ = _build_3port_fixture(
        city_stocks={
            "quanzhou": {"rice": 8_000, "silk": 40_000, "salt": 3_000},
            "fuzhou": {"rice": 20_000, "silk": 500, "salt": 4_000},
            "ningbo": {"rice": 12_000, "silk": 5_000, "salt": 8_000},
        }
    )
    f_qz = world.fleet_registry.create_fleet(
        "f_qz", owner_account=aid("trader", "alpha"), port_id="quanzhou",
        ships=(Ship("sq1", ship_spec),), sea_chart=world.sea_chart, arrived_tick=0,
    )
    f_fz = world.fleet_registry.create_fleet(
        "f_fz", owner_account=aid("trader", "beta"), port_id="fuzhou",
        ships=(Ship("sf1", ship_spec),), sea_chart=world.sea_chart, arrived_tick=0,
    )
    net = BrokerIntelNetwork(cfg)
    world.intel_network = net
    net.initialize_world(cast(Any, world), current_tick=0)

    net.on_fleet_arrival(cast(Any, world), f_qz, "quanzhou", current_tick=0)
    net.on_fleet_arrival(cast(Any, world), f_fz, "fuzhou", current_tick=0)
    _dispatch(world, f_fz, "quanzhou", current_tick=0)
    net.on_fleet_departure(cast(Any, world), f_fz, "fuzhou", current_tick=0)
    _advance_to_arrival(f_fz, 10)
    net.on_fleet_arrival(cast(Any, world), f_fz, "quanzhou", current_tick=10)

    guild_home_t20 = {
        cid: intel_to_json(it)
        for cid, it in sorted(
            net.get_guild_advisor_intels(
                cast(Any, world),
                owner_account="trader:alpha",
                legal_observer_port_ids=["quanzhou"],
                current_tick=20,
            ).items()
        )
    }
    guild_sea_t20 = {
        cid: intel_to_json(it)
        for cid, it in sorted(
            net.get_guild_advisor_intels(
                cast(Any, world),
                owner_account="trader:alpha",
                legal_observer_port_ids=[],
                current_tick=20,
            ).items()
        )
    }

    ai_cfg = TraderAIConfig(
        min_dispatch_profit=Fraction(10, 1),
        min_dispatch_roi=Fraction(1, 20),
        idle_recheck_ticks=4,
        hop_discount_step=Fraction(1, 5),
        min_discount_floor_ratio=Fraction(2, 5),
        max_cargo_hops=4,
        max_cargo_hold_ticks=14 * TICKS_PER_DAY,
        initial_stagger_max_ticks=0,
        initial_stagger_seed=0,
        compare_empty_reposition_against_local=True,
        enable_top_k_route_dispersion=False,
        enable_home_port_preventive_restock=False,
        enable_freshness_risk_discount=False,
    )
    ai_cfg_json = {
        "min_dispatch_profit": bf_pair(ai_cfg.min_dispatch_profit),
        "min_dispatch_roi": bf_pair(ai_cfg.min_dispatch_roi),
        "idle_recheck_ticks": ai_cfg.idle_recheck_ticks,
        "hop_discount_step": bf_pair(ai_cfg.hop_discount_step),
        "min_discount_floor_ratio": bf_pair(ai_cfg.min_discount_floor_ratio),
        "max_cargo_hops": ai_cfg.max_cargo_hops,
        "max_cargo_hold_ticks": ai_cfg.max_cargo_hold_ticks,
        "initial_stagger_max_ticks": ai_cfg.initial_stagger_max_ticks,
        "initial_stagger_seed": ai_cfg.initial_stagger_seed,
        "compare_empty_reposition_against_local": ai_cfg.compare_empty_reposition_against_local,
        "enable_top_k_route_dispersion": ai_cfg.enable_top_k_route_dispersion,
        "enable_home_port_preventive_restock": ai_cfg.enable_home_port_preventive_restock,
        "enable_freshness_risk_discount": ai_cfg.enable_freshness_risk_discount,
    }
    ai = TrampTraderAI(config=ai_cfg, intel_provider=cast(Any, net))
    world.current_tick = 24
    world.settlement_round = 2
    world.active_round_index = 2
    ai.handle_docked_trader_fleet(cast(Any, world), f_qz, "quanzhou", 24)
    dest_id = f_qz.voyage.route.destination_port_id if f_qz.voyage is not None else None
    cargo_bought = {
        gid: f_qz.cargo_hold.quantity_of(gid).raw
        for gid in f_qz.cargo_hold.list_active_goods()
    }
    cash_after = world.ledger.balance_of(aid("trader", "alpha")).raw

    return {
        "world_spec": spec,
        "real_config": _cfg_to_raw(cfg),
        "trader_ai_config": ai_cfg_json,
        "guild_home_t20": guild_home_t20,
        "guild_sea_t20": guild_sea_t20,
        "trader_ai_dispatch_t24": {
            "destination": dest_id,
            "cargo_bought_raw": cargo_bought,
            "alpha_cash_after_raw": cash_after,
            "roamer_dispatches": ai.telemetry.roamer_trade_dispatches,
        },
        "health_after_ai": _telemetry_to_json(
            net.world_intel_health_snapshot(cast(Any, world), current_tick=24)
        ),
    }


def build_golden() -> dict[str, Any]:
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "config_and_seeding": _build_section1_config_and_seeding(),
        "sync_and_zero_leakage": _build_section2_sync_zero_leakage(),
        "mean_reversion_and_overflow": _build_section3_mean_reversion_and_overflow(),
        "local_departure_chalkboard": _build_section4_chalkboard(),
        "guild_and_trader_ai": _build_section5_guild_and_trader_ai(),
    }


def main() -> int:
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(build_golden(), sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
    OUTPUT_PATH.write_bytes(text.encode("utf-8"))
    print(f"已寫出 {OUTPUT_PATH}（{len(text)} 位元組）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
