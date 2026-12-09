"""24 tick 多城市世界推進時鐘、全城同步日結算、船員日薪與全世界雙重守恆控制器。

規格依據：
- docs/design/economy_v9.md §3.1（每日 N tick 推進、每 tick 先航行靠港再港口交易／收購單交貨／裝卸／起航、
  末 tick 全城同步日結算、自動船隊同港依進港先後公平排隊）
- docs/design/economy_v9.md §3.2（全圖含在途船艙與施工消耗之全世界貨物守恆）
- docs/design/economy_v9.md §4.2, §4.5（每日船員日薪與全圖金錢守恆）
- docs/design/economy_v9.md §7.3, §7.4, §8.1（散商掛鉤、玩家手動／自動循環航線與港口臨時收購單整合）
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import Protocol

from silver_sim.auto_route import (
    AutoRouteActionRecord,
    PlayerAutoRoute,
    execute_player_auto_route_at_port,
)
from silver_sim.buy_orders import BuyOrderDeliveryReceipt
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    Fleet,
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
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ConservationReport,
    ExpenseNature,
    Ledger,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.market import TradeReceipt
from silver_sim.sea_chart import SeaChart, VoyageState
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

        self._config = config
        self._sea_chart = sea_chart
        self._ledger = ledger
        self._cities = city_map
        self._fleet_registry = fleet_registry
        self._trader_ai_handler = trader_ai_handler
        self._city_expansion_handler = city_expansion_handler
        self._auto_routes: dict[str, PlayerAutoRoute] = {}
        self._current_tick = 0
        self._current_day = 0
        self._day_start_goods: dict[str, Quantity] = self.snapshot_all_goods()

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
    def current_tick(self) -> int:
        return self._current_tick

    @property
    def current_day(self) -> int:
        return self._current_day

    @property
    def active_round_index(self) -> int:
        """目前正在進行中的交易／結算日編號（第 1 日 = 1）。"""
        return self._current_day + 1

    def set_trader_ai_handler(self, handler: TraderPortHandler | None) -> None:
        self._trader_ai_handler = handler

    def set_city_expansion_handler(
        self, handler: CityExpansionStepHandler | None
    ) -> None:
        self._city_expansion_handler = handler

    def get_city(self, city_id: str) -> SingleCitySimulation:
        if city_id not in self._cities:
            raise KeyError(f"Unknown city: {city_id!r}")
        return self._cities[city_id]

    def list_city_ids(self) -> tuple[str, ...]:
        return tuple(sorted(self._cities.keys()))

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

    def set_player_auto_route(
        self, fleet_id: str, auto_route: PlayerAutoRoute
    ) -> None:
        fleet = self._fleet_registry.get_fleet(fleet_id)
        if fleet.owner_account.account_type is not AccountType.PLAYER:
            raise FleetOwnershipError(
                f"Cannot attach PlayerAutoRoute to non-player fleet {fleet_id!r}"
            )
        self._auto_routes[fleet_id] = auto_route

    def get_player_auto_route(self, fleet_id: str) -> PlayerAutoRoute | None:
        return self._auto_routes.get(fleet_id)

    def pause_player_auto_route(self, fleet_id: str) -> None:
        route = self._auto_routes.get(fleet_id)
        if route is None:
            raise KeyError(f"No auto route attached to fleet {fleet_id!r}")
        route.pause()

    def resume_player_auto_route(self, fleet_id: str) -> None:
        route = self._auto_routes.get(fleet_id)
        if route is None:
            raise KeyError(f"No auto route attached to fleet {fleet_id!r}")
        route.resume()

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

    def player_depart_fleet(
        self,
        *,
        fleet_id: str,
        destination_port_id: str,
    ) -> VoyageState:
        return self._fleet_registry.depart_fleet(
            fleet_id=fleet_id,
            destination_port_id=destination_port_id,
            sea_chart=self._sea_chart,
            current_tick=self._current_tick,
            port_min_stay_ticks=self._config.port_min_stay_ticks,
            min_voyage_ticks=self._config.min_voyage_ticks,
        )

    def player_merge_fleets(
        self, *, target_fleet_id: str, source_fleet_id: str
    ) -> Fleet:
        merged = self._fleet_registry.merge_fleets(
            target_fleet_id=target_fleet_id,
            source_fleet_id=source_fleet_id,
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
        return city.deliver_fleet_to_buy_orders(
            fleet=fleet,
            good_id=good_id,
            max_quantity=max_quantity,
            round_index=self.active_round_index,
        )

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
        return city.deliver_fleet_to_buy_order(
            fleet=fleet,
            order_id=order_id,
            quantity=quantity,
            round_index=self.active_round_index,
        )

    # === 核心時間推進與日終同步結算（§3.1, §3.2, §4.2, §4.5） ===

    def _run_world_daily_settlement(
        self, day_index: int
    ) -> WorldDailySettlementReport:
        city_reports: list[tuple[str, DailyStepReport]] = []
        produced_raw: dict[str, int] = {}
        resident_raw: dict[str, int] = {}
        workshop_raw: dict[str, int] = {}
        construction_raw: dict[str, int] = {}

        sorted_city_ids = self.list_city_ids()
        pre_by_city: dict[str, PreStep9CitySnapshot] = {}
        for cid in sorted_city_ids:
            pre_by_city[cid] = self._cities[cid].advance_day_steps_1_to_8()

        if self._city_expansion_handler is not None:
            self._city_expansion_handler.on_daily_settlement_step9(
                self,
                day_index=day_index,
                pre_step9_by_city=pre_by_city,
            )

        for cid in sorted_city_ids:
            city = self._cities[cid]
            rep = city.finalize_day_step_10(pre_by_city[cid])
            city_reports.append((cid, rep))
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

        # §4.2：全圖所有船隊（停港與海上在途）結算每日船員日薪（被動支出 -> 火星池）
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

        # §4.5：當日與全期金錢守恆
        self._ledger.verify_conservation(round_index=day_index)
        money_conservation = self._ledger.verify_conservation()

        # §3.2：全世界（全圖倉庫＋停港與在途船艙＋建築施工消耗）貨物守恆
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
        )
        self._day_start_goods = day_end_goods
        self._current_day += 1

        return WorldDailySettlementReport(
            day_index=day_index,
            city_reports=tuple(city_reports),
            crew_wage_payments=tuple(crew_payments),
            money_conservation=money_conservation,
            global_goods_conservation=goods_conservation,
        )

    def advance_tick(self) -> TickReport:
        """推進 1 個小時（tick）：海上航行與靠港 → 港口自動貿易裝卸起航 → 末 tick 日結算。"""
        self._current_tick += 1
        tick_idx = self._current_tick
        day_index = self._current_day + 1
        tick_in_day = ((tick_idx - 1) % self._config.ticks_per_day) + 1

        # 1. 海上航行與靠港
        arrived_ids: list[str] = []
        for fl in self._fleet_registry.list_fleets():
            if fl.status is FleetStatus.SAILING:
                arrived = fl.advance_voyage_tick(
                    current_tick=tick_idx,
                    min_voyage_ticks=self._config.min_voyage_ticks,
                )
                if arrived:
                    fl.cargo_hold.increment_all_hops()
                    arrived_ids.append(fl.fleet_id)

        # 2. 港口自動執行（玩家自動循環航線與散商共依進港先後排隊，同 tick 同時抵港依船隊編號排序）
        auto_records: list[tuple[str, tuple[AutoRouteActionRecord, ...]]] = []
        departed_ids: list[str] = []
        for port_id in self._sea_chart.list_port_ids():
            if port_id not in self._cities:
                continue
            city_sim = self._cities[port_id]
            docked_fleets = self._fleet_registry.docked_fleets_at_port(port_id)
            for fl in docked_fleets:
                if fl.owner_account.account_type is AccountType.PLAYER:
                    auto_route = self._auto_routes.get(fl.fleet_id)
                    if auto_route is not None and auto_route.enabled:
                        player_wh = self.get_player_warehouse(
                            port_id, fl.owner_account.entity_id
                        )
                        recs, next_port = execute_player_auto_route_at_port(
                            fleet=fl,
                            auto_route=auto_route,
                            market=city_sim.market,
                            player_warehouse=player_wh,
                            ledger=self._ledger,
                            round_index=day_index,
                            current_tick=tick_idx,
                            port_min_stay_ticks=self._config.port_min_stay_ticks,
                            per_good_spaces=self._config.per_good_cargo_spaces,
                            default_good_cargo_space=self._config.default_good_cargo_space,
                        )
                        if recs:
                            auto_records.append((fl.fleet_id, recs))
                        if next_port is not None:
                            self._fleet_registry.depart_fleet(
                                fleet_id=fl.fleet_id,
                                destination_port_id=next_port,
                                sea_chart=self._sea_chart,
                                current_tick=tick_idx,
                                port_min_stay_ticks=self._config.port_min_stay_ticks,
                                min_voyage_ticks=self._config.min_voyage_ticks,
                            )
                            departed_ids.append(fl.fleet_id)
                elif (
                    fl.owner_account.account_type is AccountType.TRADER
                    and self._trader_ai_handler is not None
                ):
                    self._trader_ai_handler.handle_docked_trader_fleet(
                        self, fl, port_id, tick_idx
                    )
                    if fl.voyage is not None:
                        departed_ids.append(fl.fleet_id)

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
