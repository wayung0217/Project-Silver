"""24 tick 多城市世界推進時鐘、全城同步日結算、船員日薪與全世界雙重守恆控制器。

規格依據：
- docs/design/economy_v9.md §3.1（每日 N tick 推進、每 tick 先航行靠港再港口交易／收購單交貨／裝卸／起航、
  末 tick 全城同步日結算、自動船隊同港依進港先後公平排隊）
- docs/design/economy_v9.md §3.2（全圖含在途船艙與施工消耗之全世界貨物守恆）
- docs/design/economy_v9.md §4.2, §4.5（每日船員日薪與全圖金錢守恆）
- docs/design/economy_v9.md §7.3, §7.4, §8.1（散商掛鉤、玩家手動／自動循環航線與港口臨時收購單整合）
"""

from __future__ import annotations

import time
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import Any, Protocol

from silver_sim.auto_route import (
    AutoRouteActionRecord,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
    max_sell_qty_within_price_limit,
)
from silver_sim.buy_orders import (
    BuyOrderDeliveryReceipt,
    MarketSellDisplaySnapshot,
    UnifiedMarketSellReport,
    effective_buy_order_unit_price,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetHullTooDamagedError,
    FleetInCombatError,
    FleetInsufficientCrewError,
    FleetNotDockedError,
    FleetOwnershipError,
    FleetRegistry,
    FleetStatus,
    GlobalGoodsConservationReport,
    fleet_buy_from_market,
    fleet_sell_to_market,
    snapshot_global_goods,
    transfer_fleet_to_warehouse,
    transfer_warehouse_to_fleet,
    verify_global_goods_conservation,
)
from silver_sim.harbor_lighterage import HarborDepth, HarborLighterageManager
from silver_sim.hull_repair import (
    FleetRepairQuote,
    FleetRepairReceipt,
    HullRepairManager,
    RepairTriggerKind,
)
from silver_sim.shipbuilding import (
    ShipbuildingCancellationReceipt,
    ShipbuildingClaimReceipt,
    ShipbuildingManager,
    ShipbuildingOrder,
    ShipbuildingQuote,
    ShipbuildingStatus,
    ShipyardInspectionSnapshot,
    ShipyardTier,
)
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ConservationReport,
    ExpenseNature,
    InsufficientFundsError,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine
from silver_sim.market import TradeReceipt
from silver_sim.sea_chart import (
    CELL_PROGRESS_SCALE,
    RouteNotFoundError,
    SeaChart,
    VoyageState,
    compute_mid_voyage_reroute_plan,
)
from silver_sim.simulation import (
    DailyStepReport,
    PreStep9CitySnapshot,
    SingleCitySimulation,
)
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType


@dataclass(frozen=True)
class WorldSimulationConfig:
    """多城市世界執行期設定（全部數值集中由外部傳入，零 magic number）。"""

    money_scale: int
    qty_scale: int
    ticks_per_day: int
    port_min_stay_ticks: int
    min_voyage_ticks: int
    default_good_cargo_space: Fraction
    per_good_cargo_spaces: Mapping[str, Fraction] = field(default_factory=dict)
    zero_port_stay_without_cargo: bool = False

    def __post_init__(self) -> None:
        if self.money_scale < 1:
            raise ValueError(f"money_scale must be >= 1, got {self.money_scale}")
        if self.qty_scale < 1:
            raise ValueError(f"qty_scale must be >= 1, got {self.qty_scale}")
        if self.ticks_per_day < 1:
            raise ValueError(
                f"ticks_per_day must be >= 1, got {self.ticks_per_day}"
            )
        if self.port_min_stay_ticks < 0:
            raise ValueError(
                f"port_min_stay_ticks must be >= 0, got {self.port_min_stay_ticks}"
            )
        if self.min_voyage_ticks < 1:
            raise ValueError(
                f"min_voyage_ticks must be >= 1, got {self.min_voyage_ticks}"
            )
        if self.default_good_cargo_space <= 0:
            raise ValueError(
                f"default_good_cargo_space must be > 0, got {self.default_good_cargo_space}"
            )
        spaces_dict = dict(self.per_good_cargo_spaces)
        for gid, sp in spaces_dict.items():
            if not gid:
                raise ValueError("per_good_cargo_spaces key must be non-empty")
            if sp <= 0:
                raise ValueError(
                    f"per_good_cargo_spaces[{gid!r}] must be > 0, got {sp}"
                )
        object.__setattr__(self, "per_good_cargo_spaces", spaces_dict)


class TraderPortHandler(Protocol):
    """階段四散商 AI 決策掛鉤介面（停港且輪到該散商順位時觸發）。"""

    def handle_docked_trader_fleet(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> None:
        ...


class FleetIntelSyncHook(Protocol):
    """牙行情報雙向同步掛鉤（僅於靠港瞬間與出航瞬間觸發）。"""

    def on_fleet_arrival(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        port_id: str,
        current_tick: int,
    ) -> None:
        ...

    def on_fleet_departure(
        self,
        world: MultiCityWorld,
        fleet: Fleet,
        origin_port_id: str,
        current_tick: int,
    ) -> None:
        ...


class CityExpansionStepHandler(Protocol):
    """D1 城市動態擴建／封存／重啟步驟 9 掛鉤介面（於全圖步驟 1～8 結束後、步驟 10 重算開盤價前執行）。"""

    def on_daily_settlement_step9(
        self,
        world: MultiCityWorld,
        *,
        day_index: int,
        pre_step9_by_city: Mapping[str, PreStep9CitySnapshot],
    ) -> None:
        ...


@dataclass(frozen=True)
class CrewWagePaymentRecord:
    """單支船隊之每日船員日薪結算紀錄。"""

    fleet_id: str
    owner_account: AccountId
    amount: Money


@dataclass(frozen=True)
class WorldDailySettlementReport:
    """每日第末 tick 全城同步日結算、船員日薪與全世界雙重守恆報告。"""

    day_index: int
    city_reports: tuple[tuple[str, DailyStepReport], ...]
    crew_wage_payments: tuple[CrewWagePaymentRecord, ...]
    money_conservation: ConservationReport
    global_goods_conservation: GlobalGoodsConservationReport


@dataclass(frozen=True)
class TickReport:
    """單一小時（tick）推進回報。"""

    tick_index: int
    day_index: int
    tick_in_day: int
    arrived_fleet_ids: tuple[str, ...]
    auto_route_records: tuple[tuple[str, tuple[AutoRouteActionRecord, ...]], ...]
    departed_fleet_ids: tuple[str, ...]
    daily_settlement: WorldDailySettlementReport | None


@dataclass(frozen=True)
class WorldDayReport:
    """完整一日（N 個 tick ＋ 日終同步結算）回報。"""

    day_index: int
    tick_reports: tuple[TickReport, ...]
    settlement: WorldDailySettlementReport


class MultiCityWorld:
    """多城市、固定航路、船隊與 24 tick 時鐘整合控制器。"""

    def __init__(
        self,
        *,
        config: WorldSimulationConfig,
        sea_chart: SeaChart,
        ledger: Ledger,
        cities: Mapping[str, SingleCitySimulation],
        fleet_registry: FleetRegistry,
        trader_ai_handler: TraderPortHandler | None = None,
        city_expansion_handler: CityExpansionStepHandler | None = None,
        intel_sync_hook: FleetIntelSyncHook | None = None,
        hull_repair_manager: HullRepairManager | None = None,
        harbor_lighterage_manager: HarborLighterageManager | None = None,
        accounting_engine: AccountingEngine | None = None,
        shipbuilding_manager: ShipbuildingManager | None = None,
        maritime_network=None,
        polity_governance=None,
        official_procurement_engine=None,
        tavern_manager=None,
        naval_combat=None,
        pirate_director=None,
        broker_macro_stats=None,
        auto_route_rules: Mapping[str, int] | None = None,
        official_staple_service=None,
        rival_fleet_evolver=None,
        rival_tycoon_director=None,
        rival_build_catalog=None,
        warehouse_keeper=None,
        market_share_engine=None,
        trader_display_names: Mapping[str, str] | None = None,
        property_acquisition_config=None,
        emergency_relief_raw: Mapping[str, Any] | None = None,
        housing_cash_cost_ratio: Fraction | None = None,
        workshop_cash_cost_ratio: Fraction | None = None,
        workshop_cash_cost_ratio_by_tier: Mapping[int, Fraction] | None = None,
        world_seed: int = 0,
    ) -> None:
        if not cities:
            raise ValueError("MultiCityWorld requires at least one city")
        if ledger.money_scale != config.money_scale:
            raise ValueError(
                f"Ledger money_scale {ledger.money_scale} != config.money_scale {config.money_scale}"
            )
        if fleet_registry.qty_scale != config.qty_scale:
            raise ValueError(
                f"FleetRegistry qty_scale {fleet_registry.qty_scale} != config.qty_scale {config.qty_scale}"
            )
        if fleet_registry.money_scale != config.money_scale:
            raise ValueError(
                f"FleetRegistry money_scale {fleet_registry.money_scale} != config.money_scale {config.money_scale}"
            )

        city_map: dict[str, SingleCitySimulation] = {}
        for cid in sorted(cities.keys()):
            sim = cities[cid]
            if sim.city_id != cid:
                raise ValueError(
                    f"City key {cid!r} != SingleCitySimulation.city_id {sim.city_id!r}"
                )
            if not sea_chart.is_port(cid):
                raise ValueError(
                    f"City {cid!r} is not registered as a PORT on SeaChart"
                )
            if sim.ledger is not ledger:
                raise ValueError(
                    f"City {cid!r} does not share the global Ledger instance"
                )
            if sim.city_warehouse.qty_scale != config.qty_scale:
                raise ValueError(
                    f"City {cid!r} qty_scale {sim.city_warehouse.qty_scale} != {config.qty_scale}"
                )
            if sim.city_warehouse.money_scale != config.money_scale:
                raise ValueError(
                    f"City {cid!r} money_scale {sim.city_warehouse.money_scale} != {config.money_scale}"
                )
            city_map[cid] = sim

        from silver_sim.maritime_network import MaritimeNetwork
        from silver_sim.property_acquisition import PropertyAcquisitionConfig

        self._config = config
        self._sea_chart = sea_chart
        self._maritime_network = (
            maritime_network if maritime_network is not None else MaritimeNetwork(sea_chart)
        )
        self._polity_governance = polity_governance
        self._official_procurement_engine = official_procurement_engine
        self._tavern_manager = tavern_manager
        self._naval_combat = naval_combat
        self._pirate_director = pirate_director
        self._broker_macro_stats = broker_macro_stats
        self._official_staple_service = official_staple_service
        self._rival_fleet_evolver = rival_fleet_evolver
        self._rival_tycoon_director = rival_tycoon_director
        self._rival_build_catalog = rival_build_catalog
        self._warehouse_keeper = warehouse_keeper
        self._market_share_engine = market_share_engine
        self._property_acquisition_config = (
            property_acquisition_config
            if property_acquisition_config is not None
            else PropertyAcquisitionConfig()
        )
        self._emergency_relief_rules: dict[str, Any] = _parse_emergency_relief_rules_py(
            emergency_relief_raw
        )
        self._emergency_relief_state: dict[str, Any] = {
            "grants_used": 0,
            "last_grant_day": -1,
            "total_relief_paid_raw": 0,
            "permit_grants_by_circle": {},
            "last_permit_grant_day_by_circle": {},
        }
        self._housing_cash_cost_ratio = housing_cash_cost_ratio
        self._workshop_cash_cost_ratio = workshop_cash_cost_ratio
        self._workshop_cash_cost_ratio_by_tier: dict[int, Fraction] | None = (
            dict(workshop_cash_cost_ratio_by_tier)
            if workshop_cash_cost_ratio_by_tier is not None
            else None
        )
        self._trader_display_names: dict[str, str] = dict(trader_display_names or {})
        self._auto_route_rules: dict[str, int] | None = (
            dict(auto_route_rules) if auto_route_rules is not None else None
        )
        self._ledger = ledger
        self._cities = city_map
        self._city_ids: tuple[str, ...] = tuple(sorted(city_map.keys()))
        self._fleet_registry = fleet_registry
        self._trader_ai_handler = trader_ai_handler
        self._city_expansion_handler = city_expansion_handler
        self._intel_sync_hook = intel_sync_hook
        self._hull_repair_manager = hull_repair_manager
        self._harbor_lighterage_manager = harbor_lighterage_manager
        self._accounting_engine = accounting_engine
        self._shipbuilding_manager = shipbuilding_manager
        self._auto_routes: dict[str, PlayerAutoRoute] = {}
        self._current_tick = 0
        self._current_day = 0
        self._world_seed: int = int(world_seed)
        self._fleet_dwell_until_tick: dict[str, int] = {}
        self._last_tick_warnings: list[str] = []
        self._world_ctx: dict[str, Any] = {
            "current_tick": 0,
            "active_round_index": 1,
        }
        self._day_start_goods: dict[str, Quantity] = self.snapshot_all_goods()
        self._phase_timings: dict[str, float] | None = None
        if self._tavern_manager is not None and self._tavern_manager.enabled:
            self._tavern_manager.ensure_pools(self._cities)
        if self._pirate_director is not None and self._pirate_director.enabled:
            self._pirate_director.ensure_initialized(self)
        if polity_governance is not None:
            for sim in city_map.values():
                sim.set_polity_governance(polity_governance)
        if official_procurement_engine is not None:
            for sim in city_map.values():
                sim.set_official_procurement_engine(official_procurement_engine)
        if shipbuilding_manager is not None:
            def _on_sb_delivery(
                order_id: str,
                good_id: str,
                qty: Quantity,
                gross_amount_raw: int,
            ) -> None:
                assert self._shipbuilding_manager is not None
                self._shipbuilding_manager.receive_buy_order_delivery(
                    order_id=order_id,
                    good_id=good_id,
                    quantity=qty,
                    gross_amount_raw=gross_amount_raw,
                    world=self,
                    current_day=self.active_round_index,
                )

            for sim in city_map.values():
                sim.set_shipbuilding_delivery_callback(_on_sb_delivery)
        if accounting_engine is not None:
            self.set_accounting_engine(accounting_engine)

    def enable_phase_profiling(self) -> dict[str, float]:
        """啟用全系統各階段耗時剖析（零規則影響；僅紀錄各步驟 wall-clock 秒數）。"""
        timings: dict[str, float] = {}
        self._phase_timings = timings
        for sim in self._cities.values():
            sim.set_phase_timings(timings)
        if self._trader_ai_handler is not None:
            setter = getattr(self._trader_ai_handler, "set_phase_timings", None)
            if callable(setter):
                setter(timings)
        if self._intel_sync_hook is not None:
            hook_setter = getattr(self._intel_sync_hook, "set_phase_timings", None)
            if callable(hook_setter):
                hook_setter(timings)
        if self._accounting_engine is not None:
            self._accounting_engine.set_phase_timings(timings)
        return timings

    def phase_timings_snapshot(self) -> dict[str, float]:
        """回傳目前累計的各階段耗時快照（秒）。"""
        if self._phase_timings is None:
            return {}
        return dict(self._phase_timings)

    @property
    def config(self) -> WorldSimulationConfig:
        return self._config

    @property
    def sea_chart(self) -> SeaChart:
        return self._sea_chart

    @property
    def ledger(self) -> Ledger:
        return self._ledger

    @property
    def fleet_registry(self) -> FleetRegistry:
        return self._fleet_registry

    @property
    def hull_repair_manager(self) -> HullRepairManager | None:
        return self._hull_repair_manager

    @property
    def harbor_lighterage_manager(self) -> HarborLighterageManager | None:
        return self._harbor_lighterage_manager

    @property
    def accounting_engine(self) -> AccountingEngine | None:
        return self._accounting_engine

    @property
    def shipbuilding_manager(self) -> ShipbuildingManager | None:
        return self._shipbuilding_manager

    def set_accounting_engine(self, engine: AccountingEngine | None) -> None:
        """掛載或停用獨立會計損益引擎，同步綁定至全城市場／工地、船隊管理器與船塢系統並建立初始存貨基準。"""
        self._accounting_engine = engine
        for sim in self._cities.values():
            sim.set_accounting_engine(engine)
        self._fleet_registry.set_accounting_engine(engine)
        if self._hull_repair_manager is not None:
            self._hull_repair_manager.set_accounting_engine(engine)
        if engine is not None:
            if self._phase_timings is not None:
                engine.set_phase_timings(self._phase_timings)
            engine.capture_initial_baselines(self)

    def upgrade_harbor_to_deep(self, port_id: str) -> bool:
        """預留港口疏浚航道接口：永久將淺水港升級為深水港。"""
        if self._harbor_lighterage_manager is None:
            raise RuntimeError(
                "HarborLighterageManager is not configured on MultiCityWorld"
            )
        return self._harbor_lighterage_manager.upgrade_harbor_to_deep(port_id)

    def upgrade_shipyard_tier(
        self, city_id: str, new_tier: ShipyardTier | str
    ) -> ShipyardTier:
        """預留港口造船廠建築等級升級接口（L4C 僅供玩家／腳本測試呼叫，嚴禁城建 AI 自動呼叫）。"""
        if self._shipbuilding_manager is None:
            raise RuntimeError("ShipbuildingManager is not configured on MultiCityWorld")
        return self._shipbuilding_manager.upgrade_tier(city_id, new_tier)

    def inspect_shipyard(self, city_id: str) -> ShipyardInspectionSnapshot:
        """查詢指定港口造船廠等級、空位、施工船台與可建船型。"""
        if self._shipbuilding_manager is None:
            raise RuntimeError("ShipbuildingManager is not configured on MultiCityWorld")
        depth = (
            self._harbor_lighterage_manager.harbor_depth_of(city_id)
            if self._harbor_lighterage_manager is not None
            else HarborDepth.DEEP
        )
        return self._shipbuilding_manager.inspect_shipyard(city_id, harbor_depth=depth)

    def quote_shipbuilding_order(
        self,
        city_id: str,
        ship_type_id: str,
        *,
        buyer_account: AccountId | None = None,
    ) -> ShipbuildingQuote:
        """試算於指定港口造指定船型之預付總價、工期、實體建材與軍械外包明細（商首自動享 85 折與插隊）。"""
        if self._shipbuilding_manager is None:
            raise RuntimeError("ShipbuildingManager is not configured on MultiCityWorld")
        depth = (
            self._harbor_lighterage_manager.harbor_depth_of(city_id)
            if self._harbor_lighterage_manager is not None
            else HarborDepth.DEEP
        )
        gov_prio, fee_mult = (
            self._polity_governance.governor_shipyard_terms(city_id, buyer_account)
            if buyer_account is not None
            and self._polity_governance is not None
            and self._polity_governance.enabled
            else (False, Fraction(1, 1))
        )
        return self._shipbuilding_manager.quote_order(
            city_id,
            ship_type_id,
            harbor_depth=depth,
            is_governor_priority=gov_prio,
            cash_fee_multiplier=fee_mult,
        )

    def player_order_ship(
        self,
        *,
        player_account: AccountId,
        port_id: str,
        ship_type_id: str,
        target_fleet_id: str | None = None,
    ) -> ShipbuildingOrder:
        """玩家手動向港口造船廠預付下單建造新船（ACTIVE 餘額檢查，立項為 PENDING 保護同 tick 誤點）。"""
        if player_account.account_type is not AccountType.PLAYER:
            raise PermissionError(
                f"player_order_ship requires AccountType.PLAYER, got {player_account}"
            )
        if self._shipbuilding_manager is None:
            raise RuntimeError("ShipbuildingManager is not configured on MultiCityWorld")
        gov_prio, fee_mult = (
            self._polity_governance.governor_shipyard_terms(port_id, player_account)
            if self._polity_governance is not None and self._polity_governance.enabled
            else (False, Fraction(1, 1))
        )
        order = self._shipbuilding_manager.place_order(
            world=self,
            port_id=port_id,
            buyer_account=player_account,
            ship_type_id=ship_type_id,
            target_fleet_id=target_fleet_id,
            enforce_concurrent_limits=False,
            is_governor_priority=gov_prio,
            cash_fee_multiplier=fee_mult,
        )
        if self._warehouse_keeper is not None and self._warehouse_keeper.enabled:
            missing_gids = [
                gid
                for gid in order.physical_required_raw
                if order.remaining_material_raw(gid) > 0
            ]
            if missing_gids:
                self._warehouse_keeper.on_player_construction_started(
                    self, port_id, missing_gids
                )
        return order

    def set_governor_port_policy(
        self,
        *,
        actor_account: AccountId,
        city_id: str,
        tariff_rate: Fraction,
        non_gov_workshop_land_rent_mult: Fraction,
        day_index: int | None = None,
    ) -> dict[str, object]:
        """在任商首切換轄港外商關稅與外商工坊行規地租。"""
        if self._polity_governance is None or not self._polity_governance.enabled:
            raise ValueError("Polity governance is disabled")
        cur_day = self.current_day if day_index is None else day_index
        return self._polity_governance.set_governor_port_policy(
            self,
            actor_account,
            city_id,
            tariff_rate,
            non_gov_workshop_land_rent_mult,
            cur_day,
        )

    def player_cancel_shipbuilding_order(
        self,
        *,
        player_account: AccountId,
        order_id: str,
    ) -> ShipbuildingCancellationReceipt:
        """玩家於尚未排上施工船台開工前退單（同 tick 全額無損；已買料後退回未買料與工錢並完成雙邊會計沖銷）。"""
        if player_account.account_type is not AccountType.PLAYER:
            raise PermissionError(
                f"player_cancel_shipbuilding_order requires AccountType.PLAYER, got {player_account}"
            )
        if self._shipbuilding_manager is None:
            raise RuntimeError("ShipbuildingManager is not configured on MultiCityWorld")
        return self._shipbuilding_manager.cancel_player_order(
            world=self,
            order_id=order_id,
            player_account=player_account,
            round_index=self.active_round_index,
        )

    def player_claim_shipbuilding_order(
        self,
        *,
        player_account: AccountId,
        order_id: str,
        target_fleet_id: str | None = None,
        new_fleet_id: str | None = None,
    ) -> ShipbuildingClaimReceipt:
        """玩家於造船港領取 READY_FOR_PICKUP 新船，併入同港未維修自家船隊或成立新船隊。"""
        if player_account.account_type is not AccountType.PLAYER:
            raise PermissionError(
                f"player_claim_shipbuilding_order requires AccountType.PLAYER, got {player_account}"
            )
        if self._shipbuilding_manager is None:
            raise RuntimeError("ShipbuildingManager is not configured on MultiCityWorld")
        return self._shipbuilding_manager.claim_order(
            world=self,
            order_id=order_id,
            claimant_account=player_account,
            target_fleet_id=target_fleet_id,
            new_fleet_id=new_fleet_id,
            current_day=self.active_round_index,
            current_tick=self._current_tick,
        )

    def list_shipbuilding_orders(
        self,
        *,
        port_id: str | None = None,
        buyer_account: AccountId | None = None,
        status: ShipbuildingStatus | None = None,
    ) -> tuple[ShipbuildingOrder, ...]:
        """查詢全海圖或特定港口／業主之造船訂單進度。"""
        if self._shipbuilding_manager is None:
            return ()
        return self._shipbuilding_manager.list_orders(
            port_id=port_id,
            buyer_account=buyer_account,
            status=status,
        )

    @property
    def current_tick(self) -> int:
        return self._current_tick

    @property
    def current_day(self) -> int:
        return self._current_day

    @property
    def active_round_index(self) -> int:
        """目前正在進行中的交易／結算日編號（第 1 日 = 1）。"""
        return self._current_day + 1

    @property
    def intel_sync_hook(self) -> FleetIntelSyncHook | None:
        return self._intel_sync_hook

    @property
    def auto_route_rules(self) -> dict[str, int] | None:
        return dict(self._auto_route_rules) if self._auto_route_rules is not None else None

    @property
    def maritime_network(self):
        return self._maritime_network

    @property
    def polity_governance(self):
        return self._polity_governance

    @property
    def official_procurement_engine(self):
        return self._official_procurement_engine

    @property
    def tavern_manager(self):
        return self._tavern_manager

    @property
    def naval_combat(self):
        return self._naval_combat

    @property
    def broker_macro_stats(self):
        return self._broker_macro_stats

    @property
    def pirate_director(self):
        return self._pirate_director

    @property
    def official_staple_service(self):
        return self._official_staple_service

    @property
    def rival_fleet_evolver(self):
        return self._rival_fleet_evolver

    @property
    def rival_tycoon_director(self):
        return self._rival_tycoon_director

    @property
    def rival_build_catalog(self):
        return self._rival_build_catalog

    def set_rival_tycoon_director(self, director) -> None:
        self._rival_tycoon_director = director

    def set_rival_build_catalog(self, catalog) -> None:
        self._rival_build_catalog = catalog

    @property
    def warehouse_keeper(self):
        return self._warehouse_keeper

    def set_warehouse_keeper(self, keeper) -> None:
        self._warehouse_keeper = keeper

    @property
    def world_seed(self) -> int:
        return self._world_seed

    @property
    def last_tick_warnings(self) -> tuple[str, ...]:
        return tuple(self._last_tick_warnings)

    def _sync_world_ctx_clock(self) -> None:
        self._world_ctx["current_tick"] = self._current_tick
        self._world_ctx["active_round_index"] = self._current_day + 1

    def _rollback_tick_clock(self, prev_tick: int) -> None:
        self._current_tick = prev_tick
        self._sync_world_ctx_clock()

    def _halt_fleet_to_standby(self, fleet: Fleet, reason: str) -> None:
        self._last_tick_warnings.append(f"fleet={fleet.fleet_id}: {reason}")
        self.set_fleet_dwell_until_tick(fleet.fleet_id, 0)
        route = self._auto_routes.get(fleet.fleet_id)
        if route is not None and route.enabled:
            route.pause_with_alert(
                "engine_fault",
                fleet.current_port_id or "",
                self._current_tick,
                self._current_day,
            )

    def get_fleet_dwell_until_tick(self, fleet_id: str) -> int:
        val = self._fleet_dwell_until_tick.get(fleet_id, 0)
        return val if val > 0 else 0

    def set_fleet_dwell_until_tick(self, fleet_id: str, until_tick: int) -> None:
        if until_tick > 0:
            self._fleet_dwell_until_tick[fleet_id] = int(until_tick)
        else:
            self._fleet_dwell_until_tick.pop(fleet_id, None)

    def is_fleet_dwelling(
        self, fleet_id: str, current_tick: int | None = None
    ) -> bool:
        tick = self._current_tick if current_tick is None else int(current_tick)
        until_tick = self._fleet_dwell_until_tick.get(fleet_id, 0)
        return until_tick > 0 and tick < until_tick

    def export_save_state(self) -> dict[str, Any]:
        """匯出核心協調層可持久化狀態（供存檔／回放與 G32A 無損讀寫驗證）。"""
        dwell_clean = {
            fid: int(until)
            for fid, until in sorted(self._fleet_dwell_until_tick.items())
            if int(until) > 0
        }
        director_state = (
            self._rival_tycoon_director.snapshot_state()
            if self._rival_tycoon_director is not None
            and hasattr(self._rival_tycoon_director, "snapshot_state")
            else None
        )
        keeper_state = (
            self._warehouse_keeper.snapshot_state()
            if self._warehouse_keeper is not None
            and hasattr(self._warehouse_keeper, "snapshot_state")
            else None
        )
        official_state = (
            self._official_staple_service.snapshot_state()
            if self._official_staple_service is not None
            and hasattr(self._official_staple_service, "snapshot_state")
            else None
        )
        evolver_state = (
            self._rival_fleet_evolver.snapshot_state()
            if self._rival_fleet_evolver is not None
            and hasattr(self._rival_fleet_evolver, "snapshot_state")
            else None
        )
        market_share_state = (
            self._market_share_engine.export_save_state()
            if self._market_share_engine is not None
            and hasattr(self._market_share_engine, "export_save_state")
            else None
        )
        return {
            "current_tick": self._current_tick,
            "current_day": self._current_day,
            "world_seed": self._world_seed,
            "fleet_dwell_until_tick": dwell_clean,
            "official_staple_service": official_state,
            "rival_fleet_evolver": evolver_state,
            "rival_tycoon_director": director_state,
            "warehouse_keeper": keeper_state,
            "market_share": market_share_state,
        }

    def restore_save_state(self, state: Mapping[str, Any] | None) -> None:
        """從存檔狀態字典還原核心協調層狀態；缺少新欄位時安全退回預設值。"""
        if not state:
            return
        if "world_seed" in state:
            self._world_seed = int(state["world_seed"])
        self._fleet_dwell_until_tick.clear()
        raw_dwell = state.get("fleet_dwell_until_tick")
        if isinstance(raw_dwell, Mapping):
            for fid, until in raw_dwell.items():
                until_int = int(until)
                if until_int > 0:
                    self._fleet_dwell_until_tick[str(fid)] = until_int
        if (
            self._official_staple_service is not None
            and isinstance(state.get("official_staple_service"), Mapping)
            and hasattr(self._official_staple_service, "restore_state")
        ):
            self._official_staple_service.restore_state(state["official_staple_service"])
        if (
            self._rival_fleet_evolver is not None
            and isinstance(state.get("rival_fleet_evolver"), Mapping)
            and hasattr(self._rival_fleet_evolver, "restore_state")
        ):
            self._rival_fleet_evolver.restore_state(state["rival_fleet_evolver"])
        if (
            self._rival_tycoon_director is not None
            and isinstance(state.get("rival_tycoon_director"), Mapping)
            and hasattr(self._rival_tycoon_director, "restore_state")
        ):
            self._rival_tycoon_director.restore_state(state["rival_tycoon_director"])
        if (
            self._warehouse_keeper is not None
            and isinstance(state.get("warehouse_keeper"), Mapping)
            and hasattr(self._warehouse_keeper, "restore_state")
        ):
            self._warehouse_keeper.restore_state(state["warehouse_keeper"])
        if (
            self._market_share_engine is not None
            and isinstance(state.get("market_share"), Mapping)
            and hasattr(self._market_share_engine, "restore_save_state")
        ):
            self._market_share_engine.restore_save_state(state["market_share"])
        elif (
            self._market_share_engine is not None
            and hasattr(self._market_share_engine, "restore_save_state")
        ):
            self._market_share_engine.restore_save_state({})
        if "current_tick" in state:
            self._current_tick = int(state["current_tick"])
        if "current_day" in state:
            self._current_day = int(state["current_day"])
        self._sync_world_ctx_clock()
        self._sync_chokepoint_docked_buckets()

    def _sync_chokepoint_docked_buckets(self) -> None:
        """確保所有停泊於海上要衝之船隊皆正確登記於該要衝空間碰撞桶槽。"""
        if self._maritime_network is None:
            return
        for fl in self._fleet_registry.list_fleets():
            if (
                fl.status is FleetStatus.DOCKED
                and fl.current_port_id is not None
                and not self._sea_chart.is_port(fl.current_port_id)
            ):
                cp_b = self._maritime_network.chokepoint_bucket_id(fl.current_port_id)
                if cp_b > 0:
                    self._maritime_network.register_fleet_bucket(fl.fleet_id, cp_b)

    def get_merchant_warehouse(
        self, owner_type: WarehouseOwnerType, city_id: str, owner_id: str
    ) -> Warehouse | None:
        city = self.get_city(city_id)
        wid = WarehouseId(owner_type, city_id, owner_id)
        if wid not in city.warehouse_registry.list_warehouse_ids():
            return None
        return city.warehouse_registry.get_warehouse(wid)

    def get_trader_warehouse(
        self, city_id: str, trader_id: str
    ) -> Warehouse | None:
        return self.get_merchant_warehouse(WarehouseOwnerType.TRADER, city_id, trader_id)

    def establish_trader_warehouse(
        self, *, trader_id: str, city_id: str, fee_raw: int
    ) -> bool:
        """宿敵開立私家商棧（比照玩家繳交同等開棧費至 CITY_TREASURY／CITY，zero-raw 會計入帳）。"""
        if self.get_trader_warehouse(city_id, trader_id) is not None:
            return False
        acct = AccountId(AccountType.TRADER, trader_id)
        city = self.get_city(city_id)
        bal_raw = self._ledger.balance_of(acct).raw
        if bal_raw < fee_raw:
            return False
        if fee_raw > 0:
            ct_acct = getattr(city, "municipal_treasury_account", None)
            recp = (
                ct_acct
                if ct_acct is not None and ct_acct != city.city_account
                else city.city_account
            )
            self._ledger.transfer(
                self._current_day,
                TransferSpec(
                    category=MoneyFlowCategory.LAND_RENT,
                    from_account=acct,
                    to_account=recp,
                    amount=Money(raw=fee_raw, scale=self._config.money_scale),
                    nature=ExpenseNature.ACTIVE,
                    memo=f"warehouse_establish:{city_id}:{trader_id}",
                ),
            )
            if self._accounting_engine is not None:
                self._accounting_engine.record_land_rent_transfer(
                    payer_account=acct,
                    recipient_account=recp,
                    amount_raw=fee_raw,
                )
        city.warehouse_registry.create_warehouse(
            WarehouseId(WarehouseOwnerType.TRADER, city_id, trader_id)
        )
        return True

    @property
    def official_staple_trader_ids(self) -> frozenset[str]:
        if self._official_staple_service is None:
            return frozenset()
        return self._official_staple_service.official_trader_ids

    @property
    def trader_display_names(self) -> Mapping[str, str]:
        return self._trader_display_names

    def display_name_of_trader(self, trader_id: str) -> str:
        return self._trader_display_names.get(trader_id, trader_id)

    def has_player_warehouse(self, city_id: str, player_id: str) -> bool:
        return self.get_player_warehouse(city_id, player_id) is not None

    @property
    def trader_ai_handler(self) -> TraderPortHandler | None:
        return self._trader_ai_handler

    def set_trader_ai_handler(self, handler: TraderPortHandler | None) -> None:
        self._trader_ai_handler = handler
        if self._phase_timings is not None and handler is not None:
            setter = getattr(handler, "set_phase_timings", None)
            if callable(setter):
                setter(self._phase_timings)

    def market_share_engine(self) -> Any:
        return self._market_share_engine

    def set_market_share_engine(self, engine: Any) -> None:
        self._market_share_engine = engine

    def get_market_share_snapshot(self) -> dict[str, Any]:
        if self._market_share_engine is None:
            return {}
        return dict(self._market_share_engine.snapshot())

    def get_merchant_title_summary(self, owner_key: str) -> dict[str, Any]:
        if self._market_share_engine is None:
            return {}
        return dict(self._market_share_engine.get_merchant_title_summary(owner_key))

    def set_city_expansion_handler(
        self, handler: CityExpansionStepHandler | None
    ) -> None:
        self._city_expansion_handler = handler

    def set_intel_sync_hook(self, hook: FleetIntelSyncHook | None) -> None:
        self._intel_sync_hook = hook
        if self._phase_timings is not None and hook is not None:
            setter = getattr(hook, "set_phase_timings", None)
            if callable(setter):
                setter(self._phase_timings)

    def get_city(self, city_id: str) -> SingleCitySimulation:
        if city_id not in self._cities:
            raise KeyError(f"Unknown city: {city_id!r}")
        return self._cities[city_id]

    def list_city_ids(self) -> tuple[str, ...]:
        return self._city_ids

    def get_player_warehouse(
        self, city_id: str, player_id: str
    ) -> Warehouse | None:
        city = self.get_city(city_id)
        wid = WarehouseId(WarehouseOwnerType.PLAYER, city_id, player_id)
        if wid not in city.warehouse_registry.list_warehouse_ids():
            return None
        return city.warehouse_registry.get_warehouse(wid)

    def all_warehouses(self) -> tuple[Warehouse, ...]:
        warehouses: list[Warehouse] = []
        for cid in self.list_city_ids():
            reg = self._cities[cid].warehouse_registry
            for wid in reg.list_warehouse_ids():
                warehouses.append(reg.get_warehouse(wid))
        return tuple(warehouses)

    def snapshot_all_goods(self) -> dict[str, Quantity]:
        return snapshot_global_goods(
            warehouses=self.all_warehouses(),
            fleets=self._fleet_registry.list_fleets(),
            qty_scale=self._config.qty_scale,
        )

    # === 玩家自動循環貿易航線管理（§7.4） ===

    def _fleet_pnl_snapshot(self, fleet_id: str) -> dict[str, int] | None:
        if self._accounting_engine is None:
            return None
        b = self._accounting_engine.fleet_bucket_of(fleet_id)
        return {
            "sales_revenue_raw": int(b.sales_revenue_raw),
            "cogs_raw": int(b.cogs_raw),
            "trade_tax_raw": int(b.trade_tax_raw),
            "crew_wages_raw": int(b.crew_wages_raw),
            "ship_repair_raw": int(b.ship_repair_raw),
            "sailor_recruitment_raw": int(b.sailor_recruitment_raw),
            "armory_supply_raw": int(b.armory_supply_raw),
            "lighterage_fee_raw": int(b.lighterage_fee_raw),
        }

    def _sync_route_pnl(self, fleet_id: str, *, apply_delta: bool) -> None:
        route = self._auto_routes.get(fleet_id)
        if route is None:
            return
        snap = self._fleet_pnl_snapshot(fleet_id)
        if snap is not None:
            route.sync_route_pnl_from_fleet_bucket(snap, apply_delta=apply_delta)

    def _has_active_auto_route(self, fleet: Fleet) -> bool:
        if fleet.owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            return False
        route = self._auto_routes.get(fleet.fleet_id)
        return route is not None and route.enabled

    def _has_active_player_auto_route(self, fleet: Fleet) -> bool:
        return self._has_active_auto_route(fleet)

    def set_merchant_auto_route(
        self, fleet_id: str, auto_route: PlayerAutoRoute, *, preserve_pnl: bool = False
    ) -> None:
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            raise FleetOwnershipError(
                f"Cannot attach MerchantAutoRoute to fleet {fleet_id!r} owned by {fleet.owner_account}"
            )
        prev = self._auto_routes.get(fleet_id)
        snap = self._fleet_pnl_snapshot(fleet_id)
        if preserve_pnl and prev is not None:
            if snap is not None:
                prev.sync_route_pnl_from_fleet_bucket(snap, apply_delta=prev.enabled)
            auto_route._route_pnl_bucket = dict(prev.route_pnl_bucket)  # noqa: SLF001
            auto_route._pnl_last_snapshot = dict(snap) if snap is not None else None  # noqa: SLF001
        else:
            auto_route.reset_route_pnl_stats(snap)
        self._auto_routes[fleet_id] = auto_route

    def set_player_auto_route(
        self, fleet_id: str, auto_route: PlayerAutoRoute, *, preserve_pnl: bool = False
    ) -> None:
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.owner_account.account_type is not AccountType.PLAYER:
            raise FleetOwnershipError(
                f"Cannot attach PlayerAutoRoute to non-player fleet {fleet_id!r}"
            )
        self.set_merchant_auto_route(fleet_id, auto_route, preserve_pnl=preserve_pnl)
        if auto_route.enabled:
            fleet.clear_queued_departure()

    def get_player_auto_route(self, fleet_id: str) -> PlayerAutoRoute | None:
        return self._auto_routes.get(fleet_id)

    def reset_player_auto_route_pnl(self, fleet_id: str) -> None:
        route = self._auto_routes.get(fleet_id)
        if route is None:
            raise KeyError(f"No auto route attached to fleet {fleet_id!r}")
        route.reset_route_pnl_stats(self._fleet_pnl_snapshot(fleet_id))

    def pause_player_auto_route(self, fleet_id: str) -> None:
        route = self._auto_routes.get(fleet_id)
        if route is None:
            raise KeyError(f"No auto route attached to fleet {fleet_id!r}")
        self._sync_route_pnl(fleet_id, apply_delta=route.enabled)
        route.pause()

    def resume_player_auto_route(self, fleet_id: str) -> None:
        route = self._auto_routes.get(fleet_id)
        if route is None:
            raise KeyError(f"No auto route attached to fleet {fleet_id!r}")
        self._sync_route_pnl(fleet_id, apply_delta=False)
        route.resume()
        if fleet_id in self._fleet_registry.list_fleet_ids():
            self._fleet_registry.get_fleet(fleet_id).clear_queued_departure()

    def clear_merchant_auto_route(self, fleet_id: str) -> None:
        self._auto_routes.pop(fleet_id, None)

    def clear_player_auto_route(self, fleet_id: str) -> None:
        self._auto_routes.pop(fleet_id, None)

    # === 玩家停港手動操作便利入口（§7.4） ===

    def player_buy_for_fleet(
        self,
        *,
        fleet_id: str,
        good_id: str,
        quantity: Quantity,
    ) -> TradeReceipt:
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.current_port_id is None:
            raise ValueError(f"Fleet {fleet_id!r} is sailing")
        market = self.get_city(fleet.current_port_id).market
        return fleet_buy_from_market(
            fleet=fleet,
            market=market,
            round_index=self.active_round_index,
            current_tick=self._current_tick,
            good_id=good_id,
            quantity=quantity,
            per_good_spaces=self._config.per_good_cargo_spaces,
            default_good_cargo_space=self._config.default_good_cargo_space,
        )

    def player_sell_from_fleet(
        self,
        *,
        fleet_id: str,
        good_id: str,
        quantity: Quantity,
    ) -> TradeReceipt:
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.current_port_id is None:
            raise ValueError(f"Fleet {fleet_id!r} is sailing")
        market = self.get_city(fleet.current_port_id).market
        return fleet_sell_to_market(
            fleet=fleet,
            market=market,
            round_index=self.active_round_index,
            good_id=good_id,
            quantity=quantity,
        )

    def player_load_from_warehouse(
        self,
        *,
        fleet_id: str,
        good_id: str,
        quantity: Quantity,
    ) -> Money:
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.current_port_id is None:
            raise ValueError(f"Fleet {fleet_id!r} is sailing")
        wh = self.get_player_warehouse(
            fleet.current_port_id, fleet.owner_account.entity_id
        )
        if wh is None:
            raise KeyError(
                f"Player {fleet.owner_account.entity_id!r} has no warehouse at {fleet.current_port_id!r}"
            )
        return transfer_warehouse_to_fleet(
            fleet=fleet,
            warehouse=wh,
            current_tick=self._current_tick,
            good_id=good_id,
            quantity=quantity,
            per_good_spaces=self._config.per_good_cargo_spaces,
            default_good_cargo_space=self._config.default_good_cargo_space,
        )

    def player_unload_to_warehouse(
        self,
        *,
        fleet_id: str,
        good_id: str,
        quantity: Quantity,
    ) -> Money:
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.current_port_id is None:
            raise ValueError(f"Fleet {fleet_id!r} is sailing")
        wh = self.get_player_warehouse(
            fleet.current_port_id, fleet.owner_account.entity_id
        )
        if wh is None:
            raise KeyError(
                f"Player {fleet.owner_account.entity_id!r} has no warehouse at {fleet.current_port_id!r}"
            )
        return transfer_fleet_to_warehouse(
            fleet=fleet,
            warehouse=wh,
            good_id=good_id,
            quantity=quantity,
        )

    def depart_fleet_with_hooks(
        self,
        *,
        fleet_id: str,
        destination_port_id: str,
        current_tick: int | None = None,
        waypoints: Iterable[str] | None = None,
    ) -> VoyageState:
        """執行船隊出航（支援 O(1) 路由表與 Shift 中繼要衝繞行、登記空間桶槽、並觸發牙行離港快照）。"""
        tick = self._current_tick if current_tick is None else current_tick
        fleet = self._fleet_registry.get_fleet(fleet_id)
        origin_port_id = fleet.current_port_id
        hull_cfg = (
            self._hull_repair_manager.config
            if self._hull_repair_manager is not None
            else None
        )
        route_ovr = None
        if origin_port_id is not None and self._maritime_network is not None:
            if waypoints:
                route_ovr = self._maritime_network.route_via_waypoints(
                    origin_port_id, destination_port_id, waypoints
                )
            else:
                route_ovr = self._maritime_network.shortest_route_fast(
                    origin_port_id, destination_port_id
                )
        undercrew_floor = (
            self._tavern_manager.config.undercrew_speed_floor_ratio
            if self._tavern_manager is not None
            else Fraction(1, 2)
        )
        is_cp_origin = (
            origin_port_id is not None and not self._sea_chart.is_port(origin_port_id)
        )
        eff_min_stay = 0 if is_cp_origin else self._config.port_min_stay_ticks
        eff_zero_stay = is_cp_origin or (
            self._config.zero_port_stay_without_cargo
            and fleet.owner_account.account_type is AccountType.PLAYER
        )
        voyage = self._fleet_registry.depart_fleet(
            fleet_id=fleet_id,
            destination_port_id=destination_port_id,
            sea_chart=self._sea_chart,
            current_tick=tick,
            port_min_stay_ticks=eff_min_stay,
            min_voyage_ticks=self._config.min_voyage_ticks,
            hull_config=hull_cfg,
            route_override=route_ovr,
            undercrew_floor_ratio=undercrew_floor,
            zero_stay_if_no_cargo=eff_zero_stay,
        )
        fleet.clear_queued_departure()
        self.set_fleet_dwell_until_tick(fleet_id, 0)
        if self._maritime_network is not None and voyage.route.segments:
            b_id = self._maritime_network.bucket_id_for_lane_dot(
                voyage.route.segments[0], 0
            )
            fleet.set_voyage_bucket_id(b_id)
            self._maritime_network.register_fleet_bucket(fleet_id, b_id)
        if self._hull_repair_manager is not None:
            self._hull_repair_manager.record_departure(fleet, current_tick=tick)
        if (
            self._intel_sync_hook is not None
            and origin_port_id is not None
            and origin_port_id in self._cities
        ):
            self._intel_sync_hook.on_fleet_departure(
                self, fleet, origin_port_id, tick
            )
        return voyage

    def _fleet_effective_zero_stay_and_min_stay(self, fleet: Fleet) -> tuple[int, bool]:
        """計算船隊當前駐泊點之有效最少停泊時數與零動貨免停留旗標。"""
        if fleet.current_port_id is not None and not self._sea_chart.is_port(
            fleet.current_port_id
        ):
            return 0, True
        zero_stay = bool(
            self._config.zero_port_stay_without_cargo
            and fleet.owner_account.account_type is AccountType.PLAYER
        )
        return self._config.port_min_stay_ticks, zero_stay

    def queue_fleet_departure(
        self,
        fleet_id: str,
        destination_id: str,
        waypoints: tuple[str, ...] = (),
        *,
        current_tick: int | None = None,
    ) -> None:
        """G34A M1：預約自動啟航（允許於修船／駁船／裝卸倒數期間寫入並覆蓋舊預約）。"""
        tick = self._current_tick if current_tick is None else current_tick
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} is not docked and cannot queue departure"
            )
        origin_id = fleet.current_port_id
        if destination_id == origin_id:
            raise ValueError(
                f"Queued destination {destination_id!r} must differ from current node"
            )
        wp_tuple = tuple(str(w) for w in waypoints if str(w))
        if self._maritime_network is not None:
            if wp_tuple:
                self._maritime_network.route_via_waypoints(
                    origin_id, destination_id, wp_tuple
                )
            else:
                self._maritime_network.shortest_route_fast(origin_id, destination_id)
        else:
            if wp_tuple:
                self._sea_chart.route_via_waypoints(
                    origin_id, destination_id, wp_tuple
                )
            else:
                self._sea_chart.shortest_route_any_node(origin_id, destination_id)
        if self._hull_repair_manager is not None and not fleet.is_repairing(tick):
            red_ratio = self._hull_repair_manager.config.red_zone_mandatory_ratio
            if fleet.min_hull_ratio <= red_ratio:
                raise FleetHullTooDamagedError(
                    f"Fleet {fleet_id!r} hull ratio {fleet.min_hull_ratio} is in mandatory red zone"
                )
        fleet.set_queued_departure(destination_id, wp_tuple)

    def clear_queued_fleet_departure(self, fleet_id: str) -> None:
        """G34A M1：取消船隊預約自動啟航。"""
        fleet = self._fleet_registry.get_fleet(fleet_id)
        fleet.clear_queued_departure()

    def _execute_queued_departures(
        self, tick_idx: int, departed_ids: list[str]
    ) -> None:
        """G34A M1：於可離港時刻自動執行預約啟航；前置檢查失敗則清除預約並寫入警告。"""
        for fl in self._fleet_registry.list_fleets():
            if fl.status is not FleetStatus.DOCKED or not fl.queued_destination_id:
                continue
            if fl.in_combat or fl.is_repairing(tick_idx):
                continue
            eff_min_stay, eff_zero_stay = self._fleet_effective_zero_stay_and_min_stay(fl)
            if tick_idx < fl.earliest_departure_tick(
                eff_min_stay, zero_stay_if_no_cargo=eff_zero_stay
            ):
                continue
            dest_id = fl.queued_destination_id
            wps = fl.queued_waypoints
            fl.clear_queued_departure()
            if (
                self._hull_repair_manager is not None
                and fl.min_hull_ratio <= self._hull_repair_manager.config.red_zone_mandatory_ratio
            ):
                self._last_tick_warnings.append(
                    f"fleet={fl.fleet_id}: queued departure to {dest_id} cancelled (hull red zone)"
                )
                continue
            if not fl.has_min_crew_to_depart:
                self._last_tick_warnings.append(
                    f"fleet={fl.fleet_id}: queued departure to {dest_id} cancelled (insufficient crew)"
                )
                continue
            try:
                self.depart_fleet_with_hooks(
                    fleet_id=fl.fleet_id,
                    destination_port_id=dest_id,
                    current_tick=tick_idx,
                    waypoints=wps,
                )
                departed_ids.append(fl.fleet_id)
            except (
                RouteNotFoundError,
                FleetHullTooDamagedError,
                FleetInsufficientCrewError,
                ValueError,
            ) as exc:
                self._last_tick_warnings.append(
                    f"fleet={fl.fleet_id}: queued departure to {dest_id} cancelled ({exc})"
                )

    def _make_reroute_finder(self):
        if self._maritime_network is not None:
            mn = self._maritime_network
            return lambda start_id, target_id, wps: (
                mn.route_via_waypoints(start_id, target_id, wps)
                if wps
                else mn.shortest_route_fast(start_id, target_id)
            )
        sc = self._sea_chart
        return lambda start_id, target_id, wps: (
            sc.route_via_waypoints(start_id, target_id, wps)
            if wps
            else sc.shortest_route_any_node(start_id, target_id)
        )

    def _blocked_chokepoints_tuple(self) -> tuple[str, ...]:
        if self._maritime_network is None:
            return ()
        return tuple(sorted(self._maritime_network.blocked_chokepoints))

    def preview_mid_voyage_reroute(
        self,
        fleet_id: str,
        target_node_id: str,
        waypoints: tuple[str, ...] = (),
    ) -> dict[str, Any]:
        """G34A M3：純唯讀試算航行中途改道方案（不改變任何船隊狀態）。"""
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.SAILING or fleet.voyage is None:
            return {"ok": False, "error": "fleet_not_sailing"}
        if fleet.in_combat:
            return {"ok": False, "error": "fleet_in_combat"}
        wp_tuple = tuple(str(w) for w in waypoints if str(w))
        try:
            plan = compute_mid_voyage_reroute_plan(
                fleet.voyage,
                target_node_id,
                waypoints=wp_tuple,
                min_voyage_ticks=self._config.min_voyage_ticks,
                route_finder=self._make_reroute_finder(),
                sea_chart=self._sea_chart,
                blocked_chokepoints=self._blocked_chokepoints_tuple(),
            )
        except RouteNotFoundError as exc:
            return {"ok": False, "error": str(exc)}
        rem = plan.new_voyage.remaining_total_cells
        rem_raw = (rem.numerator * CELL_PROGRESS_SCALE) // rem.denominator
        cur_seg = fleet.voyage.route.segments[fleet.voyage.current_segment_index]
        pivot_node = (
            cur_seg.from_node_id
            if plan.branch == "turnaround"
            else cur_seg.to_node_id
        )
        auto_route = self._auto_routes.get(fleet_id)
        pauses_auto = bool(
            fleet.owner_account.account_type is AccountType.PLAYER
            and auto_route is not None
            and auto_route.enabled
        )
        return {
            "ok": True,
            "chosen_branch": plan.branch,
            "pivot_node_id": pivot_node,
            "target_node_id": target_node_id,
            "remaining_cells_raw": rem_raw,
            "eta_ticks": plan.new_voyage.eta_ticks,
            "pauses_auto_route": pauses_auto,
        }

    def reroute_sailing_fleet(
        self,
        fleet_id: str,
        target_node_id: str,
        waypoints: tuple[str, ...] = (),
    ) -> VoyageState:
        """G34A M3：執行航行中途小航點雙向比短即時改道，並保留 departed_tick 與累計磨損。"""
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.SAILING or fleet.voyage is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} is not sailing and cannot reroute"
            )
        if fleet.in_combat:
            raise FleetInCombatError(
                f"Fleet {fleet_id!r} is in combat and cannot reroute"
            )
        wp_tuple = tuple(str(w) for w in waypoints if str(w))
        plan = compute_mid_voyage_reroute_plan(
            fleet.voyage,
            target_node_id,
            waypoints=wp_tuple,
            min_voyage_ticks=self._config.min_voyage_ticks,
            route_finder=self._make_reroute_finder(),
            sea_chart=self._sea_chart,
            blocked_chokepoints=self._blocked_chokepoints_tuple(),
        )
        fleet.replace_voyage(plan.new_voyage)
        if self._maritime_network is not None and plan.new_voyage.route.segments:
            seg = plan.new_voyage.route.segments[plan.new_voyage.current_segment_index]
            b_id = self._maritime_network.bucket_id_for_lane_dot(
                seg, plan.new_voyage.dot_idx
            )
            fleet.set_voyage_bucket_id(b_id)
            self._maritime_network.register_fleet_bucket(fleet_id, b_id)
        if fleet.owner_account.account_type is AccountType.PLAYER:
            auto_route = self._auto_routes.get(fleet_id)
            if auto_route is not None and auto_route.enabled:
                self.pause_player_auto_route(fleet_id)
        return plan.new_voyage

    def fleet_effective_speed(self, fleet: Fleet) -> Fraction:
        """查詢船隊目前有效航速（已計入黃燈線性降速與缺員跛行倍率）。"""
        undercrew_floor = (
            self._tavern_manager.config.undercrew_speed_floor_ratio
            if self._tavern_manager is not None
            else Fraction(1, 2)
        )
        hull_cfg = (
            self._hull_repair_manager.config
            if self._hull_repair_manager is not None
            else None
        )
        return fleet.effective_speed_cells_per_tick(
            hull_cfg, undercrew_floor_ratio=undercrew_floor
        )

    def fleet_requires_mandatory_repair(self, fleet: Fleet) -> bool:
        """回傳船隊是否觸發紅線危船（<= 20%）禁航／強制進塢門檻。"""
        if self._hull_repair_manager is None:
            return False
        return self._hull_repair_manager.fleet_requires_mandatory_repair(fleet)

    def quote_fleet_repair(
        self,
        *,
        fleet_id: str,
        target_ratio: Fraction | None = None,
    ) -> FleetRepairQuote:
        """於船隊目前停靠港口估算進塢維修費用明細與工期。"""
        if self._hull_repair_manager is None:
            raise RuntimeError("HullRepairManager is not configured on MultiCityWorld")
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} must be docked to quote repair"
            )
        return self._hull_repair_manager.quote_fleet_repair(
            fleet, fleet.current_port_id, target_ratio=target_ratio
        )

    def player_repair_fleet(
        self,
        *,
        fleet_id: str,
        target_ratio: Fraction | None = None,
    ) -> FleetRepairReceipt:
        """玩家手動下令停港船隊進塢維修（絕不自動觸發，支援指定部分或滿耐久修復，預設定價 ACTIVE 扣款）。"""
        if self._hull_repair_manager is None or not self._hull_repair_manager.enabled:
            raise RuntimeError("Hull wear and repair is not enabled")
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.owner_account.account_type is not AccountType.PLAYER:
            raise FleetOwnershipError(
                f"player_repair_fleet only supports PLAYER fleets, got {fleet.owner_account}"
            )
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} must be docked to repair"
            )
        resolved_target = (
            self._hull_repair_manager.config.routine_repair_target_ratio
            if target_ratio is None
            else target_ratio
        )
        expense_nature = (
            ExpenseNature.PASSIVE
            if self._hull_repair_manager.config.allow_manual_negative_repair_overdraft
            else ExpenseNature.ACTIVE
        )
        return self._hull_repair_manager.execute_repair(
            fleet,
            fleet.current_port_id,
            ledger=self._ledger,
            round_index=self.active_round_index,
            current_tick=self._current_tick,
            port_min_stay_ticks=self._config.port_min_stay_ticks,
            target_ratio=resolved_target,
            trigger_kind=RepairTriggerKind.MANUAL,
            expense_nature=expense_nature,
        )

    def player_emergency_repair_fleet(
        self,
        *,
        fleet_id: str,
    ) -> FleetRepairReceipt:
        """玩家手動緊急賒帳急救（僅限紅線 <= 20% 且現金不足修至 40% 時允許被動掛帳保底出紅線）。"""
        if self._hull_repair_manager is None or not self._hull_repair_manager.enabled:
            raise RuntimeError("Hull wear and repair is not enabled")
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.owner_account.account_type is not AccountType.PLAYER:
            raise FleetOwnershipError(
                f"player_emergency_repair_fleet only supports PLAYER fleets, got {fleet.owner_account}"
            )
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} must be docked for emergency repair"
            )
        cfg = self._hull_repair_manager.config
        if fleet.min_hull_ratio > cfg.red_zone_mandatory_ratio:
            raise ValueError(
                f"Emergency credit repair only allowed at red zone (<= {cfg.red_zone_mandatory_ratio}), "
                f"got min_hull_ratio={fleet.min_hull_ratio}"
            )
        quote = self._hull_repair_manager.quote_fleet_repair(
            fleet, fleet.current_port_id, target_ratio=cfg.emergency_repair_target_ratio
        )
        bal = self._ledger.balance_of(fleet.owner_account)
        if bal >= quote.total_cost:
            raise ValueError(
                f"Cash balance {bal} is sufficient for {quote.total_cost}; "
                "use player_repair_fleet instead of emergency overdraft"
            )
        return self._hull_repair_manager.execute_repair(
            fleet,
            fleet.current_port_id,
            ledger=self._ledger,
            round_index=self.active_round_index,
            current_tick=self._current_tick,
            port_min_stay_ticks=self._config.port_min_stay_ticks,
            target_ratio=cfg.emergency_repair_target_ratio,
            trigger_kind=RepairTriggerKind.MANUAL_EMERGENCY,
            expense_nature=ExpenseNature.PASSIVE,
        )

    def player_depart_fleet(
        self,
        *,
        fleet_id: str,
        destination_port_id: str,
        waypoints: Iterable[str] | None = None,
    ) -> VoyageState:
        return self.depart_fleet_with_hooks(
            fleet_id=fleet_id,
            destination_port_id=destination_port_id,
            current_tick=self._current_tick,
            waypoints=waypoints,
        )

    def player_merge_fleets(
        self, *, target_fleet_id: str, source_fleet_id: str
    ) -> Fleet:
        merged = self._fleet_registry.merge_fleets(
            target_fleet_id=target_fleet_id,
            source_fleet_id=source_fleet_id,
            current_tick=self._current_tick,
            port_min_stay_ticks=self._config.port_min_stay_ticks,
        )
        self._auto_routes.pop(source_fleet_id, None)
        return merged

    def player_split_fleet(
        self,
        *,
        source_fleet_id: str,
        new_fleet_id: str,
        moved_ship_ids: tuple[str, ...],
        cargo_transfers: Mapping[str, Quantity] | None = None,
    ) -> tuple[Fleet, Fleet]:
        return self._fleet_registry.split_fleet(
            source_fleet_id=source_fleet_id,
            new_fleet_id=new_fleet_id,
            moved_ship_ids=moved_ship_ids,
            cargo_transfers=cargo_transfers,
            per_good_spaces=self._config.per_good_cargo_spaces,
            default_good_cargo_space=self._config.default_good_cargo_space,
            current_tick=self._current_tick,
        )

    # === 停港船隊向港口臨時收購單交貨入口（§8.1） ===

    def deliver_fleet_to_port_buy_orders(
        self,
        *,
        fleet_id: str,
        good_id: str,
        max_quantity: Quantity,
    ) -> tuple[BuyOrderDeliveryReceipt, ...]:
        """停港船隊依集中優先序對所在港口之有效 PortBuyOrder 交貨。"""
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} is sailing and cannot deliver to buy orders"
            )
        city = self.get_city(fleet.current_port_id)
        receipts = city.deliver_fleet_to_buy_orders(
            fleet=fleet,
            good_id=good_id,
            max_quantity=max_quantity,
            round_index=self.active_round_index,
        )
        if any(r.quote.quantity.raw > 0 for r in receipts):
            fleet.mark_cargo_activity_at_port()
        return receipts

    def deliver_fleet_to_port_buy_order(
        self,
        *,
        fleet_id: str,
        order_id: str,
        quantity: Quantity,
    ) -> BuyOrderDeliveryReceipt:
        """停港船隊向所在港口指定單張 PortBuyOrder 交貨。"""
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} is sailing and cannot deliver to buy order"
            )
        city = self.get_city(fleet.current_port_id)
        rcpt = city.deliver_fleet_to_buy_order(
            fleet=fleet,
            order_id=order_id,
            quantity=quantity,
            round_index=self.active_round_index,
        )
        if rcpt.quote.quantity.raw > 0:
            fleet.mark_cargo_activity_at_port()
        return rcpt

    def get_port_market_sell_display(
        self,
        city_id: str,
        good_id: str,
        *,
        exclude_owner: AccountId | None = None,
    ) -> MarketSellDisplaySnapshot:
        """查詢港口市場介面單一貨物之雙價檢視（急單動態價＋剩餘需求量 vs 普通市場價）。"""
        city = self.get_city(city_id)
        return city.buy_order_book.inspect_market_sell_display(
            good_id, city.market, exclude_owner=exclude_owner
        )

    def sell_fleet_cargo_at_port(
        self,
        *,
        fleet_id: str,
        good_id: str,
        quantity: Quantity,
        min_marginal_price: Fraction | None = None,
    ) -> UnifiedMarketSellReport:
        """統一市場賣貨入口（玩家與自動航線皆適用）：高價優先（同價優先）自動吃滿急單，剩餘無縫轉賣普通市場。"""
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.status is not FleetStatus.DOCKED or fleet.current_port_id is None:
            raise FleetNotDockedError(
                f"Fleet {fleet_id!r} is sailing and cannot sell at port"
            )
        port_id = fleet.current_port_id
        city = self.get_city(port_id)
        market = city.market
        qty_scale = self._config.qty_scale
        money_scale = self._config.money_scale
        if quantity.scale != qty_scale:
            raise ValueError(
                f"quantity scale {quantity.scale} != world qty_scale {qty_scale}"
            )
        if quantity.raw < 0:
            raise ValueError(f"quantity must be >= 0, got raw={quantity.raw}")

        held = fleet.cargo_hold.quantity_of(good_id)
        remaining = quantity if quantity <= held else held
        min_px = min_marginal_price if min_marginal_price is not None else Fraction(0)

        bo_receipts: list[BuyOrderDeliveryReceipt] = []
        mkt_receipts: list[TradeReceipt] = []
        total_sold_raw = 0
        total_net_raw = 0
        skipped_order_ids: set[str] = set()

        while remaining.raw > 0:
            top_order_id: str | None = None
            top_order_owner: AccountId | None = None
            top_order_rem: Quantity | None = None
            top_order_price = Fraction(-1)
            if not city.buy_order_book.is_empty():
                active_orders = city.buy_order_book.active_orders_for_good(
                    good_id, market, exclude_owner=fleet.owner_account
                )
                for cand in active_orders:
                    if cand.order_id in skipped_order_ids:
                        continue
                    eff_px = effective_buy_order_unit_price(cand, market)
                    if eff_px < min_px:
                        continue
                    top_order_id = cand.order_id
                    top_order_owner = cand.owner_account
                    top_order_rem = cand.remaining_qty
                    top_order_price = eff_px
                    break

            cur_mkt_price = market.current_price(good_id)
            if (
                top_order_id is None or cur_mkt_price > top_order_price
            ) and cur_mkt_price >= min_px:
                mkt_limit = (
                    max(min_px, top_order_price)
                    if top_order_id is not None
                    else min_px
                )
                mkt_chunk = (
                    remaining
                    if (top_order_id is None and min_marginal_price is None)
                    else max_sell_qty_within_price_limit(
                        market=market,
                        good_id=good_id,
                        min_marginal_price=mkt_limit,
                        max_qty=remaining,
                    )
                )
                if mkt_chunk.raw > 0:
                    held_now = fleet.cargo_hold.quantity_of(good_id)
                    if mkt_chunk.raw < held_now.raw:
                        whole_raw = (mkt_chunk.raw // mkt_chunk.scale) * mkt_chunk.scale
                        if whole_raw <= 0:
                            if top_order_id is None:
                                break
                            mkt_chunk = Quantity.zero(mkt_chunk.scale)
                        elif whole_raw != mkt_chunk.raw:
                            mkt_chunk = Quantity(raw=whole_raw, scale=mkt_chunk.scale)
                if mkt_chunk.raw > 0:
                    rcpt = fleet_sell_to_market(
                        fleet=fleet,
                        market=market,
                        round_index=self.active_round_index,
                        good_id=good_id,
                        quantity=mkt_chunk,
                    )
                    mkt_receipts.append(rcpt)
                    total_sold_raw += mkt_chunk.raw
                    total_net_raw += rcpt.quote.counterparty_net_cash_delta.raw
                    remaining = remaining - mkt_chunk
                    continue
                if top_order_id is None:
                    break

            if top_order_id is None or top_order_rem is None or top_order_owner is None:
                break

            deliver_qty = remaining if remaining <= top_order_rem else top_order_rem
            if top_order_owner.account_type in (AccountType.PLAYER, AccountType.GOV):
                avail_money_raw = max(0, self._ledger.balance_of(top_order_owner).raw)
                if avail_money_raw <= 0 or top_order_price.numerator <= 0:
                    skipped_order_ids.add(top_order_id)
                    continue
                max_aff_raw = (
                    (avail_money_raw + 1) * qty_scale * top_order_price.denominator - 1
                ) // (top_order_price.numerator * money_scale)
                capped_q: Quantity | None = None
                while max_aff_raw > 0:
                    cand_q = Quantity(
                        raw=min(deliver_qty.raw, max_aff_raw), scale=qty_scale
                    )
                    q_quote = city.buy_order_book.quote_delivery(
                        top_order_id,
                        cand_q,
                        market,
                        seller_account=fleet.owner_account,
                    )
                    if q_quote.gross_amount.raw <= avail_money_raw:
                        capped_q = cand_q
                        break
                    max_aff_raw = cand_q.raw - 1
                if capped_q is None or capped_q.raw <= 0:
                    skipped_order_ids.add(top_order_id)
                    continue
                deliver_qty = capped_q

            if deliver_qty.raw <= 0:
                skipped_order_ids.add(top_order_id)
                continue

            try:
                bo_rcpt = city.deliver_fleet_to_buy_order(
                    fleet=fleet,
                    order_id=top_order_id,
                    quantity=deliver_qty,
                    round_index=self.active_round_index,
                )
            except InsufficientFundsError:
                skipped_order_ids.add(top_order_id)
                continue

            bo_receipts.append(bo_rcpt)
            deliv = bo_rcpt.quote.quantity
            total_sold_raw += deliv.raw
            total_net_raw += bo_rcpt.quote.seller_net_cash_delta.raw
            remaining = remaining - deliv

        if total_sold_raw > 0:
            fleet.mark_cargo_activity_at_port()
        return UnifiedMarketSellReport(
            city_id=port_id,
            fleet_id=fleet_id,
            good_id=good_id,
            buy_order_receipts=tuple(bo_receipts),
            market_receipts=tuple(mkt_receipts),
            total_sold_qty=Quantity(raw=total_sold_raw, scale=qty_scale),
            total_net_cash_delta=Money(raw=total_net_raw, scale=money_scale),
        )

    # === 核心時間推進與日終同步結算（§3.1, §3.2, §4.2, §4.5） ===

    def _run_world_daily_settlement(
        self, day_index: int
    ) -> WorldDailySettlementReport:
        timings = self._phase_timings
        city_reports: list[tuple[str, DailyStepReport]] = []
        produced_raw: dict[str, int] = {}
        resident_raw: dict[str, int] = {}
        workshop_raw: dict[str, int] = {}
        construction_raw: dict[str, int] = {}
        shipbuilding_raw: dict[str, int] = {}
        official_procurement_raw: dict[str, int] = {}

        sorted_city_ids = self.list_city_ids()
        pre_by_city: dict[str, PreStep9CitySnapshot] = {}
        for cid in sorted_city_ids:
            pre_by_city[cid] = self._cities[cid].advance_day_steps_1_to_8()

        if self._city_expansion_handler is not None:
            t_d1 = time.perf_counter() if timings is not None else 0.0
            acct_d1_before = (
                timings.get("accounting_pnl_aggregation", 0.0)
                if timings is not None
                else 0.0
            )
            self._city_expansion_handler.on_daily_settlement_step9(
                self,
                day_index=day_index,
                pre_step9_by_city=pre_by_city,
            )
            if timings is not None:
                acct_d1_delta = max(
                    0.0, timings.get("accounting_pnl_aggregation", 0.0) - acct_d1_before
                )
                timings["day_d1_city_expansion"] = timings.get(
                    "day_d1_city_expansion", 0.0
                ) + max(0.0, (time.perf_counter() - t_d1) - acct_d1_delta)

        if (
            self._shipbuilding_manager is not None
            and self._shipbuilding_manager.enabled
        ):
            t_sb = time.perf_counter() if timings is not None else 0.0
            acct_sb_before = (
                timings.get("accounting_pnl_aggregation", 0.0)
                if timings is not None
                else 0.0
            )
            self._shipbuilding_manager.run_daily_settlement_step(
                self, day_index=day_index, pre_step9_by_city=pre_by_city
            )
            if timings is not None:
                acct_sb_delta = max(
                    0.0,
                    timings.get("accounting_pnl_aggregation", 0.0) - acct_sb_before,
                )
                timings["day_shipbuilding_progression"] = timings.get(
                    "day_shipbuilding_progression", 0.0
                ) + max(0.0, (time.perf_counter() - t_sb) - acct_sb_delta)

        for cid in sorted_city_ids:
            city = self._cities[cid]
            rep = city.finalize_day_step_10(pre_by_city[cid])
            city_reports.append((cid, rep))
            if hasattr(self, "_city_grids") and self._city_grids and cid in self._city_grids:
                self.sync_city_grid_from_sim(cid)
            if self._accounting_engine is not None:
                self._accounting_engine.record_city_daily_settlement(
                    city_id=cid,
                    city_account=city.city_account,
                    settlement=rep.settlement,
                    locked_market_prices=rep.locked_prices,
                )
            for rec in rep.settlement.inventory_conservation:
                gid = rec.good_id
                produced_raw[gid] = (
                    produced_raw.get(gid, 0) + rec.new_output.raw
                )
                resident_raw[gid] = (
                    resident_raw.get(gid, 0) + rec.resident_used.raw
                )
                workshop_raw[gid] = (
                    workshop_raw.get(gid, 0) + rec.workshop_inputs.raw
                )
                if rec.construction_used.raw > 0:
                    construction_raw[gid] = (
                        construction_raw.get(gid, 0) + rec.construction_used.raw
                    )

            pending_const = city.consume_pending_construction_consumed()
            for gid, val in pending_const.items():
                if val > 0:
                    construction_raw[gid] = construction_raw.get(gid, 0) + val
            pending_sb = city.consume_pending_shipbuilding_consumed()
            for gid, val in pending_sb.items():
                if val > 0:
                    shipbuilding_raw[gid] = shipbuilding_raw.get(gid, 0) + val
            pending_op = city.consume_pending_official_procurement_consumed()
            for gid, val in pending_op.items():
                if val > 0:
                    official_procurement_raw[gid] = (
                        official_procurement_raw.get(gid, 0) + val
                    )

        # §4.2：全圖所有船隊（停港與海上在途）結算每日船員日薪（被動支出 -> 火星池）
        t_crew = time.perf_counter() if timings is not None else 0.0
        crew_payments: list[CrewWagePaymentRecord] = []
        for fl in self._fleet_registry.list_fleets():
            wage_money = Money.from_fraction(
                fl.crew_wage_per_day,
                self._config.money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            )
            if wage_money.raw > 0:
                self._ledger.transfer(
                    day_index,
                    TransferSpec(
                        category=MoneyFlowCategory.CREW_WAGE,
                        from_account=fl.owner_account,
                        to_account=MARS_POOL_ACCOUNT,
                        amount=wage_money,
                        nature=ExpenseNature.PASSIVE,
                        memo=f"crew_wage:{fl.fleet_id}",
                    ),
                )
            crew_payments.append(
                CrewWagePaymentRecord(
                    fleet_id=fl.fleet_id,
                    owner_account=fl.owner_account,
                    amount=wage_money,
                )
            )
        if timings is not None:
            timings["day_world_crew_wages"] = timings.get(
                "day_world_crew_wages", 0.0
            ) + (time.perf_counter() - t_crew)

        if self._accounting_engine is not None:
            self._accounting_engine.record_crew_wages(tuple(crew_payments))
            self._accounting_engine.record_daily_fleet_capital(self)
            for ar_fid, ar_route in self._auto_routes.items():
                self._sync_route_pnl(ar_fid, apply_delta=ar_route.enabled)

        # Stage 1：五大通商圈港務工程竣工／180 日特許商首委任／AI 商首 2x 升級／90 日官府採辦與上貢
        # 必須於 review_fleet_expansions 前執行，確保當日 TREASURY_TRIBUTE / CONSTRUCTION_COST 分錄
        # 不會遺留於 _exp_ledger_cursor 之後而在滾動封存帳本時觸發 StaleLedgerCursorError。
        if self._polity_governance is not None and self._polity_governance.enabled:
            self._polity_governance.advance_port_projects_day(self, day_index)
            self._polity_governance.run_famine_accountability_check(self, day_index)
            self._polity_governance.settle_daily_governor_dividends(self, day_index)
            self._polity_governance.run_governor_review(self, day_index)
            self._polity_governance.run_ai_governor_policy_review(self, day_index)
            self._polity_governance.run_ai_governor_upgrades(self, day_index)
        if (
            self._official_procurement_engine is not None
            and self._official_procurement_engine.enabled
        ):
            self._official_procurement_engine.run_quarterly_cycle(self, day_index)
            for _cid in self.list_city_ids():
                _pending_op = self.get_city(_cid).consume_pending_official_procurement_consumed()
                for _gid, _val in _pending_op.items():
                    if _val > 0:
                        official_procurement_raw[_gid] = (
                            official_procurement_raw.get(_gid, 0) + _val
                        )

        if self._broker_macro_stats is not None:
            self._broker_macro_stats.record_day_end(
                self, day_index=day_index, current_tick=self._current_tick
            )

        if (
            self._rival_tycoon_director is not None
            and self._rival_tycoon_director.config.enabled
            and self._rival_tycoon_director.config.director_enabled
        ):
            self._rival_tycoon_director.on_day_end(self, day_index, self._current_tick)
            for cid in self._city_ids:
                pending_const_dir = self._cities[cid].consume_pending_construction_consumed()
                for gid, val in pending_const_dir.items():
                    if val > 0:
                        construction_raw[gid] = construction_raw.get(gid, 0) + val

        if self._warehouse_keeper is not None and self._warehouse_keeper.enabled:
            self._warehouse_keeper.on_day_end(self, day_index, self._current_tick)
            for cid in self._city_ids:
                pending_const_wk = self._cities[cid].consume_pending_construction_consumed()
                for gid, val in pending_const_wk.items():
                    if val > 0:
                        construction_raw[gid] = construction_raw.get(gid, 0) + val
                pending_sb_wk = self._cities[cid].consume_pending_shipbuilding_consumed()
                for gid, val in pending_sb_wk.items():
                    if val > 0:
                        shipbuilding_raw[gid] = shipbuilding_raw.get(gid, 0) + val

        # §7.3：散商極簡動態擴編檢視（於當日船員日薪結算後、金錢守恆核對前執行）
        if self._rival_fleet_evolver is not None and self._rival_fleet_evolver.config.enabled:
            t_fexp = time.perf_counter() if timings is not None else 0.0
            self._rival_fleet_evolver.on_day_end(self, day_index, self._current_tick)
            if timings is not None:
                timings["day_world_fleet_expansion"] = timings.get(
                    "day_world_fleet_expansion", 0.0
                ) + (time.perf_counter() - t_fexp)
        elif self._trader_ai_handler is not None:
            review_fn = getattr(
                self._trader_ai_handler, "review_fleet_expansions", None
            )
            if callable(review_fn):
                t_fexp = time.perf_counter() if timings is not None else 0.0
                acct_fexp_before = (
                    timings.get("accounting_pnl_aggregation", 0.0)
                    if timings is not None
                    else 0.0
                )
                review_fn(self, day_index)
                if timings is not None:
                    acct_fexp_delta = max(
                        0.0,
                        timings.get("accounting_pnl_aggregation", 0.0)
                        - acct_fexp_before,
                    )
                    timings["day_world_fleet_expansion"] = timings.get(
                        "day_world_fleet_expansion", 0.0
                    ) + max(0.0, (time.perf_counter() - t_fexp) - acct_fexp_delta)

        # §7.3：L2 商會戰略顧問交錯日終週檢（於當日步驟 10 開盤定價／動態擴編後、守恆核對前執行）
        if self._trader_ai_handler is not None:
            advisor_fn = getattr(
                self._trader_ai_handler, "review_trader_advisor_mandates", None
            )
            if callable(advisor_fn):
                t_adv = time.perf_counter() if timings is not None else 0.0
                advisor_fn(self, day_index)
                if timings is not None:
                    timings["day_trader_advisor_plan"] = timings.get(
                        "day_trader_advisor_plan", 0.0
                    ) + (time.perf_counter() - t_adv)

        if self._market_share_engine is not None and hasattr(
            self._market_share_engine, "on_day_end"
        ):
            self._market_share_engine.on_day_end(self, day_index)

        if self._accounting_engine is not None and hasattr(
            self._accounting_engine, "record_player_daily_snapshot"
        ):
            self._accounting_engine.record_player_daily_snapshot(self, day_index)

        # §4.5：當日與全期金錢守恆
        t_cons = time.perf_counter() if timings is not None else 0.0
        self._ledger.assert_conservation(round_index=day_index)
        money_conservation = self._ledger.verify_conservation()

        # §3.2：全世界（全圖倉庫＋停港與在途船艙＋建築施工／造船／官府採辦／軍械配發／戰損沉船消耗）貨物守恆
        armory_consumed_raw: dict[str, int] = {}
        if self._tavern_manager is not None and self._tavern_manager.enabled:
            self._tavern_manager.regen_daily_pools(self._cities)
            armory_consumed_raw = self._tavern_manager.consume_pending_armory_consumed()
        combat_lost_raw: dict[str, int] = {}
        if self._naval_combat is not None:
            combat_lost_raw = self._naval_combat.consume_pending_combat_lost_goods()
        qty_scale = self._config.qty_scale
        day_end_goods = self.snapshot_all_goods()
        goods_conservation = verify_global_goods_conservation(
            before_totals=self._day_start_goods,
            after_totals=day_end_goods,
            qty_scale=qty_scale,
            produced={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in produced_raw.items()
            },
            resident_consumed={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in resident_raw.items()
            },
            workshop_consumed={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in workshop_raw.items()
            },
            construction_consumed={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in construction_raw.items()
            },
            shipbuilding_consumed={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in shipbuilding_raw.items()
            },
            official_procurement_consumed={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in official_procurement_raw.items()
            },
            armory_equipped_consumed={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in armory_consumed_raw.items()
            },
            combat_lost_or_sunk_goods={
                gid: Quantity(raw=val, scale=qty_scale)
                for gid, val in combat_lost_raw.items()
            },
        )
        self._day_start_goods = day_end_goods
        self._current_day += 1
        if timings is not None:
            timings["day_world_conservation"] = timings.get(
                "day_world_conservation", 0.0
            ) + (time.perf_counter() - t_cons)

        return WorldDailySettlementReport(
            day_index=day_index,
            city_reports=tuple(city_reports),
            crew_wage_payments=tuple(crew_payments),
            money_conservation=money_conservation,
            global_goods_conservation=goods_conservation,
        )

    def advance_tick(self) -> TickReport:
        """推進 1 個小時（tick）：海上航行與靠港 → 港口自動貿易裝卸起航 → 末 tick 日結算。"""
        timings = self._phase_timings
        prev_tick = self._current_tick
        self._last_tick_warnings.clear()
        self._current_tick += 1
        tick_idx = self._current_tick
        day_index = self._current_day + 1
        tick_in_day = ((tick_idx - 1) % self._config.ticks_per_day) + 1
        self._sync_world_ctx_clock()

        try:
            return self._advance_tick_inner(timings, tick_idx, day_index, tick_in_day)
        except Exception:
            self._rollback_tick_clock(prev_tick)
            raise

    def _assign_trader_arrival_dwell(self, fl: Fleet, arrival_tick: int) -> None:
        if arrival_tick <= 0:
            return
        if fl.owner_account.account_type is not AccountType.TRADER:
            return
        if (
            self._official_staple_service is not None
            and self._official_staple_service.handles_fleet(fl)
        ):
            return
        director = self._rival_tycoon_director
        if director is None or not hasattr(director, "get_port_dwell_range"):
            return
        from silver_sim import rival_tycoon_director as _rtd_mod

        if not hasattr(_rtd_mod, "compute_deterministic_dwell_ticks"):
            return
        dwell_range = director.get_port_dwell_range()
        if not dwell_range or len(dwell_range) < 2:
            return
        min_ticks = int(dwell_range[0])
        max_ticks = int(dwell_range[1])
        dwell = int(
            _rtd_mod.compute_deterministic_dwell_ticks(
                self._world_seed, arrival_tick, fl.fleet_id, min_ticks, max_ticks
            )
        )
        if dwell > 0:
            self.set_fleet_dwell_until_tick(fl.fleet_id, arrival_tick + dwell)
        else:
            self.set_fleet_dwell_until_tick(fl.fleet_id, 0)

    def _advance_tick_inner(
        self,
        timings: dict[str, float] | None,
        tick_idx: int,
        day_index: int,
        tick_in_day: int,
    ) -> TickReport:
        if self._accounting_engine is not None and hasattr(
            self._accounting_engine, "set_accounting_day"
        ):
            self._accounting_engine.set_accounting_day(day_index)

        if (
            self._shipbuilding_manager is not None
            and self._shipbuilding_manager.enabled
            and self._shipbuilding_manager.has_pending_orders()
        ):
            t_sb_act = time.perf_counter() if timings is not None else 0.0
            acct_sb_before = (
                timings.get("accounting_pnl_aggregation", 0.0)
                if timings is not None
                else 0.0
            )
            self._shipbuilding_manager.activate_pending_orders(
                self, current_day=day_index, current_tick=tick_idx
            )
            if timings is not None:
                acct_sb_delta = max(
                    0.0,
                    timings.get("accounting_pnl_aggregation", 0.0) - acct_sb_before,
                )
                timings["day_shipbuilding_progression"] = timings.get(
                    "day_shipbuilding_progression", 0.0
                ) + max(0.0, (time.perf_counter() - t_sb_act) - acct_sb_delta)

        # 0b. 海寇生態巡邏與同桶槽遭遇攔截（與大海圖並行）
        if self._pirate_director is not None and self._pirate_director.enabled:
            self._pirate_director.advance_and_intercept(self, tick_idx)

        # 0c. 並行海戰每 1 Tick 雙邊同步回合結算（交戰期間外部大海圖照常運作）
        if self._naval_combat is not None and self._naval_combat.enabled:
            for active_battle in list(self._naval_combat.active_battles()):
                self._naval_combat.step_battle_round(
                    active_battle.battle_id, self, tick_idx
                )

        # 1. 海上航行與靠港
        t_voyage = time.perf_counter() if timings is not None else 0.0
        arrived_ids: list[str] = []
        arrived_voyages: list[tuple[Fleet, VoyageState]] = []
        for fl in self._fleet_registry.list_fleets():
            if fl.status is FleetStatus.SAILING and not fl.in_combat:
                completed_voyage = fl.voyage
                arrived = fl.advance_voyage_tick(
                    current_tick=tick_idx,
                    min_voyage_ticks=self._config.min_voyage_ticks,
                )
                if arrived:
                    is_city_port = (
                        fl.current_port_id is not None
                        and fl.current_port_id in self._cities
                    )
                    if self._maritime_network is not None:
                        if is_city_port:
                            self._maritime_network.register_fleet_bucket(fl.fleet_id, 0)
                        elif fl.current_port_id is not None:
                            cp_b = self._maritime_network.chokepoint_bucket_id(
                                fl.current_port_id
                            )
                            self._maritime_network.register_fleet_bucket(
                                fl.fleet_id, cp_b
                            )
                    arrived_ids.append(fl.fleet_id)
                    if completed_voyage is not None:
                        arrived_voyages.append((fl, completed_voyage))
                    if is_city_port and fl.current_port_id is not None:
                        fl.cargo_hold.increment_all_hops()
                        self._assign_trader_arrival_dwell(fl, tick_idx)
                        if self._intel_sync_hook is not None:
                            self._intel_sync_hook.on_fleet_arrival(
                                self, fl, fl.current_port_id, tick_idx
                            )
                        if (
                            self._broker_macro_stats is not None
                            and fl.owner_account.account_type is AccountType.PLAYER
                        ):
                            self._broker_macro_stats.record_player_visit(
                                self, fl.current_port_id, tick_idx
                            )
                        if (
                            self._tavern_manager is not None
                            and self._tavern_manager.enabled
                            and not self._has_active_player_auto_route(fl)
                        ):
                            self._tavern_manager.auto_resupply_docked_fleet(
                                self, fl, fl.current_port_id, day_index
                            )
                elif self._maritime_network is not None and fl.voyage is not None:
                    seg = fl.voyage.route.segments[fl.voyage.current_segment_index]
                    b_id = self._maritime_network.bucket_id_for_lane_dot(
                        seg, fl.voyage.dot_idx
                    )
                    fl.set_voyage_bucket_id(b_id)
                    self._maritime_network.register_fleet_bucket(fl.fleet_id, b_id)
        if timings is not None:
            t_voyage_end = time.perf_counter()
            timings["tick_voyage"] = timings.get("tick_voyage", 0.0) + (
                t_voyage_end - t_voyage
            )

        if (
            arrived_voyages
            and self._hull_repair_manager is not None
            and self._hull_repair_manager.enabled
        ):
            t_hull = time.perf_counter() if timings is not None else 0.0
            for arrived_fl, comp_voyage in arrived_voyages:
                self._hull_repair_manager.apply_arrival_wear(
                    arrived_fl, comp_voyage, current_tick=tick_idx
                )
            if timings is not None:
                timings["tick_hull_wear_and_repair"] = timings.get(
                    "tick_hull_wear_and_repair", 0.0
                ) + (time.perf_counter() - t_hull)

        if (
            arrived_voyages
            and self._harbor_lighterage_manager is not None
            and self._harbor_lighterage_manager.enabled
        ):
            t_lt = time.perf_counter() if timings is not None else 0.0
            acct_lt_before = (
                timings.get("accounting_pnl_aggregation", 0.0)
                if timings is not None
                else 0.0
            )
            for arrived_fl, _comp_voyage in arrived_voyages:
                if (
                    arrived_fl.current_port_id is not None
                    and arrived_fl.current_port_id in self._cities
                ):
                    self._harbor_lighterage_manager.apply_arrival_lighterage(
                        arrived_fl,
                        arrived_fl.current_port_id,
                        ledger=self._ledger,
                        round_index=day_index,
                        current_tick=tick_idx,
                        port_min_stay_ticks=self._config.port_min_stay_ticks,
                        accounting_engine=self._accounting_engine,
                    )
                    if self._has_active_player_auto_route(arrived_fl):
                        self._sync_route_pnl(arrived_fl.fleet_id, apply_delta=True)
            if timings is not None:
                acct_lt_delta = max(
                    0.0,
                    timings.get("accounting_pnl_aggregation", 0.0) - acct_lt_before,
                )
                timings["tick_harbor_lighterage"] = timings.get(
                    "tick_harbor_lighterage", 0.0
                ) + max(0.0, (time.perf_counter() - t_lt) - acct_lt_delta)

        t_port_start = time.perf_counter() if timings is not None else 0.0
        acct_port_before = (
            timings.get("accounting_pnl_aggregation", 0.0)
            if timings is not None
            else 0.0
        )

        # 2. 港口自動執行（玩家自動循環航線與散商共依進港先後排隊，同 tick 同時抵港依船隊編號排序）
        auto_records: list[tuple[str, tuple[AutoRouteActionRecord, ...]]] = []
        departed_ids: list[str] = []

        def _auto_sell_unified(
            target_fleet: Fleet,
            gid: str,
            qty: Quantity,
            price_limit: Fraction | None,
        ) -> tuple[Quantity, Money]:
            avail = target_fleet.cargo_hold.quantity_of(gid)
            eff_qty = qty
            if 0 < qty.raw < avail.raw:
                whole_raw = (qty.raw // qty.scale) * qty.scale
                if whole_raw <= 0:
                    return Quantity.zero(avail.scale), Money.zero(self._config.money_scale)
                eff_qty = Quantity(raw=whole_raw, scale=avail.scale)
            rep = self.sell_fleet_cargo_at_port(
                fleet_id=target_fleet.fleet_id,
                good_id=gid,
                quantity=eff_qty,
                min_marginal_price=price_limit,
            )
            return rep.total_sold_qty, rep.total_net_cash_delta

        player_elapsed = 0.0
        hull_player_elapsed = 0.0
        trader_elapsed = 0.0
        for port_id in self._sea_chart.list_port_ids():
            if port_id not in self._cities:
                continue
            city_sim = self._cities[port_id]
            docked_fleets = self._fleet_registry.docked_fleets_at_port(port_id)
            for fl in docked_fleets:
                if fl.in_combat:
                    continue
                if (
                    self._tavern_manager is not None
                    and self._tavern_manager.enabled
                    and not self._has_active_player_auto_route(fl)
                ):
                    self._tavern_manager.auto_resupply_docked_fleet(
                        self, fl, port_id, day_index
                    )
                if self._has_active_auto_route(fl):
                    auto_route = self._auto_routes.get(fl.fleet_id)
                    if auto_route is not None and auto_route.enabled:
                        t_pl = time.perf_counter() if timings is not None else 0.0
                        hull_before = (
                            timings.get("tick_hull_wear_and_repair", 0.0)
                            if timings is not None
                            else 0.0
                        )
                        acct_pl_before = (
                            timings.get("accounting_pnl_aggregation", 0.0)
                            if timings is not None
                            else 0.0
                        )
                        wh_type = (
                            WarehouseOwnerType.PLAYER
                            if fl.owner_account.account_type is AccountType.PLAYER
                            else WarehouseOwnerType.TRADER
                        )
                        owner_wh = self.get_merchant_warehouse(
                            wh_type, port_id, fl.owner_account.entity_id
                        )
                        try:
                            recs, next_port = execute_player_auto_route_at_port(
                                fleet=fl,
                                auto_route=auto_route,
                                market=city_sim.market,
                                player_warehouse=owner_wh,
                                ledger=self._ledger,
                                round_index=day_index,
                                current_tick=tick_idx,
                                port_min_stay_ticks=self._config.port_min_stay_ticks,
                                per_good_spaces=self._config.per_good_cargo_spaces,
                                default_good_cargo_space=self._config.default_good_cargo_space,
                                sell_unified=_auto_sell_unified,
                                hull_repair_manager=self._hull_repair_manager,
                                phase_timings=timings,
                                world_ref=self,
                                tavern_manager=self._tavern_manager,
                                zero_stay_if_no_cargo=bool(
                                    self._config.zero_port_stay_without_cargo
                                    and fl.owner_account.account_type is AccountType.PLAYER
                                ),
                            )
                            self._sync_route_pnl(fl.fleet_id, apply_delta=True)
                            if recs:
                                auto_records.append((fl.fleet_id, recs))
                                if self._rival_tycoon_director is not None and fl.owner_account.account_type is AccountType.TRADER:
                                    for r_item in recs:
                                        if r_item.executed_qty.raw > 0:
                                            self._rival_tycoon_director.record_liner_action_qty_raw(
                                                fl.fleet_id, r_item.executed_qty.raw
                                            )
                            if next_port is not None and fl.has_min_crew_to_depart:
                                self.depart_fleet_with_hooks(
                                    fleet_id=fl.fleet_id,
                                    destination_port_id=next_port,
                                    current_tick=tick_idx,
                                )
                                departed_ids.append(fl.fleet_id)
                        except (ValueError, KeyError, RuntimeError, IndexError) as exc:
                            if "conservation" in type(exc).__name__.lower():
                                raise
                            self._halt_fleet_to_standby(fl, f"auto_route error: {exc}")
                        if timings is not None:
                            t_pl_done = time.perf_counter()
                            hull_delta = max(
                                0.0,
                                timings.get("tick_hull_wear_and_repair", 0.0)
                                - hull_before,
                            )
                            acct_pl_delta = max(
                                0.0,
                                timings.get("accounting_pnl_aggregation", 0.0)
                                - acct_pl_before,
                            )
                            hull_player_elapsed += hull_delta
                            player_elapsed += max(
                                0.0, (t_pl_done - t_pl) - hull_delta - acct_pl_delta
                            )
                elif (
                    fl.owner_account.account_type is AccountType.TRADER
                    and self._official_staple_service is not None
                    and self._official_staple_service.handles_fleet(fl)
                ):
                    t_os = time.perf_counter() if timings is not None else 0.0
                    try:
                        self._official_staple_service.handle_docked_fleet(
                            self, fl, port_id, tick_idx
                        )
                        if fl.voyage is not None:
                            departed_ids.append(fl.fleet_id)
                    except (ValueError, KeyError, RuntimeError, IndexError) as exc:
                        if "conservation" in type(exc).__name__.lower():
                            raise
                        self._halt_fleet_to_standby(fl, f"official_staple error: {exc}")
                    if timings is not None:
                        trader_elapsed += time.perf_counter() - t_os
                elif (
                    fl.owner_account.account_type is AccountType.TRADER
                    and self._trader_ai_handler is not None
                ):
                    dwell_until = self.get_fleet_dwell_until_tick(fl.fleet_id)
                    if dwell_until > 0:
                        if tick_idx < dwell_until:
                            tai_cfg = getattr(self._trader_ai_handler, "config", None)
                            max_hops_d = int(getattr(tai_cfg, "max_cargo_hops", 0)) if tai_cfg is not None else 0
                            max_hold_d = int(getattr(tai_cfg, "max_cargo_hold_ticks", 0)) if tai_cfg is not None else 0
                            has_overdue_cargo = False
                            if max_hops_d > 0 or max_hold_d > 0:
                                for gid_ov in fl.cargo_hold.list_active_goods():
                                    age_ov = fl.cargo_hold.lot_age_of(gid_ov)
                                    if age_ov is None:
                                        continue
                                    if (max_hops_d > 0 and age_ov.hops_held >= max_hops_d) or (
                                        max_hold_d > 0 and (tick_idx - age_ov.first_loaded_tick) >= max_hold_d
                                    ):
                                        has_overdue_cargo = True
                                        break
                            if not has_overdue_cargo:
                                continue
                        self.set_fleet_dwell_until_tick(fl.fleet_id, 0)
                    t_tr = time.perf_counter() if timings is not None else 0.0
                    try:
                        self._trader_ai_handler.handle_docked_trader_fleet(
                            self, fl, port_id, tick_idx
                        )
                        if fl.voyage is not None:
                            departed_ids.append(fl.fleet_id)
                    except (ValueError, KeyError, RuntimeError, IndexError) as exc:
                        if "conservation" in type(exc).__name__.lower():
                            raise
                        self._halt_fleet_to_standby(fl, f"trader_ai error: {exc}")
                    if timings is not None:
                        trader_elapsed += time.perf_counter() - t_tr
        if timings is not None:
            port_loop_total = time.perf_counter() - t_port_start
            port_loop_acct = max(
                0.0,
                timings.get("accounting_pnl_aggregation", 0.0) - acct_port_before,
            )
            if player_elapsed > 0.0:
                timings["tick_port_player_auto"] = (
                    timings.get("tick_port_player_auto", 0.0) + player_elapsed
                )
            scan_overhead = max(
                0.0,
                port_loop_total
                - player_elapsed
                - hull_player_elapsed
                - trader_elapsed
                - port_loop_acct,
            )
            timings["tick_port_scan_overhead"] = (
                timings.get("tick_port_scan_overhead", 0.0) + scan_overhead
            )

        # 2b. 預約自動啟航執行（同時涵蓋城市港與海上要衝駐泊船隊）
        self._execute_queued_departures(tick_idx, departed_ids)

        # 3. 當日最後一個 tick 結束：全城同步日結算＋船員日薪＋雙重守恆
        daily_settlement: WorldDailySettlementReport | None = None
        if tick_in_day == self._config.ticks_per_day:
            daily_settlement = self._run_world_daily_settlement(day_index)

        return TickReport(
            tick_index=tick_idx,
            day_index=day_index,
            tick_in_day=tick_in_day,
            arrived_fleet_ids=tuple(arrived_ids),
            auto_route_records=tuple(auto_records),
            departed_fleet_ids=tuple(departed_ids),
            daily_settlement=daily_settlement,
        )

    def _ensure_city_grids(self) -> None:
        if hasattr(self, "_city_grids") and self._city_grids:
            return
        from silver_sim.city_grid import CityGridCatalog, CityGridRules, PortCityGridState
        import json as _json
        from pathlib import Path as _Path

        root = _Path(__file__).resolve().parents[2]
        cat_path = root / "data" / "city_grid_templates.json"
        if not cat_path.exists():
            self._city_grid_catalog = None
            self._city_grids = {}
            return
        catalog = CityGridCatalog.load_from_path(cat_path)
        rules_path = root / "data" / "economy_rules.json"
        raw_cg = {}
        if rules_path.exists():
            raw_cg = _json.loads(rules_path.read_text(encoding="utf-8")).get("city_grid", {})
        rules = CityGridRules.from_mapping(raw_cg)
        self._city_grid_catalog = catalog
        self._city_grid_rules = rules
        self._city_grids: dict[str, PortCityGridState] = {}
        for cid in self._city_ids:
            sim = self._cities[cid]
            h_specs = [
                {
                    "building_id": b.building_id,
                    "ring_id": b.zone_ring or "",
                    "location_score": int(b.location_score),
                    "owner_id": (
                        b.owner_account[1]
                        if isinstance(b.owner_account, tuple)
                        else getattr(b.owner_account, "entity_id", "city")
                    ),
                }
                for b in sim.housing_buildings
            ]
            w_specs = [
                {
                    "workshop_id": w.workshop_id,
                    "recipe_id": w.recipe_id,
                    "good_id": w.output_good_id,
                    "tier": int(w.tier),
                    "owner_id": (
                        w.owner_account[1]
                        if isinstance(w.owner_account, tuple)
                        else getattr(w.owner_account, "entity_id", "city")
                    ),
                }
                for w in sim.workshops
            ]
            pwh_ids = sorted(
                f"pwh_{cid}_{wid.owner_id}"
                for wid in sim.warehouse_registry.list_warehouse_ids()
                if wid.owner_type == WarehouseOwnerType.PLAYER
            )
            self._city_grids[cid] = PortCityGridState.rebuild_from_city_entities(
                cid, catalog, h_specs, w_specs, pwh_ids, (), rules=rules
            )

    def sync_city_grid_from_sim(self, city_id: str) -> None:
        if city_id not in self._cities:
            return
        if not hasattr(self, "_city_grids") or city_id not in self._city_grids:
            return
        g = self._city_grids[city_id]
        sim = self._cities[city_id]
        live_site_ids: set[str] = set()
        cm = sim.construction_manager
        if cm is not None:
            for proj in cm.active_projects():
                jid = proj.project_id
                live_site_ids.add(jid)
                site_bid = f"site_{jid}"
                if site_bid not in g.buildings:
                    is_ws = proj.workshop_spec is not None
                    tkind = "workshop" if is_ws else "housing"
                    t_sub_id = (
                        proj.workshop_spec.workshop_id
                        if proj.workshop_spec is not None
                        else (proj.housing_spec.building_id if proj.housing_spec is not None else "")
                    )
                    g_id = proj.workshop_spec.output_good_id if proj.workshop_spec is not None else ""
                    p_tier = int(proj.workshop_spec.tier) if proj.workshop_spec is not None else 1
                    owner_id = proj.owner_account.entity_id
                    fx = proj.fixed_gx
                    fy = proj.fixed_gy
                    ff = proj.fixed_facing
                    g.place_construction_site(
                        jid,
                        tkind,
                        t_sub_id,
                        owner_id,
                        g_id,
                        p_tier,
                        1,
                        gx=fx if (fx is not None and fx >= 0 and fy is not None and fy >= 0) else None,
                        gy=fy if (fx is not None and fx >= 0 and fy is not None and fy >= 0) else None,
                        w=2,
                        h=2,
                        facing=ff,
                    )
        for bk in list(g.buildings.keys()):
            b = g.buildings.get(bk)
            if b is None or b.kind != "construction":
                continue
            if b.job_id and b.job_id not in live_site_ids:
                g.complete_construction_site(b.job_id, b.target_sub_id)
        for i, ws in enumerate(sim.workshops):
            if ws.workshop_id not in g.buildings:
                g.place_building(
                    building_id=ws.workshop_id,
                    kind="workshop",
                    sub_id=ws.recipe_id or "",
                    owner_id=ws.owner_account.entity_id,
                    good_id=ws.output_good_id,
                    tier=int(ws.tier),
                    variant=(i % 2) + 1,
                    w=2,
                    h=2,
                )

    def city_grid_of(self, city_id: str):
        self._ensure_city_grids()
        return self._city_grids.get(city_id)

    def city_wall_stage_of(self, city_id: str) -> int:
        g = self.city_grid_of(city_id)
        return g.wall_stage if g is not None else 0

    def upgrade_city_wall_stage(self, city_id: str, new_stage: int) -> dict[str, object]:
        g = self.city_grid_of(city_id)
        if g is None:
            raise KeyError(f"City grid not found for {city_id!r}")
        res = g.upgrade_wall_stage(new_stage)
        score_updates = res.get("housing_score_updates", {})
        if score_updates and city_id in self._cities:
            sim = self._cities[city_id]
            existing_ids = {b.building_id for b in sim.housing_buildings}
            filtered = {bid: int(sc) for bid, sc in score_updates.items() if bid in existing_ids}
            if filtered:
                sim.update_housing_location_scores(filtered)
        return res

    @property
    def property_acquisition_config(self):
        return self._property_acquisition_config

    def set_property_acquisition_config(self, cfg) -> None:
        self._property_acquisition_config = cfg

    def _resolve_property_acq_materials(
        self, kind: str, sim: SingleCitySimulation, target_id: str
    ) -> tuple[Mapping[str, Quantity], Mapping[str, Fraction], Fraction]:
        cat = self._rival_build_catalog
        q_scale = self._config.qty_scale
        base_prices: Mapping[str, Fraction]
        if cat is not None and getattr(cat, "base_prices", None):
            base_prices = cat.base_prices
        else:
            base_prices = {
                gid: sim.market.price_model.profile_of(gid).base_price
                for gid in sim.market.price_model._profiles  # noqa: SLF001
            }
        if kind == "housing":
            if cat is not None and getattr(cat, "housing_required_materials", None):
                mats = dict(cat.housing_required_materials)
            else:
                mats = {}
            ratio = (
                self._housing_cash_cost_ratio
                if self._housing_cash_cost_ratio is not None
                else Fraction(0, 1)
            )
            return mats, base_prices, ratio
        ws = next((w for w in sim.workshops if w.workshop_id == target_id), None)
        tier = ws.tier if ws is not None else 1
        mats = {}
        if cat is not None and getattr(cat, "workshop_required_materials_by_tier", None):
            t_map = cat.workshop_required_materials_by_tier
            mats = dict(t_map.get(tier) or t_map.get(1) or {})
        ratio: Fraction | None = (
            self._workshop_cash_cost_ratio_by_tier.get(tier)
            if self._workshop_cash_cost_ratio_by_tier is not None
            else None
        )
        if ratio is None:
            ratio = (
                self._workshop_cash_cost_ratio
                if self._workshop_cash_cost_ratio is not None
                else Fraction(0, 1)
            )
        return mats, base_prices, ratio

    def _apply_world_acq_standing_gate(
        self, quote, buyer_account: AccountId, city_id: str
    ):
        from dataclasses import replace as _dc_replace
        from silver_sim.property_acquisition import REJECT_STANDING_TIER_TOO_LOW

        if not quote.can_acquire:
            return quote
        if (
            self._polity_governance is not None
            and self._polity_governance.enabled
            and buyer_account.account_type in (AccountType.PLAYER, AccountType.TRADER)
        ):
            req_tier = int(self._polity_governance.config.min_tier_for_property)
            cur_tier = int(self._polity_governance.standing_tier_for_city(buyer_account, city_id))
            if cur_tier < req_tier:
                return _dc_replace(
                    quote,
                    can_acquire=False,
                    reject_reason=REJECT_STANDING_TIER_TOO_LOW,
                )
        return quote

    def quote_workshop_acquisition(
        self,
        buyer_account: AccountId,
        city_id: str,
        workshop_id: str,
    ):
        from silver_sim.property_acquisition import (
            quote_workshop_acquisition as _quote_ws,
        )

        sim = self._cities[city_id]
        mats, base_prices, cash_ratio = self._resolve_property_acq_materials(
            "workshop", sim, workshop_id
        )
        grid = self.city_grid_of(city_id)
        zone_ring = (
            grid.zone_ring_of_building(
                workshop_id, self._property_acquisition_config.default_workshop_zone_ring
            )
            if grid is not None
            else self._property_acquisition_config.default_workshop_zone_ring
        )
        gov_acct = (
            self._polity_governance.governor_of_city(city_id)
            if (self._polity_governance is not None and self._polity_governance.enabled)
            else None
        )
        q = _quote_ws(
            city=sim,
            workshop_id=workshop_id,
            buyer_account=buyer_account,
            materials=mats,
            base_prices=base_prices,
            cash_cost_ratio=cash_ratio,
            config=self._property_acquisition_config,
            zone_ring=zone_ring,
            current_day=self._current_day,
            governor_account=gov_acct,
        )
        return self._apply_world_acq_standing_gate(q, buyer_account, city_id)

    def execute_workshop_acquisition(
        self,
        buyer_account: AccountId,
        city_id: str,
        workshop_id: str,
    ):
        from silver_sim.property_acquisition import (
            PropertyAcquisitionResult,
            execute_workshop_acquisition as _exec_ws,
        )

        gate_q = self.quote_workshop_acquisition(buyer_account, city_id, workshop_id)
        if not gate_q.can_acquire:
            return PropertyAcquisitionResult(ok=False, error=gate_q.reject_reason, quote=gate_q)

        sim = self._cities[city_id]
        prev_owner: AccountId | None = None
        lost_inputs: frozenset[str] = frozenset()
        lost_output = ""
        for ws in sim.workshops:
            if ws.workshop_id == workshop_id:
                prev_owner = ws.owner_account
                lost_inputs = frozenset(ig for ig, _iq in ws.full_input_demands)
                lost_output = ws.output_good_id
                break
        mats, base_prices, cash_ratio = self._resolve_property_acq_materials(
            "workshop", sim, workshop_id
        )
        grid = self.city_grid_of(city_id)
        zone_ring = (
            grid.zone_ring_of_building(
                workshop_id, self._property_acquisition_config.default_workshop_zone_ring
            )
            if grid is not None
            else self._property_acquisition_config.default_workshop_zone_ring
        )
        gov_acct = (
            self._polity_governance.governor_of_city(city_id)
            if (self._polity_governance is not None and self._polity_governance.enabled)
            else None
        )
        res = _exec_ws(
            city=sim,
            workshop_id=workshop_id,
            buyer_account=buyer_account,
            materials=mats,
            base_prices=base_prices,
            cash_cost_ratio=cash_ratio,
            config=self._property_acquisition_config,
            accounting_engine=self._accounting_engine,
            zone_ring=zone_ring,
            current_day=self._current_day,
            governor_account=gov_acct,
        )
        if res.ok:
            if grid is not None:
                grid.set_building_owner(workshop_id, buyer_account.entity_id)
            if prev_owner is not None and prev_owner.account_type is AccountType.TRADER:
                self._cleanup_orphaned_trader_routes_after_workshop_loss(
                    prev_owner.entity_id, city_id, lost_inputs, lost_output
                )
        return res

    def _cleanup_orphaned_trader_routes_after_workshop_loss(
        self,
        prev_owner_id: str,
        city_id: str,
        lost_inputs: frozenset[str],
        lost_output: str,
    ) -> int:
        if self._rival_tycoon_director is not None:
            return int(
                self._rival_tycoon_director.on_workshop_ownership_lost(
                    self, prev_owner_id, city_id, lost_inputs, lost_output
                )
            )
        from silver_sim.auto_route import AutoRouteActionType

        acct = AccountId(AccountType.TRADER, prev_owner_id)
        sim = self._cities[city_id]
        remaining_inputs = {
            ig
            for ws in sim.workshops
            if ws.owner_account == acct
            for ig, _iq in ws.full_input_demands
        }
        remaining_outputs = {
            ws.output_good_id for ws in sim.workshops if ws.owner_account == acct
        }
        detached = 0
        for fl in sorted(self._fleet_registry.list_fleets(), key=lambda f: f.fleet_id):
            if fl.owner_account != acct or not self._has_active_auto_route(fl):
                continue
            route = self._auto_routes.get(fl.fleet_id)
            if route is None:
                continue
            is_orphan = False
            for stop in route.stops:
                if stop.port_id != city_id:
                    continue
                for act in stop.actions:
                    if (
                        act.action_type is AutoRouteActionType.UNLOAD_TO_WAREHOUSE
                        and act.good_id in lost_inputs
                        and act.good_id not in remaining_inputs
                    ):
                        is_orphan = True
                        break
                    if (
                        act.action_type is AutoRouteActionType.LOAD_FROM_WAREHOUSE
                        and act.good_id == lost_output
                        and act.good_id not in remaining_outputs
                    ):
                        is_orphan = True
                        break
                if is_orphan:
                    break
            if is_orphan:
                self.clear_merchant_auto_route(fl.fleet_id)
                detached += 1
        return detached

    def quote_housing_acquisition(
        self,
        buyer_account: AccountId,
        city_id: str,
        building_id: str,
    ):
        from silver_sim.property_acquisition import (
            quote_housing_acquisition as _quote_h,
        )

        sim = self._cities[city_id]
        mats, base_prices, cash_ratio = self._resolve_property_acq_materials(
            "housing", sim, building_id
        )
        gov_acct = (
            self._polity_governance.governor_of_city(city_id)
            if (self._polity_governance is not None and self._polity_governance.enabled)
            else None
        )
        q = _quote_h(
            city=sim,
            building_id=building_id,
            buyer_account=buyer_account,
            materials=mats,
            base_prices=base_prices,
            cash_cost_ratio=cash_ratio,
            config=self._property_acquisition_config,
            current_day=self._current_day,
            governor_account=gov_acct,
        )
        return self._apply_world_acq_standing_gate(q, buyer_account, city_id)

    def execute_housing_acquisition(
        self,
        buyer_account: AccountId,
        city_id: str,
        building_id: str,
    ):
        from silver_sim.property_acquisition import (
            PropertyAcquisitionResult,
            execute_housing_acquisition as _exec_h,
        )

        gate_q = self.quote_housing_acquisition(buyer_account, city_id, building_id)
        if not gate_q.can_acquire:
            return PropertyAcquisitionResult(ok=False, error=gate_q.reject_reason, quote=gate_q)

        sim = self._cities[city_id]
        mats, base_prices, cash_ratio = self._resolve_property_acq_materials(
            "housing", sim, building_id
        )
        gov_acct = (
            self._polity_governance.governor_of_city(city_id)
            if (self._polity_governance is not None and self._polity_governance.enabled)
            else None
        )
        res = _exec_h(
            city=sim,
            building_id=building_id,
            buyer_account=buyer_account,
            materials=mats,
            base_prices=base_prices,
            cash_cost_ratio=cash_ratio,
            config=self._property_acquisition_config,
            accounting_engine=self._accounting_engine,
            current_day=self._current_day,
            governor_account=gov_acct,
        )
        if res.ok:
            grid = self.city_grid_of(city_id)
            if grid is not None:
                grid.set_building_owner(building_id, buyer_account.entity_id)
        return res

    def _workshop_rebuild_rules(self) -> tuple[bool, Fraction]:
        ce = getattr(self._city_expansion_handler, "config", None)
        if ce is not None and hasattr(ce, "workshop_rebuild_enabled"):
            return (
                bool(ce.workshop_rebuild_enabled),
                ce.workshop_rebuild_cash_cost_multiplier,
            )
        return True, Fraction(1, 1)

    def quote_workshop_rebuild(
        self,
        owner_account: AccountId,
        city_id: str,
        old_workshop_id: str,
        target_good_id: str,
    ) -> dict[str, Any]:
        from silver_sim.city_grid import is_workshop_allowed_in_zone, zone_of_cell

        enabled, mult = self._workshop_rebuild_rules()
        if not enabled:
            return {"ok": False, "can_rebuild": False, "error": "rebuild_disabled"}
        if city_id not in self._cities:
            return {"ok": False, "can_rebuild": False, "error": "unknown_city"}
        sim = self._cities[city_id]
        old_ws = None
        for ws in sim.workshops:
            if ws.workshop_id == old_workshop_id:
                old_ws = ws
                break
        if old_ws is None:
            return {"ok": False, "can_rebuild": False, "error": "workshop_not_found"}
        if old_ws.owner_account != owner_account:
            return {"ok": False, "can_rebuild": False, "error": "not_owner"}
        if owner_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            return {"ok": False, "can_rebuild": False, "error": "invalid_owner_type"}
        wh_type = (
            WarehouseOwnerType.PLAYER
            if owner_account.account_type is AccountType.PLAYER
            else WarehouseOwnerType.TRADER
        )
        wh = self.get_merchant_warehouse(wh_type, city_id, owner_account.entity_id)
        if wh is None:
            return {"ok": False, "can_rebuild": False, "error": "no_warehouse"}
        if (
            self._polity_governance is not None
            and self._polity_governance.enabled
            and int(self._polity_governance.standing_tier_for_city(owner_account, city_id))
            < int(self._polity_governance.config.min_tier_for_property)
        ):
            return {"ok": False, "can_rebuild": False, "error": "standing_tier_too_low"}
        if target_good_id == old_ws.output_good_id:
            return {"ok": False, "can_rebuild": False, "error": "same_output_good"}
        if target_good_id not in sim.market.specialty_goods:
            return {"ok": False, "can_rebuild": False, "error": "not_specialty_good"}
        cat = self._rival_build_catalog
        if cat is None or target_good_id not in cat.recipes_by_output:
            return {"ok": False, "can_rebuild": False, "error": "recipe_not_found"}
        bp = cat.recipes_by_output[target_good_id]
        tier_i = int(bp.tier)
        grid = self.city_grid_of(city_id)
        old_gx: int | None = None
        old_gy: int | None = None
        old_facing = ""
        if grid is not None:
            gb = grid.get_building_by_id(old_workshop_id)
            if gb is not None:
                old_gx = int(gb.gx)
                old_gy = int(gb.gy)
                old_facing = str(gb.facing)
                z = zone_of_cell(grid.template, old_gx, old_gy)
                if not is_workshop_allowed_in_zone(
                    "workshop",
                    target_good_id,
                    z,
                    grid.wall_stage,
                    grid.rules.workshop_zone_policy,
                    grid.template.light_industry_goods,
                ):
                    return {"ok": False, "can_rebuild": False, "error": "zone_disallowed"}
        base_cash = cat.workshop_cash_cost_by_tier.get(
            tier_i, cat.workshop_cash_cost_by_tier.get(1)
        )
        base_cash_raw = base_cash.raw if base_cash is not None else 0
        cash_cost_raw = (base_cash_raw * mult.numerator) // mult.denominator
        if mult.numerator > 0 and (base_cash_raw * mult.numerator) % mult.denominator != 0:
            cash_cost_raw += 1
        bal_raw = self._ledger.balance_of(owner_account).raw
        can_rebuild = bal_raw >= cash_cost_raw
        req_mats = dict(
            cat.workshop_required_materials_by_tier.get(
                tier_i, cat.workshop_required_materials_by_tier.get(1, {})
            )
        )
        return {
            "ok": True,
            "can_rebuild": can_rebuild,
            "error": "" if can_rebuild else "insufficient_funds",
            "city_id": city_id,
            "old_workshop_id": old_workshop_id,
            "old_output_good_id": old_ws.output_good_id,
            "target_good_id": target_good_id,
            "recipe_id": bp.recipe_id,
            "tier": tier_i,
            "worker_class": bp.worker_class,
            "max_workers": int(bp.max_workers),
            "full_output_qty": bp.full_output_qty,
            "full_input_demands": bp.full_input_demands,
            "required_materials": req_mats,
            "build_days": int(cat.workshop_build_days),
            "cash_cost_raw": cash_cost_raw,
            "balance_raw": bal_raw,
            "fixed_gx": old_gx,
            "fixed_gy": old_gy,
            "fixed_facing": old_facing,
        }

    def rebuild_workshop(
        self,
        owner_account: AccountId,
        city_id: str,
        old_workshop_id: str,
        target_good_id: str,
    ) -> dict[str, Any]:
        q = self.quote_workshop_rebuild(
            owner_account, city_id, old_workshop_id, target_good_id
        )
        if not q.get("ok", False) or not q.get("can_rebuild", False):
            return {"ok": False, "error": q.get("error", "rebuild_rejected"), "quote": q}
        sim = self._cities[city_id]
        wh_type = (
            WarehouseOwnerType.PLAYER
            if owner_account.account_type is AccountType.PLAYER
            else WarehouseOwnerType.TRADER
        )
        wh = self.get_merchant_warehouse(wh_type, city_id, owner_account.entity_id)
        if wh is None:
            return {"ok": False, "error": "no_warehouse"}
        old_gx: int | None = q["fixed_gx"]
        old_gy: int | None = q["fixed_gy"]
        old_facing = str(q["fixed_facing"])
        removed = sim.remove_workshop(old_workshop_id)
        if removed is None:
            return {"ok": False, "error": "workshop_not_found"}
        lost_inputs = frozenset(ig for ig, _iq in removed.full_input_demands)
        lost_output = removed.output_good_id
        grid = self.city_grid_of(city_id)
        if grid is not None:
            grid.remove_building(old_workshop_id)
        cat = self._rival_build_catalog
        assert cat is not None
        proj = sim.start_workshop_construction(
            owner_account=owner_account,
            owner_warehouse=wh,
            worker_class=q["worker_class"],
            max_workers=int(q["max_workers"]),
            output_good_id=target_good_id,
            full_output_qty=q["full_output_qty"],
            full_input_demands=q["full_input_demands"],
            required_materials=q["required_materials"],
            base_prices=cat.base_prices,
            total_build_days=int(q["build_days"]),
            cash_cost=Money(raw=int(q["cash_cost_raw"]), scale=self._config.money_scale),
            round_index=self._current_day + 1,
            recipe_id=str(q["recipe_id"]),
            tier=int(q["tier"]),
            fixed_gx=old_gx,
            fixed_gy=old_gy,
            fixed_facing=old_facing,
        )
        new_wid = proj.workshop_spec.workshop_id if proj.workshop_spec is not None else ""
        if grid is not None:
            grid.place_construction_site(
                proj.project_id,
                "workshop",
                new_wid,
                owner_account.entity_id,
                target_good_id,
                int(q["tier"]),
                1,
                gx=old_gx,
                gy=old_gy,
                w=2,
                h=2,
                facing=old_facing,
            )
        if owner_account.account_type is AccountType.TRADER:
            self._cleanup_orphaned_trader_routes_after_workshop_loss(
                owner_account.entity_id, city_id, lost_inputs, lost_output
            )
        return {
            "ok": True,
            "project": proj,
            "project_id": proj.project_id,
            "old_workshop_id": old_workshop_id,
            "new_workshop_id": new_wid,
            "released_workers": int(removed.active_workers),
            "fixed_gx": old_gx,
            "fixed_gy": old_gy,
            "fixed_facing": old_facing,
            "cash_cost_raw": int(q["cash_cost_raw"]),
            "quote": q,
        }

    def advance_day(self) -> WorldDayReport:
        """推進一整日（連續推進 ticks_per_day 個 tick 至完成當日同步日結算）。"""
        ticks: list[TickReport] = []
        settlement: WorldDailySettlementReport | None = None
        while settlement is None:
            tick_rep = self.advance_tick()
            ticks.append(tick_rep)
            settlement = tick_rep.daily_settlement
        return WorldDayReport(
            day_index=settlement.day_index,
            tick_reports=tuple(ticks),
            settlement=settlement,
        )

    def emergency_relief_rules(self) -> dict[str, Any]:
        return dict(self._emergency_relief_rules)

    def export_emergency_relief_state(self) -> dict[str, Any]:
        return {
            "grants_used": int(self._emergency_relief_state.get("grants_used", 0)),
            "last_grant_day": int(self._emergency_relief_state.get("last_grant_day", -1)),
            "total_relief_paid_raw": int(self._emergency_relief_state.get("total_relief_paid_raw", 0)),
            "permit_grants_by_circle": {
                str(k): int(v)
                for k, v in (self._emergency_relief_state.get("permit_grants_by_circle", {}) or {}).items()
            },
            "last_permit_grant_day_by_circle": {
                str(k): int(v)
                for k, v in (self._emergency_relief_state.get("last_permit_grant_day_by_circle", {}) or {}).items()
            },
        }

    def restore_emergency_relief_state(self, state: Mapping[str, Any] | None) -> None:
        if not isinstance(state, Mapping):
            self._emergency_relief_state = {
                "grants_used": 0,
                "last_grant_day": -1,
                "total_relief_paid_raw": 0,
                "permit_grants_by_circle": {},
                "last_permit_grant_day_by_circle": {},
            }
            return
        pg_in = state.get("permit_grants_by_circle", {})
        lp_in = state.get("last_permit_grant_day_by_circle", {})
        self._emergency_relief_state = {
            "grants_used": max(0, int(state.get("grants_used", 0))),
            "last_grant_day": int(state.get("last_grant_day", -1)),
            "total_relief_paid_raw": max(0, int(state.get("total_relief_paid_raw", 0))),
            "permit_grants_by_circle": {
                str(k): max(0, int(v)) for k, v in (pg_in.items() if isinstance(pg_in, Mapping) else ())
            },
            "last_permit_grant_day_by_circle": {
                str(k): int(v) for k, v in (lp_in.items() if isinstance(lp_in, Mapping) else ())
            },
        }

    def _count_player_ships(self, player_account: AccountId) -> int:
        total = 0
        for fl in self._fleet_registry.list_fleets():
            if fl.owner_account == player_account:
                total += len(fl.ships)
        return total

    def get_emergency_relief_status(
        self, player_account: AccountId, city_id: str = ""
    ) -> dict[str, Any]:
        """唯讀查詢玩家破產／商引死鎖緊急救濟資格（嚴守不憑空印銀）。"""
        rules = self._emergency_relief_rules
        enabled = bool(rules.get("enabled", True))
        m_scale = self._config.money_scale
        low_thr_f: Fraction = rules["low_cash_threshold_taels"]
        stipend_f: Fraction = rules["relief_stipend_taels"]
        low_thr_raw = (low_thr_f.numerator * m_scale) // low_thr_f.denominator
        stipend_raw = (stipend_f.numerator * m_scale) // stipend_f.denominator
        cooldown_days = max(0, int(rules.get("cooldown_days", 30)))
        max_grants = max(0, int(rules.get("max_grants_per_player", 3)))
        standing_floor = max(0, int(rules.get("standing_floor_points", 50)))
        permit_grant_pts = max(0, int(rules.get("permit_relief_standing_grant_points", 15)))
        permit_cd = max(0, int(rules.get("permit_relief_cooldown_days", 30)))
        max_permit_grants = max(0, int(rules.get("max_permit_grants_per_circle", 3)))

        cash_raw = int(self._ledger.balance_of(player_account).raw)
        ship_count = self._count_player_ships(player_account)
        is_neg_cash = cash_raw < 0
        in_crisis = is_neg_cash or (ship_count == 0 and cash_raw < low_thr_raw)

        cur_day = int(self._current_day)
        grants_used = int(self._emergency_relief_state.get("grants_used", 0))
        last_grant_day = int(self._emergency_relief_state.get("last_grant_day", -1))
        cd_rem = (
            max(0, cooldown_days - (cur_day - last_grant_day))
            if last_grant_day >= 0
            else 0
        )

        # 依確定性順序盤點合法公庫可動用餘額（絕不透支公庫、絕不印銀）
        target_cid = city_id if (city_id and city_id in self._cities) else self._city_ids[0]
        circle_id = (
            str(self._polity_governance.circle_of_city(target_cid) or "")
            if self._polity_governance is not None
            else ""
        )
        known_accts = set(self._ledger.list_accounts())
        available_pool_raw = 0
        seen_accts: set[AccountId] = set()
        if circle_id:
            g_acct = AccountId(AccountType.GOV, circle_id)
            if g_acct in known_accts:
                seen_accts.add(g_acct)
                available_pool_raw += max(0, self._ledger.balance_of(g_acct).raw)
        sim_t = self._cities.get(target_cid)
        if sim_t is not None:
            for c_acct in (
                AccountId(AccountType.CITY_TREASURY, target_cid),
                AccountId(AccountType.CITY, target_cid),
            ):
                if c_acct not in seen_accts and c_acct in known_accts:
                    seen_accts.add(c_acct)
                    available_pool_raw += max(0, self._ledger.balance_of(c_acct).raw)
        if self._polity_governance is not None:
            for cir_other in self._polity_governance.circle_ids:
                g_other = AccountId(AccountType.GOV, cir_other)
                if g_other not in seen_accts and g_other in known_accts:
                    seen_accts.add(g_other)
                    available_pool_raw += max(0, self._ledger.balance_of(g_other).raw)

        est_payout_raw = min(stipend_raw, available_pool_raw)
        can_claim_cash = (
            enabled
            and in_crisis
            and grants_used < max_grants
            and cd_rem == 0
            and est_payout_raw > 0
        )

        # 商引卡死救濟資格
        standing_pts = 0
        standing_tier = 0
        pg_enabled = self._polity_governance is not None and self._polity_governance.enabled
        if pg_enabled and circle_id:
            standing_pts = int(self._polity_governance.standing_points(player_account, circle_id))
            standing_tier = int(self._polity_governance.standing_tier(player_account, circle_id))
        pg_map = self._emergency_relief_state.get("permit_grants_by_circle", {})
        lp_map = self._emergency_relief_state.get("last_permit_grant_day_by_circle", {})
        p_used = int(pg_map.get(circle_id, 0)) if circle_id else 0
        p_last = int(lp_map.get(circle_id, -1)) if circle_id else -1
        p_cd_rem = max(0, permit_cd - (cur_day - p_last)) if p_last >= 0 else 0
        permit_deadlocked = (
            pg_enabled
            and bool(circle_id)
            and standing_pts < standing_floor
            and (ship_count == 0 or cash_raw < low_thr_raw)
        )
        can_claim_permit = (
            enabled
            and permit_deadlocked
            and p_used < max_permit_grants
            and p_cd_rem == 0
            and permit_grant_pts > 0
        )

        return {
            "enabled": enabled,
            "city_id": target_cid,
            "circle_id": circle_id,
            "in_crisis": in_crisis,
            "is_negative_cash": is_neg_cash,
            "cash_raw": cash_raw,
            "ship_count": ship_count,
            "low_cash_threshold_raw": low_thr_raw,
            "relief_stipend_raw": stipend_raw,
            "available_pool_raw": available_pool_raw,
            "estimated_payout_raw": est_payout_raw,
            "grants_used": grants_used,
            "max_grants": max_grants,
            "cooldown_days_remaining": cd_rem,
            "total_relief_paid_raw": int(self._emergency_relief_state.get("total_relief_paid_raw", 0)),
            "can_claim_cash": can_claim_cash,
            "standing_points": standing_pts,
            "standing_tier": standing_tier,
            "standing_floor_points": standing_floor,
            "permit_grant_points": permit_grant_pts,
            "permit_grants_used": p_used,
            "max_permit_grants": max_permit_grants,
            "permit_cooldown_days_remaining": p_cd_rem,
            "can_claim_permit": can_claim_permit,
        }

    def execute_emergency_cash_relief(
        self, player_account: AccountId, city_id: str = ""
    ) -> dict[str, Any]:
        """從既有合法公庫（GOV -> CITY_TREASURY -> CITY -> 其他 GOV）雙邊撥付急難週轉款，嚴禁印銀。"""
        if player_account.account_type is not AccountType.PLAYER:
            return {"ok": False, "error": "player_only", "message": "僅限玩家商號申領急難週轉"}
        st = self.get_emergency_relief_status(player_account, city_id)
        if not st["enabled"]:
            return {"ok": False, "error": "disabled", "message": "急難週轉救濟未啟用"}
        if not st["in_crisis"]:
            return {"ok": False, "error": "not_in_crisis", "message": "目前未達財政危機門檻"}
        if int(st["grants_used"]) >= int(st["max_grants"]):
            return {"ok": False, "error": "max_grants_reached", "message": "已達本局急難週轉次數上限"}
        if int(st["cooldown_days_remaining"]) > 0:
            return {
                "ok": False,
                "error": "cooldown_active",
                "message": f"尚須冷卻 {int(st['cooldown_days_remaining'])} 日方可再領",
            }
        target_cid = str(st["city_id"])
        circle_id = str(st["circle_id"])
        remaining_raw = int(st["relief_stipend_raw"])
        if remaining_raw <= 0:
            return {"ok": False, "error": "zero_stipend", "message": "週轉額度為零"}

        known_accts = set(self._ledger.list_accounts())
        candidates: list[tuple[AccountId, MoneyFlowCategory, str]] = []
        seen: set[AccountId] = set()
        if circle_id:
            g_acct = AccountId(AccountType.GOV, circle_id)
            if g_acct in known_accts:
                candidates.append((g_acct, MoneyFlowCategory.NAVAL_BOUNTY, "gov"))
                seen.add(g_acct)
        for c_acct in (
            AccountId(AccountType.CITY_TREASURY, target_cid),
            AccountId(AccountType.CITY, target_cid),
        ):
            if c_acct not in seen and c_acct in known_accts:
                candidates.append((c_acct, MoneyFlowCategory.GOVERNOR_DIVIDEND, "treasury"))
                seen.add(c_acct)
        if self._polity_governance is not None:
            for cir_other in self._polity_governance.circle_ids:
                g_other = AccountId(AccountType.GOV, cir_other)
                if g_other not in seen and g_other in known_accts:
                    candidates.append((g_other, MoneyFlowCategory.NAVAL_BOUNTY, "gov"))
                    seen.add(g_other)

        from silver_sim.ledger import TransferSpec

        m_scale = self._config.money_scale
        paid_total_raw = 0
        transfers: list[dict[str, Any]] = []
        day_no = int(self._current_day)
        round_idx = self.active_round_index

        for src_acct, cat, kind_tag in candidates:
            if remaining_raw <= 0:
                break
            avail = max(0, int(self._ledger.balance_of(src_acct).raw))
            if avail <= 0:
                continue
            chunk_raw = min(remaining_raw, avail)
            memo = f"emergency_relief:{kind_tag}:{target_cid}:{day_no}"
            self._ledger.transfer(
                round_idx,
                TransferSpec(
                    category=cat,
                    from_account=src_acct,
                    to_account=player_account,
                    amount=Money(raw=chunk_raw, scale=m_scale),
                    nature=ExpenseNature.PASSIVE,
                    memo=memo,
                ),
            )
            if self._accounting_engine is not None:
                if cat is MoneyFlowCategory.NAVAL_BOUNTY:
                    self._accounting_engine.record_naval_bounty(
                        gov_account=src_acct,
                        recipient_account=player_account,
                        fleet_id="emergency_relief",
                        amount_raw=chunk_raw,
                        city_id=target_cid,
                    )
                else:
                    self._accounting_engine.record_governor_dividend(
                        treasury_account=src_acct,
                        governor_account=player_account,
                        amount_raw=chunk_raw,
                        city_id=target_cid,
                    )
            paid_total_raw += chunk_raw
            remaining_raw -= chunk_raw
            transfers.append({
                "from_account": f"{src_acct.account_type.value}:{src_acct.entity_id}",
                "category": cat.value,
                "amount_raw": chunk_raw,
            })

        if paid_total_raw <= 0:
            return {"ok": False, "error": "official_funds_empty", "message": "官府海事公庫目前無可用週轉銀兩"}

        self._emergency_relief_state["grants_used"] = int(self._emergency_relief_state.get("grants_used", 0)) + 1
        self._emergency_relief_state["last_grant_day"] = day_no
        self._emergency_relief_state["total_relief_paid_raw"] = (
            int(self._emergency_relief_state.get("total_relief_paid_raw", 0)) + paid_total_raw
        )
        return {
            "ok": True,
            "paid_raw": paid_total_raw,
            "transfers": transfers,
            "status": self.get_emergency_relief_status(player_account, target_cid),
        }

    def execute_emergency_permit_relief(
        self, player_account: AccountId, city_id: str = ""
    ) -> dict[str, Any]:
        """當玩家 0 船或低現金且商引聲望低於 Tier 1 門檻時，透過緊急官運護航委任發放基礎商引聲望。"""
        if player_account.account_type is not AccountType.PLAYER:
            return {"ok": False, "error": "player_only", "message": "僅限玩家商號申領商引救濟"}
        st = self.get_emergency_relief_status(player_account, city_id)
        if not st["enabled"]:
            return {"ok": False, "error": "disabled", "message": "緊急商引救濟未啟用"}
        if not st["can_claim_permit"]:
            return {"ok": False, "error": "not_eligible", "message": "目前不符合緊急商引救濟條件"}
        circle_id = str(st["circle_id"])
        target_cid = str(st["city_id"])
        pg = self._polity_governance
        assert pg is not None
        cur_pts = int(pg.standing_points(player_account, circle_id))
        floor_pts = int(st["standing_floor_points"])
        grant_pts = min(int(st["permit_grant_points"]), max(0, floor_pts - cur_pts))
        if grant_pts <= 0:
            return {"ok": False, "error": "already_above_floor", "message": "商引聲望已達基礎門檻"}
        # 以無折扣基礎稅額等值呼叫既有 record_contribution（權重 1.0）
        base_equiv_raw = grant_pts * int(pg._divisor_raw)
        pg.record_contribution(target_cid, player_account, base_equiv_raw, "market_trade")
        pg_map = self._emergency_relief_state.setdefault("permit_grants_by_circle", {})
        lp_map = self._emergency_relief_state.setdefault("last_permit_grant_day_by_circle", {})
        pg_map[circle_id] = int(pg_map.get(circle_id, 0)) + 1
        lp_map[circle_id] = int(self._current_day)
        return {
            "ok": True,
            "circle_id": circle_id,
            "granted_points": grant_pts,
            "new_standing_points": int(pg.standing_points(player_account, circle_id)),
            "new_standing_tier": int(pg.standing_tier(player_account, circle_id)),
            "status": self.get_emergency_relief_status(player_account, target_cid),
        }


def _parse_emergency_relief_rules_py(raw: Mapping[str, Any] | None) -> dict[str, Any]:
    src = raw if isinstance(raw, Mapping) else {}
    return {
        "enabled": bool(src.get("enabled", True)),
        "low_cash_threshold_taels": Fraction(str(src.get("low_cash_threshold_taels", "3000"))),
        "relief_stipend_taels": Fraction(str(src.get("relief_stipend_taels", "2000"))),
        "cooldown_days": max(0, int(src.get("cooldown_days", 30))),
        "max_grants_per_player": max(0, int(src.get("max_grants_per_player", 3))),
        "standing_floor_points": max(0, int(src.get("standing_floor_points", 50))),
        "permit_relief_standing_grant_points": max(0, int(src.get("permit_relief_standing_grant_points", 15))),
        "permit_relief_cooldown_days": max(0, int(src.get("permit_relief_cooldown_days", 30))),
        "max_permit_grants_per_circle": max(0, int(src.get("max_permit_grants_per_circle", 3))),
    }
