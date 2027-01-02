"""G30A 自動航線三項核心修正單元測試（1:1 對應 Python / GDScript 核心修補）。"""

from __future__ import annotations

from fractions import Fraction
from pathlib import Path
from types import SimpleNamespace

from silver_sim.auto_route import (
    ACTION_MODE_AUTO,
    CREW_REFILL_MAX,
    CREW_REFILL_MIN,
    PAUSE_REASON_EMPTY_LOOPS,
    PAUSE_REASON_STUCK_CREW,
    AutoRouteAction,
    AutoRouteActionType,
    AutoRouteStop,
    PlayerAutoRoute,
    compute_auto_route_stop_plan,
    execute_player_auto_route_at_port,
)
from silver_sim.construction import ConstructionStatus
from silver_sim.fixed_point import Money, Quantity
from silver_sim.fleet import FleetStatus, Ship
from silver_sim.ledger import AccountId, AccountType
from silver_sim.shipbuilding import ShipbuildingStatus
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType
from silver_sim.world_data import build_world_from_data, load_world_data


def _build_real_world(home_port: str = "ningbo", cash_whole: int = 500000):
    bundle = load_world_data(Path(__file__).resolve().parents[1] / "data")
    built = build_world_from_data(
        bundle,
        seed_override=12345,
        broker_intel_enabled_override=True,
    )
    world = built.world
    player_acct = AccountId(AccountType.PLAYER, "player_g30a")
    world.ledger.register_account(
        player_acct, Money.from_whole(cash_whole, world.ledger.money_scale)
    )
    spec = built.ship_types["fuchuan"]
    ship = Ship(ship_id="p_g30a_s1", ship_type=spec, crew_count=spec.min_crew)
    fleet = world.fleet_registry.create_fleet(
        "p_g30a_f1",
        owner_account=player_acct,
        port_id=home_port,
        ships=(ship,),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    city_home = world.get_city(home_port)
    wh = city_home.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, home_port, "player_g30a")
    )
    return built, world, player_acct, spec, fleet, wh


def test_fix1_resume_resets_empty_loop_counter_and_pause_reason() -> None:
    _, world, _, _, _, _ = _build_real_world("ningbo")
    port_b = next(cid for cid in world.list_city_ids() if cid != "ningbo")
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id="ningbo", actions=()),
            AutoRouteStop(port_id=port_b, actions=()),
        ),
        sea_chart=world.sea_chart,
        auto_pause_on_empty_loops=True,
        empty_loop_pause_threshold=2,
    )
    assert route.complete_loop_check(port_b, 10, 1) is False
    assert route.consecutive_empty_loops == 1
    assert route.complete_loop_check(port_b, 20, 2) is True
    assert route.enabled is False
    assert route.consecutive_empty_loops == 2
    assert route.last_pause_reason == PAUSE_REASON_EMPTY_LOOPS

    route.resume()
    assert route.enabled is True
    assert route.consecutive_empty_loops == 0
    assert route.last_pause_reason == ""


def test_fix1_resume_at_last_stop_does_not_deadlock_and_departs() -> None:
    built, world, _, _, fleet, wh = _build_real_world("ningbo")
    port_a = "ningbo"
    port_b = next(cid for cid in world.list_city_ids() if cid != port_a)
    city_b = world.get_city(port_b)
    wh_b = city_b.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, port_b, "player_g30a")
    )
    # 停在末站（index=1, port_b），arrived_tick=10
    fleet._current_port_id = port_b  # noqa: SLF001
    fleet._status = FleetStatus.DOCKED  # noqa: SLF001
    fleet._arrived_tick = 10  # noqa: SLF001

    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id=port_a, actions=()),
            AutoRouteStop(port_id=port_b, actions=()),
        ),
        sea_chart=world.sea_chart,
        auto_pause_on_empty_loops=True,
        empty_loop_pause_threshold=1,
    )
    route.advance_to_next_stop()  # index -> 1 (port_b, 末站)
    assert route.current_target_port_id == port_b

    # 第一次抵達末站滿停泊時間，觸發空跑暫停
    _, next_port = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=city_b.market,
        player_warehouse=wh_b,
        ledger=world.ledger,
        round_index=1,
        current_tick=20,
        port_min_stay_ticks=2,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert next_port is None
    assert route.enabled is False
    assert route.last_pause_reason == PAUSE_REASON_EMPTY_LOOPS
    assert route.consecutive_empty_loops == 1
    assert route.last_loop_checked_arrived_tick == 10

    # 恢復後下一 tick 不應立刻再次空跑暫停，應推進並離港前往首站 port_a
    route.resume()
    assert route.enabled is True
    assert route.consecutive_empty_loops == 0
    assert route.last_pause_reason == ""

    _, next_port_after_resume = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route,
        market=city_b.market,
        player_warehouse=wh_b,
        ledger=world.ledger,
        round_index=1,
        current_tick=21,
        port_min_stay_ticks=2,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert route.enabled is True
    assert route.consecutive_empty_loops == 0
    assert route.last_pause_reason == ""
    assert next_port_after_resume == port_a
    assert route.current_stop_index == 0

    # 驗證舊存檔相容：即使 last_loop_checked_arrived_tick 尚未寫入，只要空跑暫停且兩 tick 一致，resume 後同樣不死鎖
    legacy_route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(port_id=port_a, actions=()),
            AutoRouteStop(port_id=port_b, actions=()),
        ),
        sea_chart=world.sea_chart,
        auto_pause_on_empty_loops=True,
        empty_loop_pause_threshold=1,
    )
    legacy_route.advance_to_next_stop()
    legacy_route.mark_sell_executed_for_arrival(10)
    legacy_route.mark_buy_executed_for_arrival(10)
    legacy_route.pause_with_alert(PAUSE_REASON_EMPTY_LOOPS, port_b, 20, 1)
    legacy_route._consecutive_empty_loops = 1  # noqa: SLF001
    assert legacy_route.last_loop_checked_arrived_tick is None
    legacy_route.resume()
    assert legacy_route.last_loop_checked_arrived_tick == 10
    _, next_port_legacy = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=legacy_route,
        market=city_b.market,
        player_warehouse=wh_b,
        ledger=world.ledger,
        round_index=1,
        current_tick=22,
        port_min_stay_ticks=2,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
    )
    assert legacy_route.enabled is True
    assert next_port_legacy == port_a
    assert wh is not None


def test_fix2_non_target_port_refills_crew_and_alerts_when_stuck() -> None:
    built, world, _, spec, fleet, wh = _build_real_world("ningbo")
    assert world.tavern_manager is not None
    port_a = "ningbo"
    port_b = next(cid for cid in world.list_city_ids() if cid != port_a)
    city_a = world.get_city(port_a)
    ship_0 = fleet.ships[0]

    # 航線目標站設為 port_b，但船隊停在非目標站 port_a
    def _make_route(refill_mode: str) -> PlayerAutoRoute:
        r = PlayerAutoRoute(
            stops=(
                AutoRouteStop(port_id=port_a, actions=()),
                AutoRouteStop(port_id=port_b, actions=()),
            ),
            sea_chart=world.sea_chart,
            crew_refill_mode=refill_mode,
        )
        r.advance_to_next_stop()  # current_target_port_id -> port_b
        assert r.current_target_port_id == port_b
        return r

    # 情況 A：非目標站缺員，酒館有足夠水手 -> 自動補員並順利出港
    fleet.replace_ships((ship_0.with_crew_count(0),))
    pool = world.tavern_manager.get_pool(port_a)
    assert pool is not None
    pool.available = spec.max_crew
    route_ok = _make_route(CREW_REFILL_MIN)
    _, next_port_ok = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route_ok,
        market=city_a.market,
        player_warehouse=wh,
        ledger=world.ledger,
        round_index=1,
        current_tick=10,
        port_min_stay_ticks=2,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
        tavern_manager=world.tavern_manager,
    )
    assert fleet.total_crew == spec.min_crew
    assert fleet.has_min_crew_to_depart is True
    assert route_ok.enabled is True
    assert next_port_ok == port_b

    # 情況 B：非目標站缺員，且酒館無人可募 -> 觸發 PAUSE_REASON_STUCK_CREW 並拒絕靜默出港
    fleet.replace_ships((ship_0.with_crew_count(0),))
    pool.available = 0
    route_stuck = _make_route(CREW_REFILL_MAX)
    _, next_port_stuck = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route_stuck,
        market=city_a.market,
        player_warehouse=wh,
        ledger=world.ledger,
        round_index=2,
        current_tick=20,
        port_min_stay_ticks=2,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
        tavern_manager=world.tavern_manager,
    )
    assert next_port_stuck is None
    assert route_stuck.enabled is False
    assert route_stuck.last_pause_reason == PAUSE_REASON_STUCK_CREW
    assert len(route_stuck.pause_alerts) == 1
    assert route_stuck.pause_alerts[0]["port_id"] == port_a

    # 情況 C：船員已達最低門檻時，維持既有行為（不額外在非目標站超額募員）
    fleet.replace_ships((ship_0.with_crew_count(spec.min_crew),))
    pool.available = spec.max_crew
    route_pass = _make_route(CREW_REFILL_MAX)
    _, next_port_pass = execute_player_auto_route_at_port(
        fleet=fleet,
        auto_route=route_pass,
        market=city_a.market,
        player_warehouse=wh,
        ledger=world.ledger,
        round_index=3,
        current_tick=30,
        port_min_stay_ticks=2,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=world,
        tavern_manager=world.tavern_manager,
    )
    assert fleet.total_crew == spec.min_crew
    assert next_port_pass == port_b
    assert route_pass.enabled is True


class _FakeProject:
    def __init__(
        self,
        owner: AccountId,
        status: ConstructionStatus,
        shortfalls_raw: dict[str, int],
    ) -> None:
        self.owner_account = owner
        self.status = status
        self._shortfalls_raw = dict(shortfalls_raw)

    def shortfall_of(self, good_id: str, qty_scale: int) -> Quantity:
        return Quantity(raw=self._shortfalls_raw.get(good_id, 0), scale=qty_scale)


class _FakeOrder:
    def __init__(
        self,
        port_id: str,
        buyer: AccountId,
        status: ShipbuildingStatus,
        remaining_raw: dict[str, int],
    ) -> None:
        self.port_id = port_id
        self.buyer_account = buyer
        self.status = status
        self._remaining_raw = dict(remaining_raw)

    def remaining_material_raw(self, good_id: str) -> int:
        return self._remaining_raw.get(good_id, 0)


class _WorldProxy:
    def __init__(
        self,
        base_world,
        projects_by_port: dict[str, list[_FakeProject]],
        orders: list[_FakeOrder] | None = None,
    ) -> None:
        self._base = base_world
        self._projects_by_port = projects_by_port
        self._orders = list(orders or ())

    def __getattr__(self, name: str):
        return getattr(self._base, name)

    def get_city(self, city_id: str):
        real_city = self._base.get_city(city_id)
        projs = self._projects_by_port.get(city_id, [])
        cm = SimpleNamespace(active_projects=lambda: tuple(projs))
        return SimpleNamespace(
            market=real_city.market,
            warehouse_registry=real_city.warehouse_registry,
            workshops=real_city.workshops,
            construction_manager=cm,
        )

    def list_shipbuilding_orders(
        self,
        *,
        port_id: str | None = None,
        buyer_account: AccountId | None = None,
        status: ShipbuildingStatus | None = None,
    ):
        out = []
        for o in self._orders:
            if port_id is not None and o.port_id != port_id:
                continue
            if buyer_account is not None and o.buyer_account != buyer_account:
                continue
            if status is not None and o.status != status:
                continue
            out.append(o)
        return tuple(out)


def test_fix3_auto_unload_and_upstream_buy_include_own_construction_shortfall() -> None:
    built, world, player_acct, _, fleet, wh_a = _build_real_world("ningbo")
    qs = world.config.qty_scale
    port_a = "ningbo"
    port_b = next(cid for cid in world.list_city_ids() if cid != port_a)
    city_a = world.get_city(port_a)
    city_b = world.get_city(port_b)
    wh_b = city_b.warehouse_registry.create_warehouse(
        WarehouseId(WarehouseOwnerType.PLAYER, port_b, "player_g30a")
    )
    # 預先在 port_b 商棧放 15 件磚
    wh_b.deposit(
        "bricks",
        Quantity.from_whole(15, qs),
        Money.from_whole(10, world.ledger.money_scale),
    )
    other_acct = AccountId(AccountType.CITY, port_b)

    proxy = _WorldProxy(
        world,
        projects_by_port={
            port_b: [
                # 自家在建集料住宅缺 40 件磚（扣除商棧現存 15 件 -> 實際缺口 25 件）
                _FakeProject(
                    player_acct,
                    ConstructionStatus.GATHERING_MATERIALS,
                    {"bricks": 40 * qs},
                ),
                # 他人（城市公家）在建工程缺 200 件磚，絕不可計入
                _FakeProject(
                    other_acct,
                    ConstructionStatus.GATHERING_MATERIALS,
                    {"bricks": 200 * qs},
                ),
                # 自家已進入施工階段（非集料階段），絕不可計入
                _FakeProject(
                    player_acct,
                    ConstructionStatus.BUILDING,
                    {"bricks": 100 * qs},
                ),
            ]
        },
        orders=[
            # 自家造船單集料中額外缺 10 件磚（目標 40 + 10 = 50，扣商棧 15 -> 缺口 35 件）
            _FakeOrder(
                port_b,
                player_acct,
                ShipbuildingStatus.GATHERING_MATERIALS,
                {"bricks": 10 * qs},
            ),
            # 他人造船單缺 80 件磚，絕不可計入
            _FakeOrder(
                port_b,
                AccountId(AccountType.TRADER, "npc_trader"),
                ShipbuildingStatus.GATHERING_MATERIALS,
                {"bricks": 80 * qs},
            ),
        ],
    )

    # 雙重重複 UNLOAD_TO_WAREHOUSE(AUTO, bricks) 也應去重，絕不可雙倍配額
    route = PlayerAutoRoute(
        stops=(
            AutoRouteStop(
                port_id=port_a,
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.BUY_FROM_MARKET,
                        good_id="bricks",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
            AutoRouteStop(
                port_id=port_b,
                actions=(
                    AutoRouteAction(
                        action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                        good_id="bricks",
                        mode=ACTION_MODE_AUTO,
                    ),
                    AutoRouteAction(
                        action_type=AutoRouteActionType.UNLOAD_TO_WAREHOUSE,
                        good_id="bricks",
                        mode=ACTION_MODE_AUTO,
                    ),
                ),
            ),
        ),
        sea_chart=world.sea_chart,
    )

    # 上游 port_a 買入計劃應見到 50 - 15 = 35 件缺口（且為最高優先級 tier 0）
    plan_a = compute_auto_route_stop_plan(
        fleet=fleet,
        auto_route=route,
        stop_index=0,
        market=city_a.market,
        player_warehouse=wh_a,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=proxy,
    )
    buy_act = plan_a["action_plans"][0]  # type: ignore[index]
    assert buy_act["priority_tier"] == 0
    assert "35 件" in str(buy_act["reason_zh"])

    # 下游 port_b 卸入商棧計劃目標應為 50 件，扣除現存 15 件 -> 預估卸 35 件（受船上持貨上限約束）
    fleet.cargo_hold.deposit_with_total_cost(
        "bricks",
        Quantity.from_whole(60, qs),
        Money.from_whole(600, world.ledger.money_scale),
    )
    plan_b = compute_auto_route_stop_plan(
        fleet=fleet,
        auto_route=route,
        stop_index=1,
        market=city_b.market,
        player_warehouse=wh_b,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=proxy,
    )
    unload_act = plan_b["action_plans"][0]  # type: ignore[index]
    assert unload_act["target_stock_raw"] == 50 * qs
    assert unload_act["est_qty_raw"] == 35 * qs
    assert "在建工地／造船缺料" in str(unload_act["reason_zh"])

    # 驗證只有自家工地（移除造船單）：目標 = 40，扣商棧 15 -> 卸 25 件
    proxy_no_ship = _WorldProxy(
        world,
        projects_by_port={
            port_b: [
                _FakeProject(
                    player_acct,
                    ConstructionStatus.GATHERING_MATERIALS,
                    {"bricks": 40 * qs},
                ),
                _FakeProject(
                    other_acct,
                    ConstructionStatus.GATHERING_MATERIALS,
                    {"bricks": 200 * qs},
                ),
            ]
        },
        orders=[],
    )
    plan_b2 = compute_auto_route_stop_plan(
        fleet=fleet,
        auto_route=route,
        stop_index=1,
        market=city_b.market,
        player_warehouse=wh_b,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=proxy_no_ship,
    )
    unload_act2 = plan_b2["action_plans"][0]  # type: ignore[index]
    assert unload_act2["target_stock_raw"] == 40 * qs
    assert unload_act2["est_qty_raw"] == 25 * qs

    # 驗證純工地 + 無其他工地時，若他人有工地，不會誤算他人缺口（回落預設轉運目標）
    proxy_other_only = _WorldProxy(
        world,
        projects_by_port={
            port_b: [
                _FakeProject(
                    other_acct,
                    ConstructionStatus.GATHERING_MATERIALS,
                    {"bricks": 200 * qs},
                ),
            ]
        },
        orders=[],
    )
    plan_b3 = compute_auto_route_stop_plan(
        fleet=fleet,
        auto_route=route,
        stop_index=1,
        market=city_b.market,
        player_warehouse=wh_b,
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_good_cargo_space=world.config.default_good_cargo_space,
        world_ref=proxy_other_only,
    )
    unload_act3 = plan_b3["action_plans"][0]  # type: ignore[index]
    assert unload_act3["target_stock_raw"] == int(world.auto_route_rules["transit_warehouse_default_target_qty"]) * qs
    assert "轉運商棧水位" in str(unload_act3["reason_zh"])
    assert Fraction(1, 1) > 0
