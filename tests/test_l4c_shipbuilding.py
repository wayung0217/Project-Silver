"""L4C（船塢吃實體建材動態造船、未啟用軍械外包過渡、三級船廠與純屬性三段派班）完整單元與整合測試。

嚴格遵守 `AGENTS.md` 與 `docs/design/economy_v14.md §11.J` 規範：
- 嚴禁寫死任何船型 ID、城市 ID、貨物 ID 或配方 ID，全程由 `bundle` 與 `built` 動態推導。
- 完整覆蓋水深／地域／三級船廠、軍械上船台外包、同 tick 無損退單／買料後雙邊 0 誤差退單、
  五段積分本城直購與城建優先序、完工待領水手守恆／保留損益／全船隊 14 天防孤兒導航、
  市政金庫預留接口、純屬性三段派班、三開關零回歸與 Scorecard 第八組 A/B/C 向下相容。
"""

from __future__ import annotations

import copy
import dataclasses
import math
from collections.abc import Mapping
from dataclasses import asdict
from fractions import Fraction
from pathlib import Path

import pytest

from scripts.acceptance_scorecard import extract_scorecard, format_scorecard_markdown
from scripts.run_l3a_baseline import run_l3a_baseline
from silver_sim.buy_orders import BuyOrderPurpose, effective_buy_order_unit_price
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    Fleet,
    FleetStatus,
    Ship,
    ShipRole,
    ShipTypeSpec,
    fleet_sell_to_market,
)
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.pricing import FiveBandPriceModel
from silver_sim.shipbuilding import (
    ShipbuildingManager,
    ShipbuildingOrder,
    ShipbuildingStatus,
    ShipyardTier,
)
from silver_sim.simulation import SingleCitySimulation
from silver_sim.trader_advisor import (
    FleetProfile,
    MandateRole,
    MerchantArchetype,
    assign_guild_mandates,
    extract_port_supply_demand_profiles,
    score_candidate_loop,
)
from silver_sim.trader_ai import CityMarketIntel, capture_live_city_intel
from silver_sim.world import MultiCityWorld
from silver_sim.world_data import (
    BuiltWorld,
    CityShipyardData,
    WorldDataBundle,
    build_world_from_data,
    load_world_data,
    validate_world_data,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

TEST_SEED = 42
PLAYER_CASH_WHOLE = 500000
SMALL_RESERVE_FACTOR = 5
MIN_CONSTRUCTION_SHORTFALL_WHOLE = 20
EXPANSION_REVIEW_DAY = 60
HIGH_EXPANSION_TRIPS = 12
SURPLUS_REWARD_WHOLE = 120000
SMALL_TIER_SLIPWAYS = 1
SMALL_TIER_MAX_ACTIVE = 2
MEDIUM_TIER_SLIPWAYS = 2
MEDIUM_TIER_MAX_ACTIVE = 3
LARGE_TIER_SLIPWAYS = 3
LARGE_TIER_MAX_ACTIVE = 5
D1_WAIT_DAYS = 14
SMOKE_DAYS_FIVE = 5
SMOKE_DAYS_THREE = 3
SYNTHETIC_SPEED_FAST = Fraction(2, 1)
SYNTHETIC_SPEED_MED = Fraction(1, 1)
SYNTHETIC_SPEED_SLOW = Fraction(4, 5)
SYNTHETIC_CAP_ROAMER = Fraction(100, 1)
SYNTHETIC_CAP_SMALL = Fraction(120, 1)
SYNTHETIC_CAP_MED = Fraction(200, 1)
SYNTHETIC_CAP_LARGE = Fraction(240, 1)
SYNTHETIC_CAP_TRUNK_MED = Fraction(300, 1)
SYNTHETIC_CAP_TRUNK_LARGE = Fraction(500, 1)
MIN_ESCALATION_STEP_WEEKS_BUFFER = 2
SYNTHETIC_DIST_NEAR = Fraction(5, 1)
SYNTHETIC_DETOUR_FACTOR = Fraction(4, 1)


def _load_real_bundle() -> WorldDataBundle:
    bundle = load_world_data(DATA_DIR)
    assert validate_world_data(bundle) == ()
    return bundle


def _wait_until_departable(world: MultiCityWorld, fleet_id: str) -> None:
    fl = world.fleet_registry.get_fleet(fleet_id)
    while world.current_tick < fl.earliest_departure_tick(world.config.port_min_stay_ticks):
        world.advance_tick()


def _advance_days(world: MultiCityWorld, days: int) -> None:
    for _ in range(days * world.config.ticks_per_day):
        world.advance_tick()


def _advance_until_arrived(world: MultiCityWorld, fleet_id: str, max_ticks: int = 400) -> int:
    for _ in range(max_ticks):
        world.advance_tick()
        fl = world.fleet_registry.get_fleet(fleet_id)
        if fl.status is FleetStatus.DOCKED:
            return fl.arrived_tick
    raise AssertionError(f"Fleet {fleet_id!r} failed to arrive within {max_ticks} ticks")


def _order_status(sbm: ShipbuildingManager, order_id: str) -> ShipbuildingStatus:
    return sbm.get_order(order_id).status


def _drain_city_good_surplus_to_player(
    world: MultiCityWorld,
    *,
    port_id: str,
    good_id: str,
    fleet_id: str,
    leave_above_safety_whole: int = 0,
) -> None:
    """用真實市場買入將城市指定貨物庫存降至安全底倉＋指定餘量。"""
    city = world.get_city(port_id)
    q_scale = world.config.qty_scale
    sbm = world.shipbuilding_manager
    safety_days = (
        sbm.config.city_safety_reserve_days
        if sbm is not None
        else Fraction(SMALL_RESERVE_FACTOR, 1)
    )
    daily_cons_frac = city.market.daily_consumption.consumption_of(good_id)
    keep = (
        Quantity.from_fraction_ceil(daily_cons_frac * safety_days, q_scale)
        if safety_days > 0
        else Quantity.zero(q_scale)
    ) + Quantity.from_whole(leave_above_safety_whole, q_scale)
    cur = city.city_warehouse.quantity_of(good_id)
    if cur <= keep:
        return
    to_buy_whole = (cur.raw - keep.raw) // q_scale
    if to_buy_whole <= 0:
        return
    to_buy = Quantity.from_whole(to_buy_whole, q_scale)
    world.player_buy_for_fleet(fleet_id=fleet_id, good_id=good_id, quantity=to_buy)


def _sum_physical_materials(
    bundle: WorldDataBundle,
    *,
    ship_type_id: str,
    count: int,
    qty_scale: int,
    extra: Mapping[str, Quantity] | None = None,
) -> dict[str, Quantity]:
    active_goods = {g.good_id for g in bundle.goods if g.active_in_simulation}
    st = next(s for s in bundle.ship_types if s.ship_type_id == ship_type_id)
    totals: dict[str, Quantity] = {}
    for gid, amt in st.build_materials.items():
        if gid in active_goods and amt > 0:
            totals[gid] = Quantity.from_fraction_ceil(Fraction(amt) * count, qty_scale)
    if extra is not None:
        for gid, qty in extra.items():
            prev = totals.get(gid, Quantity.zero(qty_scale))
            totals[gid] = prev + qty
    return totals


def _prestock_fleet_for_ship_orders(
    world: MultiCityWorld,
    *,
    fleet: Fleet,
    return_port_id: str,
    requirements: Mapping[str, Quantity],
) -> None:
    """用真實航行與市場買賣從他港收集指定建材並返抵 return_port_id，嚴守零憑空造貨。"""
    q_scale = world.config.qty_scale
    needed: dict[str, Quantity] = {
        gid: qty for gid, qty in requirements.items() if qty.raw > 0
    }

    def _still_needed(gid: str) -> Quantity:
        cur = fleet.cargo_hold.quantity_of(gid)
        tgt = needed[gid]
        return tgt - cur if tgt > cur else Quantity.zero(q_scale)

    other_cids = [cid for cid in sorted(world.list_city_ids()) if cid != return_port_id]
    for _pass in range(len(other_cids) + 1):
        remaining_map = {
            gid: _still_needed(gid) for gid in needed if _still_needed(gid).raw > 0
        }
        if not remaining_map:
            break
        cur_port = fleet.current_port_id or return_port_id
        best_cid: str | None = None
        best_score: tuple[int, Fraction] | None = None
        for cid in other_cids:
            c = world.get_city(cid)
            hit_score = 0
            for gid, rem_q in remaining_map.items():
                avail = c.market.max_buyable_quantity(gid)
                if avail.raw > 0:
                    hit_score += min(avail.raw, rem_q.raw)
            if hit_score <= 0:
                continue
            dist = (
                Fraction(0, 1)
                if cid == cur_port
                else world.sea_chart.shortest_route(cur_port, cid).total_distance_cells
            )
            score = (hit_score, -dist)
            if best_score is None or score > best_score:
                best_score = score
                best_cid = cid
        if best_cid is None:
            break
        if fleet.current_port_id != best_cid:
            _wait_until_departable(world, fleet.fleet_id)
            world.player_depart_fleet(fleet_id=fleet.fleet_id, destination_port_id=best_cid)
            _advance_until_arrived(world, fleet.fleet_id)
        src_city = world.get_city(best_cid)
        for gid, rem_q in list(remaining_map.items()):
            avail = src_city.market.max_buyable_quantity(gid)
            buy_q = rem_q if avail >= rem_q else avail
            if buy_q.raw > 0:
                world.player_buy_for_fleet(
                    fleet_id=fleet.fleet_id, good_id=gid, quantity=buy_q
                )
    if fleet.current_port_id != return_port_id:
        _wait_until_departable(world, fleet.fleet_id)
        world.player_depart_fleet(
            fleet_id=fleet.fleet_id, destination_port_id=return_port_id
        )
        _advance_until_arrived(world, fleet.fleet_id)


def _deliver_all_order_buy_orders(
    world: MultiCityWorld,
    *,
    city: SingleCitySimulation,
    fleet: Fleet,
    order: ShipbuildingOrder,
) -> None:
    """透過泛用 PortBuyOrder 以船艙實貨將造船單所有剩餘實體建材交貨入單（嚴守貨物守恆）。"""
    book = city.buy_order_book
    q_scale = world.config.qty_scale
    for gid in list(order.buy_order_ids_by_good.keys()):
        bo_id = order.buy_order_ids_by_good.get(gid)
        if bo_id is None or not book.has_order(bo_id):
            continue
        rem_raw = order.remaining_material_raw(gid)
        if rem_raw <= 0:
            continue
        rem = Quantity(raw=rem_raw, scale=q_scale)
        onboard = fleet.cargo_hold.quantity_of(gid)
        assert onboard >= rem, (
            f"Prestocked fleet {fleet.fleet_id!r} lacks {gid!r}: have={onboard.raw}, need={rem.raw}"
        )
        world.deliver_fleet_to_port_buy_order(
            fleet_id=fleet.fleet_id,
            order_id=bo_id,
            quantity=rem,
        )


def _discover_port_for_ship(
    built: BuiltWorld,
    spec: ShipTypeSpec,
    *,
    prefer_tier: ShipyardTier | None = None,
) -> str:
    sbm = built.world.shipbuilding_manager
    assert sbm is not None
    hlm = built.world.harbor_lighterage_manager
    for cid in sorted(built.world.list_city_ids()):
        depth = hlm.harbor_depth_of(cid) if hlm is not None else HarborDepth.DEEP
        fac = sbm.facility_of(cid)
        if prefer_tier is not None and fac.tier is not prefer_tier:
            continue
        ok, _ = sbm.check_eligibility(cid, spec.ship_type_id, harbor_depth=depth)
        if ok:
            return cid
    raise AssertionError(f"No eligible port found for ship {spec.ship_type_id!r}")


def _buy_trade_ship_with_physical_materials(
    built: BuiltWorld, *, prefer_zero_ordnance: bool = False
) -> ShipTypeSpec:
    active_goods = {g.good_id for g in built.bundle.goods if g.active_in_simulation}
    mats_by_id = {st.ship_type_id: st.build_materials for st in built.bundle.ship_types}
    candidates = [
        sp
        for sp in built.ship_types.values()
        if sp.is_ai_trade_ship
        and sp.buildable
        and any(gid in active_goods for gid in mats_by_id[sp.ship_type_id])
    ]
    if prefer_zero_ordnance:
        for sp in candidates:
            if all(gid in active_goods for gid in mats_by_id[sp.ship_type_id]):
                return sp
    return candidates[0]


def test_l4c_1_depth_region_nonbuildable_tiers_upgrades_and_queue_release() -> None:
    """驗證 1：淺港禁深船／疏浚解鎖、戰船地域與禁建防呆、三級船廠無自動升級與槽位釋放順序。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    sbm = world.shipbuilding_manager
    assert sbm is not None and sbm.enabled
    hlm = world.harbor_lighterage_manager
    assert hlm is not None

    # 1. 開局 10 深港（8 座 medium(3/2) + 2 座邊陲 deep/small: yazhou, makassar）、8 淺港 small(2/1)、large 留白
    deep_ports = [
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.DEEP
    ]
    shallow_ports = [
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.SHALLOW
    ]
    frontier_small_deep_ports = {"yazhou", "makassar"}
    assert len(deep_ports) == 10 and len(shallow_ports) == 8
    for cid in deep_ports:
        snap = world.inspect_shipyard(cid)
        if cid in frontier_small_deep_ports:
            assert snap.tier is ShipyardTier.SMALL
            assert snap.max_active_orders == SMALL_TIER_MAX_ACTIVE
            assert snap.slipways == SMALL_TIER_SLIPWAYS
        else:
            assert snap.tier is ShipyardTier.MEDIUM
            assert snap.max_active_orders == MEDIUM_TIER_MAX_ACTIVE
            assert snap.slipways == MEDIUM_TIER_SLIPWAYS
    for cid in shallow_ports:
        snap = world.inspect_shipyard(cid)
        assert snap.tier is ShipyardTier.SMALL
        assert snap.max_active_orders == SMALL_TIER_MAX_ACTIVE
        assert snap.slipways == SMALL_TIER_SLIPWAYS

    player = AccountId(AccountType.PLAYER, "shipyard_inspector")
    world.ledger.register_account(
        player, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )

    deep_trade = next(
        sp for sp in built.ship_types.values() if sp.is_ai_trade_ship and sp.is_deep_draft
    )
    non_buildable = next(sp for sp in built.ship_types.values() if not sp.buildable)
    buildable_warship = next(
        sp
        for sp in built.ship_types.values()
        if sp.ship_role is ShipRole.WARSHIP and sp.buildable
    )
    shallow_trade = _buy_trade_ship_with_physical_materials(
        built, prefer_zero_ordnance=True
    )
    if shallow_trade.is_deep_draft:
        shallow_trade = next(
            sp
            for sp in built.ship_types.values()
            if sp.is_ai_trade_ship and not sp.is_deep_draft and sp.buildable
        )

    test_shallow_port = shallow_ports[0]
    q_non = world.quote_shipbuilding_order(test_shallow_port, non_buildable.ship_type_id)
    assert not q_non.eligible
    with pytest.raises(ValueError):
        world.player_order_ship(
            player_account=player,
            port_id=test_shallow_port,
            ship_type_id=non_buildable.ship_type_id,
        )

    q_deep_shallow = world.quote_shipbuilding_order(
        test_shallow_port, deep_trade.ship_type_id
    )
    assert not q_deep_shallow.eligible
    with pytest.raises(ValueError):
        world.player_order_ship(
            player_account=player,
            port_id=test_shallow_port,
            ship_type_id=deep_trade.ship_type_id,
        )

    # 運行期疏浚升級為深水港後解鎖深水船；升級船廠至 large 解鎖 5/3
    assert world.upgrade_harbor_to_deep(test_shallow_port)
    assert world.inspect_shipyard(test_shallow_port).harbor_depth is HarborDepth.DEEP
    assert world.quote_shipbuilding_order(test_shallow_port, deep_trade.ship_type_id).eligible
    assert world.upgrade_shipyard_tier(test_shallow_port, ShipyardTier.LARGE) is ShipyardTier.LARGE
    large_snap = world.inspect_shipyard(test_shallow_port)
    assert large_snap.max_active_orders == LARGE_TIER_MAX_ACTIVE
    assert large_snap.slipways == LARGE_TIER_SLIPWAYS

    # 戰船依 origin_region 與 enforce_warship_origin_region=True 檢核地域；商船預設跨區可造
    war_match_port: str | None = None
    war_mismatch_port: str | None = None
    all_port_ids = [c.city_id for c in bundle.world_map.cities]
    for cid in all_port_ids:
        fac = sbm.facility_of(cid)
        depth_ok = (
            not buildable_warship.is_deep_draft
            or hlm.harbor_depth_of(cid) is HarborDepth.DEEP
        )
        if not depth_ok:
            continue
        if buildable_warship.origin_region in fac.shipyard_regions:
            war_match_port = cid
        else:
            war_mismatch_port = cid
    if war_match_port is not None:
        assert world.quote_shipbuilding_order(
            war_match_port, buildable_warship.ship_type_id
        ).eligible
    if war_mismatch_port is not None and sbm.config.enforce_warship_origin_region:
        assert not world.quote_shipbuilding_order(
            war_mismatch_port, buildable_warship.ship_type_id
        ).eligible
    other_region_trade_port = next(
        cid
        for cid in deep_ports
        if deep_trade.origin_region not in sbm.facility_of(cid).shipyard_regions
    )
    assert world.quote_shipbuilding_order(
        other_region_trade_port, deep_trade.ship_type_id
    ).eligible

    # 驗證實盤執行兩週 D1 週檢期間，城市 AI 絕不自動升級船廠或自動疏浚水深
    initial_tiers = {cid: world.inspect_shipyard(cid).tier for cid in world.list_city_ids()}
    initial_depths = {
        cid: world.inspect_shipyard(cid).harbor_depth for cid in world.list_city_ids()
    }
    _advance_days(world, D1_WAIT_DAYS)
    for cid in world.list_city_ids():
        assert world.inspect_shipyard(cid).tier is initial_tiers[cid]
        assert world.inspect_shipyard(cid).harbor_depth is initial_depths[cid]

    # 驗證 small 港 (2 接單 / 1 船台) 籌料與船台排隊分離，及 READY_FOR_PICKUP 立即釋放雙額度
    built_q = build_world_from_data(bundle, seed_override=TEST_SEED)
    w_q = built_q.world
    w_q.set_trader_ai_handler(None)
    sbm_q = w_q.shipbuilding_manager
    assert sbm_q is not None
    p_acct = AccountId(AccountType.PLAYER, "queue_buyer")
    w_q.ledger.register_account(
        p_acct, Money.from_whole(PLAYER_CASH_WHOLE, w_q.config.money_scale)
    )
    helper_owner = AccountId(AccountType.PLAYER, "deliverer_ext")
    w_q.ledger.register_account(
        helper_owner, Money.from_whole(PLAYER_CASH_WHOLE, w_q.config.money_scale)
    )
    small_port = next(
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.SHALLOW
    )
    giant_cargo = max(built_q.ship_types.values(), key=lambda s: s.cargo_capacity)
    drain_fl = w_q.fleet_registry.create_fleet(
        "queue_drain_fleet",
        owner_account=p_acct,
        port_id=small_port,
        ships=tuple(Ship(f"q_drain_{i}", giant_cargo) for i in range(6)),
        sea_chart=w_q.sea_chart,
        arrived_tick=0,
    )
    helper_fl = w_q.fleet_registry.create_fleet(
        "queue_deliverer",
        owner_account=helper_owner,
        port_id=small_port,
        ships=tuple(Ship(f"q_del_{i}", giant_cargo) for i in range(4)),
        sea_chart=w_q.sea_chart,
        arrived_tick=0,
    )
    if built_q.accounting_engine is not None:
        built_q.accounting_engine.capture_initial_baselines(w_q)

    _prestock_fleet_for_ship_orders(
        w_q,
        fleet=helper_fl,
        return_port_id=small_port,
        requirements=_sum_physical_materials(
            bundle,
            ship_type_id=shallow_trade.ship_type_id,
            count=2,
            qty_scale=w_q.config.qty_scale,
        ),
    )

    mats_by_ship = {st.ship_type_id: st.build_materials for st in bundle.ship_types}
    active_goods = {g.good_id for g in bundle.goods if g.active_in_simulation}
    phys_gids = [
        gid for gid in mats_by_ship[shallow_trade.ship_type_id] if gid in active_goods
    ]
    assert phys_gids
    _drain_city_good_surplus_to_player(
        w_q,
        port_id=small_port,
        good_id=phys_gids[0],
        fleet_id=drain_fl.fleet_id,
        leave_above_safety_whole=0,
    )

    ord1 = w_q.player_order_ship(
        player_account=p_acct, port_id=small_port, ship_type_id=shallow_trade.ship_type_id
    )
    ord2 = w_q.player_order_ship(
        player_account=p_acct, port_id=small_port, ship_type_id=shallow_trade.ship_type_id
    )
    assert w_q.inspect_shipyard(small_port).free_order_slots == 0
    with pytest.raises(ValueError):
        w_q.player_order_ship(
            player_account=p_acct,
            port_id=small_port,
            ship_type_id=shallow_trade.ship_type_id,
        )
    assert sbm_q.telemetry.slot_full_rejections_by_port[small_port] >= 1

    _advance_days(w_q, 1)
    assert _order_status(sbm_q, ord1.order_id) is ShipbuildingStatus.GATHERING_MATERIALS
    assert _order_status(sbm_q, ord2.order_id) is ShipbuildingStatus.GATHERING_MATERIALS

    city_q = w_q.get_city(small_port)
    _deliver_all_order_buy_orders(w_q, city=city_q, fleet=helper_fl, order=ord1)
    assert _order_status(sbm_q, ord1.order_id) is ShipbuildingStatus.BUILDING

    _deliver_all_order_buy_orders(w_q, city=city_q, fleet=helper_fl, order=ord2)
    assert _order_status(sbm_q, ord2.order_id) is ShipbuildingStatus.WAITING_SLIPWAY

    # 推進工期至 ord1 完工進入 READY_FOR_PICKUP -> 立即釋放船台與接單槽位，ord2 自動上船台且可下第 3 單
    _advance_days(w_q, ord1.total_build_days)
    assert _order_status(sbm_q, ord1.order_id) is ShipbuildingStatus.READY_FOR_PICKUP
    assert _order_status(sbm_q, ord2.order_id) is ShipbuildingStatus.BUILDING
    snap_after = w_q.inspect_shipyard(small_port)
    assert snap_after.ready_for_pickup_count == 1
    assert snap_after.building_count == 1
    assert snap_after.free_order_slots == 1
    ord3 = w_q.player_order_ship(
        player_account=p_acct, port_id=small_port, ship_type_id=shallow_trade.ship_type_id
    )
    assert _order_status(sbm_q, ord3.order_id) is ShipbuildingStatus.PENDING


def test_l4c_2_ordnance_transition_zero_surcharge_and_on_slipway_payment() -> None:
    """驗證 2：未啟用軍械不向買方加價，待單據齊料上船台 BUILDING 瞬間才由 DOCKYARD 外包付費給火星池（以合成未啟用軍械束驗證過渡分支）。"""
    import dataclasses

    raw_bundle = _load_real_bundle()
    inactive_ord = {"weapons", "cannons"}
    new_goods = tuple(
        dataclasses.replace(g, active_in_simulation=False) if g.good_id in inactive_ord else g
        for g in raw_bundle.goods
    )
    recipes_by_id = {r.recipe_id: r for r in raw_bundle.recipes}
    new_cities = tuple(
        dataclasses.replace(
            c,
            specialty_goods=tuple(g for g in c.specialty_goods if g not in inactive_ord),
            workshops=tuple(
                ws for ws in c.workshops if recipes_by_id[ws.recipe_id].output_good_id not in inactive_ord
            ),
            initial_stocks={
                g: q for g, q in c.initial_stocks.items() if g not in inactive_ord
            },
        )
        for c in raw_bundle.world_map.cities
    )
    bundle = dataclasses.replace(
        raw_bundle,
        goods=new_goods,
        world_map=dataclasses.replace(raw_bundle.world_map, cities=new_cities),
    )
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    world.set_trader_ai_handler(None)
    sbm = world.shipbuilding_manager
    assert sbm is not None
    assert built.accounting_engine is not None

    active_goods = {g.good_id for g in bundle.goods if g.active_in_simulation}
    mats_by_ship = {st.ship_type_id: st.build_materials for st in bundle.ship_types}
    ordnance_candidates = [
        sp
        for sp in built.ship_types.values()
        if sp.is_ai_trade_ship
        and sp.buildable
        and any(gid not in active_goods for gid in mats_by_ship[sp.ship_type_id])
    ]
    ordnance_ship = min(
        ordnance_candidates,
        key=lambda sp: sum(mats_by_ship[sp.ship_type_id].values()),
    )
    port_id = _discover_port_for_ship(built, ordnance_ship)
    port_fac = sbm.facility_of(port_id)
    max_slipways = port_fac.slipways(sbm.config)

    player = AccountId(AccountType.PLAYER, "ordnance_buyer")
    world.ledger.register_account(
        player, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )
    ext_owner = AccountId(AccountType.PLAYER, "ord_ext_supplier")
    world.ledger.register_account(
        ext_owner, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )
    giant_cargo = max(built.ship_types.values(), key=lambda s: s.cargo_capacity)
    drain_fl = world.fleet_registry.create_fleet(
        "ord_drain_fl",
        owner_account=player,
        port_id=port_id,
        ships=tuple(Ship(f"ord_d_{i}", giant_cargo) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    ext_fl = world.fleet_registry.create_fleet(
        "ord_ext_fl",
        owner_account=ext_owner,
        port_id=port_id,
        ships=tuple(Ship(f"ord_e_{i}", giant_cargo) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    built.accounting_engine.capture_initial_baselines(world)

    quote = world.quote_shipbuilding_order(port_id, ordnance_ship.ship_type_id)
    expected_prepaid = Money.from_fraction(
        ordnance_ship.effective_reference_price * port_fac.price_multiplier,
        world.config.money_scale,
        rounding=MoneyRounding.CITY_RECEIVES,
    )
    assert quote.prepaid_price == expected_prepaid
    assert quote.estimated_ordnance_outsource_cost.raw > 0
    assert len(quote.unactivated_materials) >= 1

    _prestock_fleet_for_ship_orders(
        world,
        fleet=ext_fl,
        return_port_id=port_id,
        requirements=_sum_physical_materials(
            bundle,
            ship_type_id=ordnance_ship.ship_type_id,
            count=max_slipways + 1,
            qty_scale=world.config.qty_scale,
        ),
    )

    phys_gid = quote.physical_materials[0][0]
    _drain_city_good_surplus_to_player(
        world,
        port_id=port_id,
        good_id=phys_gid,
        fleet_id=drain_fl.fleet_id,
        leave_above_safety_whole=0,
    )

    mars_before = world.ledger.balance_of(MARS_POOL_ACCOUNT).raw
    ordnance_entries_before = sum(
        1
        for e in world.ledger.entries
        if e.category is MoneyFlowCategory.SHIP_PURCHASE
        and e.memo.startswith("shipbuilding_ordnance:")
    )

    blocker_orders = [
        world.player_order_ship(
            player_account=player,
            port_id=port_id,
            ship_type_id=ordnance_ship.ship_type_id,
        )
        for _ in range(max_slipways)
    ]
    target_order = world.player_order_ship(
        player_account=player,
        port_id=port_id,
        ship_type_id=ordnance_ship.ship_type_id,
    )
    assert _order_status(sbm, target_order.order_id) is ShipbuildingStatus.PENDING
    assert target_order.ordnance_outsourcing_cost_raw == 0

    _advance_days(world, 1)
    assert _order_status(sbm, target_order.order_id) is ShipbuildingStatus.GATHERING_MATERIALS
    assert target_order.ordnance_outsourcing_cost_raw == 0
    assert (
        sum(
            1
            for e in world.ledger.entries
            if e.category is MoneyFlowCategory.SHIP_PURCHASE
            and e.memo == f"shipbuilding_ordnance:{target_order.order_id}"
        )
        == 0
    )

    city = world.get_city(port_id)
    for order_obj in (*blocker_orders, target_order):
        _deliver_all_order_buy_orders(world, city=city, fleet=ext_fl, order=order_obj)

    for b in blocker_orders:
        assert _order_status(sbm, b.order_id) is ShipbuildingStatus.BUILDING
    assert _order_status(sbm, target_order.order_id) is ShipbuildingStatus.WAITING_SLIPWAY
    assert target_order.ordnance_outsourcing_cost_raw == 0
    assert (
        sum(
            1
            for e in world.ledger.entries
            if e.category is MoneyFlowCategory.SHIP_PURCHASE
            and e.memo == f"shipbuilding_ordnance:{target_order.order_id}"
        )
        == 0
    )

    _advance_days(world, target_order.total_build_days)
    assert _order_status(sbm, target_order.order_id) is ShipbuildingStatus.BUILDING
    assert (
        target_order.ordnance_outsourcing_cost_raw
        == quote.estimated_ordnance_outsource_cost.raw
    )
    ordnance_entries = [
        e
        for e in world.ledger.entries
        if e.category is MoneyFlowCategory.SHIP_PURCHASE
        and e.memo == f"shipbuilding_ordnance:{target_order.order_id}"
    ]
    assert len(ordnance_entries) == 1
    assert ordnance_entries[0].from_account == port_fac.owner_account
    assert ordnance_entries[0].to_account == MARS_POOL_ACCOUNT
    assert ordnance_entries[0].nature is ExpenseNature.PASSIVE
    assert ordnance_entries[0].amount.raw == quote.estimated_ordnance_outsource_cost.raw

    dock_bucket = built.accounting_engine.account_bucket_of(port_fac.owner_account)
    assert dock_bucket.cogs_raw >= target_order.ordnance_outsourcing_cost_raw
    assert (
        sum(
            1
            for e in world.ledger.entries
            if e.category is MoneyFlowCategory.SHIP_PURCHASE
            and e.memo.startswith("shipbuilding_ordnance:")
        )
        == ordnance_entries_before + len(blocker_orders) + 1
    )
    assert world.ledger.balance_of(MARS_POOL_ACCOUNT).raw != mars_before
    assert world.ledger.verify_conservation().imbalance.raw == 0
    assert built.accounting_engine.verify_cash_reconciliation(world).max_abs_diff_raw == 0


def test_l4c_3_same_tick_lossless_cancel_and_post_buy_partial_cancel_accounting() -> None:
    """驗證 3：同 tick 無損全退、買料後退單雙邊會計（CapEx 沖回＋業外沉沒報廢）0 誤差，與開工禁退。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    world.set_trader_ai_handler(None)
    ae = built.accounting_engine
    sbm = world.shipbuilding_manager
    assert ae is not None and sbm is not None

    ship_spec = _buy_trade_ship_with_physical_materials(built, prefer_zero_ordnance=True)
    port_id = _discover_port_for_ship(built, ship_spec, prefer_tier=ShipyardTier.SMALL)
    fac = sbm.facility_of(port_id)
    player = AccountId(AccountType.PLAYER, "cancel_player")
    world.ledger.register_account(
        player, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )
    player_fleet = world.fleet_registry.create_fleet(
        "player_cancel_fl",
        owner_account=player,
        port_id=port_id,
        ships=(Ship("p_cancel_ship", ship_spec),),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    giant_cargo = max(built.ship_types.values(), key=lambda s: s.cargo_capacity)
    drain_fl = world.fleet_registry.create_fleet(
        "cancel_drain_fl",
        owner_account=AccountId(AccountType.PLAYER, "drain_other"),
        port_id=port_id,
        ships=tuple(Ship(f"c_dr_{i}", giant_cargo) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    ext_fl = world.fleet_registry.create_fleet(
        "cancel_ext_fl",
        owner_account=AccountId(AccountType.PLAYER, "cancel_ext_supp"),
        port_id=port_id,
        ships=tuple(Ship(f"c_ex_{i}", giant_cargo) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    for extra_acct in (drain_fl.owner_account, ext_fl.owner_account):
        world.ledger.register_account(
            extra_acct, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
        )
    ae.capture_initial_baselines(world)

    # A. 同 tick 暫停手滑退單（PENDING 尚未進 advance_tick）：100% 全額無損退款
    cash_start = world.ledger.balance_of(player).raw
    ord_same = world.player_order_ship(
        player_account=player,
        port_id=port_id,
        ship_type_id=ship_spec.ship_type_id,
        target_fleet_id=player_fleet.fleet_id,
    )
    assert _order_status(sbm, ord_same.order_id) is ShipbuildingStatus.PENDING
    assert ae.account_bucket_of(player).capex_ship_purchase_raw == ord_same.prepaid_price_raw
    receipt_same = world.player_cancel_shipbuilding_order(
        player_account=player, order_id=ord_same.order_id
    )
    assert receipt_same.spent_material_cost.raw == 0
    assert receipt_same.refund_amount.raw == ord_same.prepaid_price_raw
    assert receipt_same.sunk_loss_amount.raw == 0
    assert _order_status(sbm, ord_same.order_id) is ShipbuildingStatus.CANCELLED
    assert world.ledger.balance_of(player).raw == cash_start
    assert ae.account_bucket_of(player).capex_ship_purchase_raw == 0
    assert ae.account_bucket_of(player).non_operating_expense_raw == 0
    assert ae.fleet_bucket_of(player_fleet.fleet_id).capex_ship_purchase_raw == 0
    assert ae.account_bucket_of(fac.owner_account).shipbuilding_income_raw == 0
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0

    # B. 買部分料後於 GATHERING_MATERIALS 退單：已買料留入 shipbuilding_consumed，未買與工錢全退且雙邊 0 誤差
    quote = world.quote_shipbuilding_order(port_id, ship_spec.ship_type_id)
    assert len(quote.physical_materials) >= 2
    city = world.get_city(port_id)
    extra_topup = {
        gid: Quantity.from_whole(MIN_CONSTRUCTION_SHORTFALL_WHOLE, world.config.qty_scale)
        for gid, _ in quote.physical_materials
    }
    _prestock_fleet_for_ship_orders(
        world,
        fleet=ext_fl,
        return_port_id=port_id,
        requirements=_sum_physical_materials(
            bundle,
            ship_type_id=ship_spec.ship_type_id,
            count=2,
            qty_scale=world.config.qty_scale,
            extra=extra_topup,
        ),
    )
    surplus_gid = next(
        (
            gid
            for gid, _ in quote.physical_materials
            if not city.has_gathering_city_construction_for_good(gid)
        ),
        quote.physical_materials[0][0],
    )
    shortage_gid = next(
        gid for gid, _ in quote.physical_materials if gid != surplus_gid
    )
    _drain_city_good_surplus_to_player(
        world,
        port_id=port_id,
        good_id=shortage_gid,
        fleet_id=drain_fl.fleet_id,
        leave_above_safety_whole=0,
    )
    safety_qty = Quantity.from_fraction_ceil(
        city.market.daily_consumption.consumption_of(surplus_gid)
        * sbm.config.city_safety_reserve_days,
        world.config.qty_scale,
    )
    extra_qty = Quantity.from_whole(2, world.config.qty_scale)
    need_stock = safety_qty + extra_qty
    if city.city_warehouse.quantity_of(surplus_gid) < need_stock:
        deficit = need_stock - city.city_warehouse.quantity_of(surplus_gid)
        world.player_sell_from_fleet(
            fleet_id=ext_fl.fleet_id,
            good_id=surplus_gid,
            quantity=deficit,
        )

    cash_before_b = world.ledger.balance_of(player).raw
    wages_before_b = ae.account_bucket_of(player).crew_wages_raw
    ord_part = world.player_order_ship(
        player_account=player,
        port_id=port_id,
        ship_type_id=ship_spec.ship_type_id,
        target_fleet_id=player_fleet.fleet_id,
    )
    _advance_days(world, 1)
    assert _order_status(sbm, ord_part.order_id) is ShipbuildingStatus.GATHERING_MATERIALS
    c_raw = ord_part.spent_material_cost_raw
    p_raw = ord_part.prepaid_price_raw
    assert c_raw > 0
    assert len(ord_part.buy_order_ids_by_good) >= 1
    open_bo_ids = list(ord_part.buy_order_ids_by_good.values())

    cancel_rec = world.player_cancel_shipbuilding_order(
        player_account=player, order_id=ord_part.order_id
    )
    r_expected = max(0, p_raw - c_raw)
    l_expected = p_raw - r_expected
    wages_paid_b = ae.account_bucket_of(player).crew_wages_raw - wages_before_b
    assert cancel_rec.refund_amount.raw == r_expected
    assert cancel_rec.sunk_loss_amount.raw == l_expected
    assert world.ledger.balance_of(player).raw == cash_before_b - l_expected - wages_paid_b
    for bo_id in open_bo_ids:
        assert not city.buy_order_book.has_order(bo_id)

    p_bucket = ae.account_bucket_of(player)
    f_bucket = ae.fleet_bucket_of(player_fleet.fleet_id)
    d_bucket = ae.account_bucket_of(fac.owner_account)
    assert p_bucket.capex_ship_purchase_raw == 0
    assert f_bucket.capex_ship_purchase_raw == 0
    assert p_bucket.non_operating_expense_raw == l_expected
    assert d_bucket.shipbuilding_income_raw == p_raw - r_expected
    assert d_bucket.cogs_raw == c_raw
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0
    assert world.ledger.verify_conservation().imbalance.raw == 0

    # C. 進入 BUILDING 與 READY_FOR_PICKUP 後禁止退單
    ord_build = world.player_order_ship(
        player_account=player, port_id=port_id, ship_type_id=ship_spec.ship_type_id
    )
    _advance_days(world, 1)
    _deliver_all_order_buy_orders(world, city=city, fleet=ext_fl, order=ord_build)
    assert _order_status(sbm, ord_build.order_id) is ShipbuildingStatus.BUILDING
    with pytest.raises(ValueError):
        world.player_cancel_shipbuilding_order(
            player_account=player, order_id=ord_build.order_id
        )
    _advance_days(world, ord_build.total_build_days)
    assert _order_status(sbm, ord_build.order_id) is ShipbuildingStatus.READY_FOR_PICKUP
    with pytest.raises(ValueError):
        world.player_cancel_shipbuilding_order(
            player_account=player, order_id=ord_build.order_id
        )


def test_l4c_4_direct_buy_5band_construction_priority_and_passive_dockyard() -> None:
    """驗證 4：5 天安全底倉、城建在建同貨優先禮讓、不混 daily_consumption 及 DOCKYARD 見底 PASSIVE 付清急單。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    world.set_trader_ai_handler(None)
    sbm = world.shipbuilding_manager
    ae = built.accounting_engine
    assert sbm is not None and ae is not None

    ship_spec = _buy_trade_ship_with_physical_materials(built, prefer_zero_ordnance=True)
    port_id = _discover_port_for_ship(built, ship_spec, prefer_tier=ShipyardTier.SMALL)
    city = world.get_city(port_id)
    q_scale = world.config.qty_scale

    player = AccountId(AccountType.PLAYER, "priority_buyer")
    world.ledger.register_account(
        player, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )
    giant_cargo = max(built.ship_types.values(), key=lambda s: s.cargo_capacity)
    seller_fl = world.fleet_registry.create_fleet(
        "priority_seller",
        owner_account=AccountId(AccountType.PLAYER, "ext_mat_seller"),
        port_id=port_id,
        ships=tuple(Ship(f"ps_{i}", giant_cargo) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    world.ledger.register_account(
        seller_fl.owner_account, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )
    ae.capture_initial_baselines(world)

    quote = world.quote_shipbuilding_order(port_id, ship_spec.ship_type_id)
    mat_gid = quote.physical_materials[0][0]
    daily_cons_before = city.market.daily_consumption.consumption_of(mat_gid)

    _drain_city_good_surplus_to_player(
        world,
        port_id=port_id,
        good_id=mat_gid,
        fleet_id=seller_fl.fleet_id,
        leave_above_safety_whole=3,
    )
    city.start_housing_construction(
        owner_account=city.city_lord_account,
        owner_warehouse=city.city_warehouse,
        beds=40,
        required_materials={mat_gid: Quantity.from_whole(MIN_CONSTRUCTION_SHORTFALL_WHOLE, q_scale)},
        base_prices={mat_gid: bundle.goods_by_id()[mat_gid].base_price},
        total_build_days=5,
        cash_cost=Money.zero(world.config.money_scale),
        round_index=world.active_round_index,
        project_id="test_city_priority_housing",
    )
    assert city.has_gathering_city_construction_for_good(mat_gid)

    ord_prio = world.player_order_ship(
        player_account=player, port_id=port_id, ship_type_id=ship_spec.ship_type_id
    )
    assert city.market.daily_consumption.consumption_of(mat_gid) == daily_cons_before

    _advance_days(world, 1)
    assert city.market.daily_consumption.consumption_of(mat_gid) == daily_cons_before
    # 城建同貨 GATHERING 中時，船塢直購必禮讓為 0
    assert ord_prio.physical_direct_buy_raw[mat_gid] == 0
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0

    # 在獨立乾淨子世界中驗證：安全底倉不跌破，且 DOCKYARD 預收遠低於料價見底轉負時，交貨 PASSIVE 入帳照樣成交且守恆 0 誤差
    other_idx = next(
        i
        for i, c in enumerate(bundle.world_map.cities)
        if c.city_id != port_id
        and sbm.check_eligibility(
            c.city_id,
            ship_spec.ship_type_id,
            harbor_depth=c.harbor_depth,
        )[0]
    )
    neg_cities = list(bundle.world_map.cities)
    other_port = neg_cities[other_idx].city_id
    neg_cities[other_idx] = dataclasses.replace(
        neg_cities[other_idx],
        shipyard=CityShipyardData(price_multiplier=Fraction(1, 100)),
    )
    neg_bundle = dataclasses.replace(
        bundle,
        world_map=dataclasses.replace(bundle.world_map, cities=tuple(neg_cities)),
    )
    built_neg = build_world_from_data(neg_bundle, seed_override=TEST_SEED)
    w_neg = built_neg.world
    w_neg.set_trader_ai_handler(None)
    sbm_neg = w_neg.shipbuilding_manager
    ae_neg = built_neg.accounting_engine
    assert sbm_neg is not None and ae_neg is not None
    other_city = w_neg.get_city(other_port)
    other_fac = sbm_neg.facility_of(other_port)

    neg_buyer = AccountId(AccountType.PLAYER, "neg_buyer")
    neg_drain_owner = AccountId(AccountType.PLAYER, "neg_drain")
    neg_seller_owner = AccountId(AccountType.PLAYER, "neg_seller")
    for acct in (neg_buyer, neg_drain_owner, neg_seller_owner):
        w_neg.ledger.register_account(
            acct, Money.from_whole(PLAYER_CASH_WHOLE, w_neg.config.money_scale)
        )
    neg_drain_fl = w_neg.fleet_registry.create_fleet(
        "neg_drain_fl",
        owner_account=neg_drain_owner,
        port_id=other_port,
        ships=tuple(Ship(f"nd_{i}", giant_cargo) for i in range(6)),
        sea_chart=w_neg.sea_chart,
        arrived_tick=0,
    )
    neg_seller_fl = w_neg.fleet_registry.create_fleet(
        "neg_seller_fl",
        owner_account=neg_seller_owner,
        port_id=other_port,
        ships=tuple(Ship(f"ns_{i}", giant_cargo) for i in range(6)),
        sea_chart=w_neg.sea_chart,
        arrived_tick=0,
    )
    ae_neg.capture_initial_baselines(w_neg)

    _prestock_fleet_for_ship_orders(
        w_neg,
        fleet=neg_seller_fl,
        return_port_id=other_port,
        requirements=_sum_physical_materials(
            neg_bundle,
            ship_type_id=ship_spec.ship_type_id,
            count=1,
            qty_scale=w_neg.config.qty_scale,
        ),
    )
    _drain_city_good_surplus_to_player(
        w_neg,
        port_id=other_port,
        good_id=mat_gid,
        fleet_id=neg_drain_fl.fleet_id,
        leave_above_safety_whole=2,
    )
    ord_neg = w_neg.player_order_ship(
        player_account=neg_buyer,
        port_id=other_port,
        ship_type_id=ship_spec.ship_type_id,
    )
    safety_floor = Quantity.from_fraction_ceil(
        other_city.market.daily_consumption.consumption_of(mat_gid)
        * sbm_neg.config.city_safety_reserve_days,
        q_scale,
    )
    assert other_city.city_warehouse.quantity_of(mat_gid) >= safety_floor
    _advance_days(w_neg, 1)
    bo_id = ord_neg.buy_order_ids_by_good[mat_gid]
    rem_qty = Quantity(raw=ord_neg.remaining_material_raw(mat_gid), scale=q_scale)
    wh_before_delivery = other_city.city_warehouse.quantity_of(mat_gid).raw
    delivery_receipt = w_neg.deliver_fleet_to_port_buy_order(
        fleet_id=neg_seller_fl.fleet_id,
        order_id=bo_id,
        quantity=rem_qty,
    )
    assert delivery_receipt.quote.quantity == rem_qty
    assert w_neg.ledger.balance_of(other_fac.owner_account).raw < 0
    assert w_neg.ledger.verify_conservation().imbalance.raw == 0
    assert ae_neg.verify_cash_reconciliation(w_neg).max_abs_diff_raw == 0
    assert other_city.city_warehouse.quantity_of(mat_gid).raw >= wh_before_delivery
    _advance_days(w_neg, 1)


def test_l4c_5_build_days_berth_crew_pnl_preservation_14d_redirect_and_ai_guards() -> None:
    """驗證 5：完工泊位不扣水手薪、交船分配 min_crew 並保留船隊累計損益、全船隊通用 14 天逾期導航領船與 AI 防誤購。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    sbm = world.shipbuilding_manager
    ae = built.accounting_engine
    assert sbm is not None and ae is not None

    # 1. 驗證完工待領不付薪、領船分配 min_crew 且嚴禁歸零原船隊累計會計損益
    world.set_trader_ai_handler(None)
    ship_spec = _buy_trade_ship_with_physical_materials(built, prefer_zero_ordnance=True)
    port_id = _discover_port_for_ship(built, ship_spec, prefer_tier=ShipyardTier.SMALL)
    player = AccountId(AccountType.PLAYER, "claim_owner")
    world.ledger.register_account(
        player, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )
    p_fl = world.fleet_registry.create_fleet(
        "player_claim_fl",
        owner_account=player,
        port_id=port_id,
        ships=(Ship("claim_base_0", ship_spec),),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    giant = max(built.ship_types.values(), key=lambda s: s.cargo_capacity)
    ext_fl = world.fleet_registry.create_fleet(
        "claim_ext",
        owner_account=AccountId(AccountType.PLAYER, "claim_ext_p"),
        port_id=port_id,
        ships=tuple(Ship(f"ce_{i}", giant) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    world.ledger.register_account(
        ext_fl.owner_account, Money.from_whole(PLAYER_CASH_WHOLE, world.config.money_scale)
    )
    ae.capture_initial_baselines(world)
    _prestock_fleet_for_ship_orders(
        world,
        fleet=ext_fl,
        return_port_id=port_id,
        requirements=_sum_physical_materials(
            bundle,
            ship_type_id=ship_spec.ship_type_id,
            count=1,
            qty_scale=world.config.qty_scale,
        ),
    )
    buy_gid = bundle.active_goods()[0].good_id
    world.player_buy_for_fleet(
        fleet_id=p_fl.fleet_id,
        good_id=buy_gid,
        quantity=Quantity.from_whole(5, world.config.qty_scale),
    )
    world.player_sell_from_fleet(
        fleet_id=p_fl.fleet_id,
        good_id=buy_gid,
        quantity=Quantity.from_whole(5, world.config.qty_scale),
    )
    pnl_before_order = ae.fleet_bucket_of(p_fl.fleet_id).operating_net_profit_raw
    assert pnl_before_order != 0

    ord_c = world.player_order_ship(
        player_account=player,
        port_id=port_id,
        ship_type_id=ship_spec.ship_type_id,
        target_fleet_id=p_fl.fleet_id,
    )
    assert ord_c.total_build_days == max(
        1,
        math.ceil(
            ship_spec.build_days / sbm.facility_of(port_id).speed_multiplier
        ),
    )
    _advance_days(world, 1)
    _deliver_all_order_buy_orders(
        world, city=world.get_city(port_id), fleet=ext_fl, order=ord_c
    )
    _advance_days(world, ord_c.total_build_days)
    assert _order_status(sbm, ord_c.order_id) is ShipbuildingStatus.READY_FOR_PICKUP
    assert len(world.fleet_registry.get_fleet(p_fl.fleet_id).ships) == 1
    assert ord_c.claimed_ship_id is None

    wages_before_day = ae.fleet_bucket_of(p_fl.fleet_id).crew_wages_raw
    _advance_days(world, 1)
    one_ship_wage = ae.fleet_bucket_of(p_fl.fleet_id).crew_wages_raw - wages_before_day
    expected_one_ship_wage = Money.from_fraction(
        Fraction(ship_spec.min_crew, 1) * bundle.rules.sailor_wage_per_day,
        world.config.money_scale,
        rounding=MoneyRounding.CITY_PAYS,
    ).raw
    assert one_ship_wage == expected_one_ship_wage

    pnl_right_before_claim = ae.fleet_bucket_of(p_fl.fleet_id).operating_net_profit_raw
    claim_rec = world.player_claim_shipbuilding_order(
        player_account=player, order_id=ord_c.order_id, target_fleet_id=p_fl.fleet_id
    )
    assert claim_rec.crew_assigned == ship_spec.min_crew
    assert len(world.fleet_registry.get_fleet(p_fl.fleet_id).ships) == 2
    assert ae.fleet_bucket_of(p_fl.fleet_id).operating_net_profit_raw == pnl_right_before_claim
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert ae.verify_fleet_to_owner_reconciliation(world).max_abs_diff_raw == 0

    # 2. AI 防誤購非商船 ＋ 班輪／機動全船隊通用 14 天 READY_FOR_PICKUP 逾期導航領船
    built_ai = build_world_from_data(bundle, seed_override=TEST_SEED)
    w_ai = built_ai.world
    ai2 = built_ai.trader_ai
    sbm2 = w_ai.shipbuilding_manager
    assert sbm2 is not None

    sample_trader_acct = next(
        a
        for a in sorted(built_ai.trader_accounts.values())
        if a.entity_id not in w_ai.official_staple_trader_ids
    )
    non_trade_specs = [sp for sp in built_ai.ship_types.values() if not sp.is_ai_trade_ship]
    bad_fids: list[str] = []
    for idx, nsp in enumerate(non_trade_specs):
        bfid = f"ai_bad_{idx}"
        w_ai.fleet_registry.create_fleet(
            bfid,
            owner_account=sample_trader_acct,
            port_id=port_id,
            ships=(Ship(f"bad_s_{idx}", nsp),),
            sea_chart=built_ai.sea_chart,
        )
        ai2._exp_window_trade_dispatches[bfid] = HIGH_EXPANSION_TRIPS
        ai2._exp_window_trade_load_sum[bfid] = Fraction(HIGH_EXPANSION_TRIPS, 1)
        bad_fids.append(bfid)
    ai2._advance_recent_operating_net_by_trader(w_ai)
    w_ai.ledger.transfer(
        1,
        TransferSpec(
            category=MoneyFlowCategory.MARKET_TRADE,
            from_account=max(
                built_ai.city_accounts.values(), key=lambda a: w_ai.ledger.balance_of(a).raw
            ),
            to_account=sample_trader_acct,
            amount=Money.from_whole(SURPLUS_REWARD_WHOLE, w_ai.config.money_scale),
            nature=ExpenseNature.ACTIVE,
            memo="ai_guard_surplus",
        ),
    )
    ai2.review_fleet_expansions(w_ai, day_index=EXPANSION_REVIEW_DAY)
    assert ai2.telemetry.non_trade_ship_ai_purchase_count == 0
    for bfid in bad_fids:
        assert sbm2.open_orders_for_fleet_count(bfid) == 0

    all_ai_fleets = [
        fl
        for fl in w_ai.fleet_registry.list_fleets()
        if fl.owner_account.account_type is AccountType.TRADER
        and fl.owner_account.entity_id not in w_ai.official_staple_trader_ids
        and fl.status is FleetStatus.DOCKED
        and fl.ships[0].ship_type.is_ai_trade_ship
        and not fl.ships[0].ship_type.is_deep_draft
    ]
    mandates_now = ai2.mandates_snapshot()
    liner_fl = next(
        fl
        for fl in all_ai_fleets
        if fl.fleet_id in mandates_now
        and mandates_now[fl.fleet_id].role
        in (MandateRole.STAPLE_FEEDER_LOOP, MandateRole.TRUNK_TRADE_LOOP)
    )
    roamer_fl = next(
        (
            fl
            for fl in all_ai_fleets
            if fl.fleet_id != liner_fl.fleet_id
            and (
                fl.fleet_id not in mandates_now
                or mandates_now[fl.fleet_id].role is MandateRole.OPPORTUNIST_ROAMER
            )
        ),
        None,
    )
    if roamer_fl is None:
        roamer_fl = w_ai.fleet_registry.create_fleet(
            "ai_roamer_test_redirect",
            owner_account=sample_trader_acct,
            port_id=port_id,
            ships=(Ship("ai_roamer_s0", liner_fl.ships[0].ship_type),),
            sea_chart=built_ai.sea_chart,
        )
    overdue_threshold = sbm2.config.pickup_overdue_redirect_days
    for test_fl in (liner_fl, roamer_fl):
        if test_fl.status is FleetStatus.SAILING:
            w_ai.set_trader_ai_handler(None)
            _advance_until_arrived(w_ai, test_fl.fleet_id)
            w_ai.set_trader_ai_handler(ai2)
        cur_p = test_fl.current_port_id
        assert cur_p is not None
        mand = mandates_now.get(test_fl.fleet_id)
        excluded_ports = set(mand.loop_ports) if mand is not None else {cur_p}
        target_sy_port = next(
            c.city_id
            for c in bundle.world_map.cities
            if c.city_id != cur_p
            and c.city_id not in excluded_ports
            and sbm2.check_eligibility(
                c.city_id, test_fl.ships[0].ship_type.ship_type_id, harbor_depth=c.harbor_depth
            )[0]
        )
        ord_ready = sbm2.place_order(
            world=w_ai,
            port_id=target_sy_port,
            buyer_account=test_fl.owner_account,
            ship_type_id=test_fl.ships[0].ship_type.ship_type_id,
            target_fleet_id=test_fl.fleet_id,
            enforce_concurrent_limits=False,
        )
        ord_ready.status = ShipbuildingStatus.READY_FOR_PICKUP
        ord_ready.ready_day = 1
        ord_ready.activated_day = 1
        target_round = ord_ready.ready_day + overdue_threshold
        while w_ai.active_round_index < target_round:
            w_ai.advance_tick()
        w_ai.set_trader_ai_handler(None)
        if test_fl.status is FleetStatus.SAILING:
            _advance_until_arrived(w_ai, test_fl.fleet_id)
        if test_fl.current_port_id == target_sy_port:
            alt_port = next(
                c.city_id for c in bundle.world_map.cities if c.city_id != target_sy_port
            )
            _wait_until_departable(w_ai, test_fl.fleet_id)
            w_ai.player_depart_fleet(fleet_id=test_fl.fleet_id, destination_port_id=alt_port)
            _advance_until_arrived(w_ai, test_fl.fleet_id)
        for gid in list(test_fl.cargo_hold.list_active_goods()):
            q_rem = test_fl.cargo_hold.quantity_of(gid)
            if q_rem.raw > 0:
                w_ai.player_sell_from_fleet(
                    fleet_id=test_fl.fleet_id, good_id=gid, quantity=q_rem
                )
        _wait_until_departable(w_ai, test_fl.fleet_id)
        w_ai.set_trader_ai_handler(ai2)
        redirects_before = sbm2.telemetry.overdue_pickup_redirects
        ai2.handle_docked_trader_fleet(
            w_ai, test_fl, test_fl.current_port_id or cur_p, w_ai.current_tick
        )
        assert sbm2.telemetry.overdue_pickup_redirects == redirects_before + 1
        assert test_fl.status is FleetStatus.SAILING
        assert test_fl.voyage is not None
        assert test_fl.voyage.route.destination_port_id == target_sy_port
        _advance_until_arrived(w_ai, test_fl.fleet_id)
        max_dwell_wait = 24
        if w_ai.rival_tycoon_director is not None:
            max_dwell_wait = w_ai.rival_tycoon_director.get_port_dwell_range()[1] + 8
        for _ in range(max_dwell_wait):
            if _order_status(sbm2, ord_ready.order_id) is ShipbuildingStatus.CLAIMED:
                break
            w_ai.advance_tick()
        assert _order_status(sbm2, ord_ready.order_id) is ShipbuildingStatus.CLAIMED


def test_l4c_6_municipal_treasury_and_governor_account_reservation() -> None:
    """驗證 6：市政金庫 separate_city_treasury_enabled、四帳公私分離與 governor_account 嚴格驗證。"""
    bundle = _load_real_bundle()
    built_legacy = build_world_from_data(
        bundle, separate_city_treasury_override=False, seed_override=TEST_SEED
    )
    built_sep = build_world_from_data(
        bundle, separate_city_treasury_override=True, seed_override=TEST_SEED
    )

    sep_accts = set(built_sep.ledger.list_accounts())
    for c in bundle.world_map.cities:
        cid = c.city_id
        sim_def = built_legacy.world.get_city(cid)
        assert sim_def.municipal_treasury_account == AccountId(AccountType.CITY, cid)
        assert sim_def.city_lord_account == AccountId(AccountType.CITY, cid)
        assert cid not in built_legacy.city_treasury_accounts
        assert cid not in built_legacy.city_lord_accounts

        sim_sep = built_sep.world.get_city(cid)
        expected_tr_acct = AccountId(AccountType.CITY_TREASURY, cid)
        expected_lord_acct = AccountId(AccountType.CITY_LORD, cid)
        assert sim_sep.municipal_treasury_account == expected_tr_acct
        assert sim_sep.city_lord_account == expected_lord_acct
        assert built_sep.city_treasury_accounts[cid] == expected_tr_acct
        assert built_sep.city_lord_accounts[cid] == expected_lord_acct
        assert expected_tr_acct in sep_accts
        assert expected_lord_acct in sep_accts
        assert sim_sep.governor_account is None or isinstance(sim_sep.governor_account, AccountId)

    mod_cities = list(bundle.world_map.cities)
    target_idx = next(
        (i for i, c in enumerate(mod_cities) if c.harbor_depth is HarborDepth.DEEP), 0
    )
    tc = mod_cities[target_idx]

    bad_gov_cities = list(mod_cities)
    bad_gov_cities[target_idx] = dataclasses.replace(tc, governor_account=f"city:{tc.city_id}")
    bad_gov_bundle = dataclasses.replace(
        bundle,
        world_map=dataclasses.replace(bundle.world_map, cities=tuple(bad_gov_cities)),
    )
    assert any(
        "僅限 PLAYER 或 TRADER" in msg for msg in validate_world_data(bad_gov_bundle)
    )

    mod_cities[target_idx] = dataclasses.replace(
        tc,
        governor_account="mayor_private",
        shipyard=CityShipyardData(
            city_revenue_share=Fraction(1, 2),
            dockyard_revenue_share=Fraction(1, 2),
        ),
    )
    mod_bundle = dataclasses.replace(
        bundle,
        world_map=dataclasses.replace(bundle.world_map, cities=tuple(mod_cities)),
    )
    built_mod = build_world_from_data(
        mod_bundle, separate_city_treasury_override=True, seed_override=TEST_SEED
    )
    w_mod = built_mod.world
    w_mod.set_trader_ai_handler(None)
    sbm_mod = w_mod.shipbuilding_manager
    assert built_mod.accounting_engine is not None and sbm_mod is not None
    sim_tc = w_mod.get_city(tc.city_id)
    assert sim_tc.governor_account == AccountId(AccountType.PLAYER, "mayor_private")
    assert sim_tc.municipal_treasury_account == AccountId(AccountType.CITY_TREASURY, tc.city_id)
    w_mod.ledger.register_account(
        sim_tc.governor_account,
        Money.from_whole(0, w_mod.config.money_scale),
    )
    w_mod.ledger.register_account(
        AccountId(AccountType.PLAYER, "buyer_tr"),
        Money.from_whole(PLAYER_CASH_WHOLE, w_mod.config.money_scale),
    )
    giant = max(built_mod.ship_types.values(), key=lambda s: s.cargo_capacity)
    ext_fl = w_mod.fleet_registry.create_fleet(
        "treasury_ext",
        owner_account=AccountId(AccountType.PLAYER, "tr_ext_supp"),
        port_id=tc.city_id,
        ships=tuple(Ship(f"tr_{i}", giant) for i in range(6)),
        sea_chart=w_mod.sea_chart,
        arrived_tick=0,
    )
    w_mod.ledger.register_account(
        ext_fl.owner_account, Money.from_whole(PLAYER_CASH_WHOLE, w_mod.config.money_scale)
    )
    built_mod.accounting_engine.capture_initial_baselines(w_mod)

    st_ok = _buy_trade_ship_with_physical_materials(built_mod, prefer_zero_ordnance=True)
    _prestock_fleet_for_ship_orders(
        w_mod,
        fleet=ext_fl,
        return_port_id=tc.city_id,
        requirements=_sum_physical_materials(
            mod_bundle,
            ship_type_id=st_ok.ship_type_id,
            count=1,
            qty_scale=w_mod.config.qty_scale,
        ),
    )
    ord_tr = w_mod.player_order_ship(
        player_account=AccountId(AccountType.PLAYER, "buyer_tr"),
        port_id=tc.city_id,
        ship_type_id=st_ok.ship_type_id,
    )
    _advance_days(w_mod, 1)
    _deliver_all_order_buy_orders(world=w_mod, city=sim_tc, fleet=ext_fl, order=ord_tr)
    tr_bal_before_finish = w_mod.ledger.balance_of(sim_tc.municipal_treasury_account).raw
    _advance_days(w_mod, ord_tr.total_build_days)
    assert _order_status(sbm_mod, ord_tr.order_id) is ShipbuildingStatus.READY_FOR_PICKUP
    assert w_mod.ledger.balance_of(sim_tc.municipal_treasury_account).raw > tr_bal_before_finish
    assert w_mod.ledger.balance_of(sim_tc.governor_account).raw == 0
    assert w_mod.ledger.verify_conservation().imbalance.raw == 0
    assert built_mod.accounting_engine.verify_cash_reconciliation(w_mod).max_abs_diff_raw == 0
    assert (
        built_mod.accounting_engine.verify_city_lord_division_reconciliation(w_mod).max_abs_diff_raw
        == 0
    )


def test_l4c_7_advisor_attribute_three_step_dispatch() -> None:
    """驗證 7：純依船隊屬性（淺水輕快優先轉機動、淺水大肚優先穩糧、深吃水優先主幹與少淺港），零寫死 ID。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    base_cfg = built.trader_advisor_config
    assert base_cfg is not None and base_cfg.prefer_shallow_draft_for_feeder is True

    deep_ids = [
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.DEEP
    ]
    shallow_ids = [
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.SHALLOW
    ]
    all_ports = deep_ids + shallow_ids
    raw_intels: dict[str, CityMarketIntel] = {
        pid: capture_live_city_intel(
            world,
            pid,
            current_tick=world.current_tick,
        )
        for pid in all_ports
    }
    dist_pairs: dict[tuple[str, str], Fraction] = {}
    for a in all_ports:
        for b in all_ports:
            if a != b:
                dist_pairs[(a, b)] = world.sea_chart.shortest_route(a, b).total_distance_cells

    fl_shallow_fast_small = FleetProfile(
        fleet_id="fl_shallow_fast_small",
        home_port_id=shallow_ids[0],
        bound_to_home_port=True,
        current_or_dest_port_id=shallow_ids[0],
        cargo_capacity=SYNTHETIC_CAP_SMALL,
        speed_cells_per_tick=SYNTHETIC_SPEED_FAST,
        has_deep_draft_ship=False,
        deep_draft_cargo_capacity=Fraction(0, 1),
    )
    fl_shallow_large = FleetProfile(
        fleet_id="fl_shallow_large",
        home_port_id=shallow_ids[0],
        bound_to_home_port=True,
        current_or_dest_port_id=shallow_ids[0],
        cargo_capacity=SYNTHETIC_CAP_LARGE,
        speed_cells_per_tick=SYNTHETIC_SPEED_MED,
        has_deep_draft_ship=False,
        deep_draft_cargo_capacity=Fraction(0, 1),
    )
    fl_deep_large = FleetProfile(
        fleet_id="fl_deep_large",
        home_port_id=deep_ids[0],
        bound_to_home_port=True,
        current_or_dest_port_id=deep_ids[0],
        cargo_capacity=SYNTHETIC_CAP_MED,
        speed_cells_per_tick=SYNTHETIC_SPEED_SLOW,
        has_deep_draft_ship=True,
        deep_draft_cargo_capacity=SYNTHETIC_CAP_MED,
    )

    lt_rules = bundle.rules.harbor_lighterage
    lt_stay = lt_rules.extra_stay_ticks if (lt_rules is not None and lt_rules.enabled) else 0
    lt_fee = (
        lt_rules.fee_per_deep_cargo_capacity
        if (lt_rules is not None and lt_rules.enabled)
        else Fraction(0, 1)
    )
    cfg_off = dataclasses.replace(
        base_cfg,
        liner_fleet_ratio=Fraction(2, 3),
        prefer_shallow_draft_for_feeder=False,
    )
    cfg_on = dataclasses.replace(
        base_cfg,
        liner_fleet_ratio=Fraction(2, 3),
        prefer_shallow_draft_for_feeder=True,
    )
    mandates_off = assign_guild_mandates(
        owner_key="mixed_guild_tester_off",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id=deep_ids[0],
        fleets=(fl_shallow_fast_small, fl_shallow_large, fl_deep_large),
        known_intels=raw_intels,
        distance_cells_by_pair=dist_pairs,
        current_tick=1,
        config=cfg_off,
        shallow_port_ids=frozenset(shallow_ids),
        lighterage_extra_stay_ticks=lt_stay,
        lighterage_fee_per_deep_cap=lt_fee,
    )
    mandates_on = assign_guild_mandates(
        owner_key="mixed_guild_tester_on",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id=deep_ids[0],
        fleets=(fl_shallow_fast_small, fl_shallow_large, fl_deep_large),
        known_intels=raw_intels,
        distance_cells_by_pair=dist_pairs,
        current_tick=1,
        config=cfg_on,
        shallow_port_ids=frozenset(shallow_ids),
        lighterage_extra_stay_ticks=lt_stay,
        lighterage_fee_per_deep_cap=lt_fee,
    )

    # Step A：開關關閉時 240 倉淺水船誤拿主幹、200 倉深水船拿穩糧；開啟後精準對調角色
    assert mandates_off["fl_shallow_large"].role is MandateRole.TRUNK_TRADE_LOOP
    assert mandates_off["fl_deep_large"].role is MandateRole.STAPLE_FEEDER_LOOP
    assert mandates_on["fl_shallow_fast_small"].role is MandateRole.OPPORTUNIST_ROAMER
    assert mandates_on["fl_shallow_large"].role is MandateRole.STAPLE_FEEDER_LOOP
    assert mandates_on["fl_deep_large"].role is MandateRole.TRUNK_TRADE_LOOP

    # Step B：對等獲利環線下，深水主力避開淺港（shallow_cnt == 0）、淺水穩糧船優先含淺港（shallow_cnt >= 1）
    s_deep = sorted(deep_ids)
    s_shallow = sorted(shallow_ids)
    sym_d0, sym_d1, sym_s1 = s_deep[0], s_deep[1], s_shallow[0]
    sym_ports = (sym_d0, sym_d1, sym_s1)
    sym_intels: dict[str, CityMarketIntel] = {
        sym_d0: raw_intels[sym_d0],
        sym_d1: raw_intels[sym_d1],
        sym_s1: dataclasses.replace(raw_intels[sym_d1], city_id=sym_s1),
    }
    sym_dist = dist_pairs[(sym_d0, sym_d1)]
    sym_dists = {(a, b): sym_dist for a in sym_ports for b in sym_ports if a != b}
    fl_deep_sym = dataclasses.replace(
        fl_deep_large,
        home_port_id=sym_d0,
        bound_to_home_port=False,
        current_or_dest_port_id=sym_d0,
    )
    fl_shallow_sym = dataclasses.replace(
        fl_shallow_large,
        home_port_id=sym_d0,
        bound_to_home_port=False,
        current_or_dest_port_id=sym_d0,
    )
    fl_fast_sym = dataclasses.replace(
        fl_shallow_fast_small,
        home_port_id=sym_d0,
        bound_to_home_port=False,
        current_or_dest_port_id=sym_d0,
    )
    cfg_sym = dataclasses.replace(cfg_on, max_triangle_loops_per_anchor=0)
    mandates_sym = assign_guild_mandates(
        owner_key="mixed_guild_sym",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id=sym_d0,
        fleets=(fl_fast_sym, fl_shallow_sym, fl_deep_sym),
        known_intels=sym_intels,
        distance_cells_by_pair=sym_dists,
        current_tick=1,
        config=cfg_sym,
        shallow_port_ids=frozenset({sym_s1}),
        lighterage_extra_stay_ticks=lt_stay,
        lighterage_fee_per_deep_cap=lt_fee,
    )
    assert mandates_sym["fl_deep_large"].role is MandateRole.TRUNK_TRADE_LOOP
    assert mandates_sym["fl_shallow_large"].role is MandateRole.STAPLE_FEEDER_LOOP
    shallow_cnt_for_shallow_large = sum(
        1 for p in mandates_sym["fl_shallow_large"].loop_ports if p == sym_s1
    )
    shallow_cnt_for_deep_large = sum(
        1 for p in mandates_sym["fl_deep_large"].loop_ports if p == sym_s1
    )
    assert shallow_cnt_for_deep_large == 0
    assert shallow_cnt_for_shallow_large >= 1
    assert shallow_cnt_for_deep_large < shallow_cnt_for_shallow_large


def test_l4c_8_three_switches_disabled_zero_regression() -> None:
    """驗證 8：三開關全關 100% 零回歸且完全可重現。"""
    bundle = _load_real_bundle()

    def _run_off() -> tuple[dict[str, int], dict[str, dict[str, int]], int]:
        built = build_world_from_data(
            bundle,
            shipbuilding_enabled_override=False,
            prefer_shallow_draft_override=False,
            separate_city_treasury_override=False,
            seed_override=TEST_SEED,
        )
        w = built.world
        assert built.shipbuilding_manager is None or not built.shipbuilding_manager.enabled
        assert built.trader_advisor_config is not None
        assert not built.trader_advisor_config.prefer_shallow_draft_for_feeder
        _advance_days(w, SMOKE_DAYS_FIVE)
        if built.shipbuilding_manager is not None:
            assert len(built.shipbuilding_manager.list_orders()) == 0
        assert w.ledger.verify_conservation().imbalance.raw == 0
        assert built.accounting_engine is not None
        assert built.accounting_engine.verify_cash_reconciliation(w).max_abs_diff_raw == 0
        assert built.accounting_engine.verify_fleet_to_owner_reconciliation(w).max_abs_diff_raw == 0
        balances = {
            f"{a.account_type.value}:{a.entity_id}": w.ledger.balance_of(a).raw
            for a in w.ledger.list_accounts()
        }
        city_stocks = {
            cid: {
                gid: w.get_city(cid).city_warehouse.quantity_of(gid).raw
                for gid in w.get_city(cid).city_warehouse.list_goods()
            }
            for cid in w.list_city_ids()
        }
        return (balances, city_stocks, len(w.ledger.entries))

    run1 = _run_off()
    run2 = _run_off()
    assert run1 == run2


def test_l4c_9_scorecard_group8_and_legacy_na_compatibility() -> None:
    """驗證 9：acceptance_scorecard.py 正確萃取與渲染第八組 A/B/C，並對舊版 JSON 顯示 N/A 向下相容。"""
    rep = run_l3a_baseline(data_dir=DATA_DIR, days=SMOKE_DAYS_THREE)
    funded = rep.funded_subrun
    assert funded.shipbuilding_goods_conservation_max_diff_raw == 0
    assert funded.shipbuilding_cash_reconcile_diff_raw == 0
    assert funded.illegal_shipbuilding_violation_count == 0
    assert funded.shipbuilding_telemetry

    rep_dict = asdict(rep)
    sc = extract_scorecard(baseline_json=rep_dict)
    assert sc.schema_version == "l4c_acceptance_scorecard_v4"
    assert sc.shipbuilding_telemetry is not None

    rows_by_id = {r.metric_id: r for r in sc.rows}
    for red_key in (
        "shipbuilding_goods_conservation_max_diff_raw",
        "shipbuilding_cash_reconcile_diff_raw",
        "illegal_shipbuilding_violation_count",
    ):
        assert rows_by_id[red_key].current_value == 0
    assert rows_by_id["day_shipbuilding_progression_pct"].current_value is not None

    md = format_scorecard_markdown(sc)
    assert "第八組 A" in md
    assert "第八組 B" in md
    assert "第八組 C" in md
    assert "八、動態造船與建材需求閉環（L4C）" in md

    legacy_dict = copy.deepcopy(rep_dict)
    for sub_key in ("diagnostic_subrun", "funded_subrun"):
        sub = legacy_dict[sub_key]
        sub.pop("shipbuilding_goods_conservation_max_diff_raw", None)
        sub.pop("shipbuilding_cash_reconcile_diff_raw", None)
        sub.pop("illegal_shipbuilding_violation_count", None)
        sub.pop("shipbuilding_telemetry", None)
        sub.get("phase_timings_seconds", {}).pop("day_shipbuilding_progression", None)
        sub.get("phase_timings_ms_per_day", {}).pop("day_shipbuilding_progression", None)

    legacy_sc = extract_scorecard(baseline_json=legacy_dict)
    assert legacy_sc.shipbuilding_telemetry is None
    legacy_rows = {r.metric_id: r for r in legacy_sc.rows}
    assert legacy_rows["sb_orders_placed_total"].current_value is None
    assert legacy_rows["day_shipbuilding_progression_pct"].current_value is None
    legacy_md = format_scorecard_markdown(legacy_sc)
    assert "N/A" in legacy_md
    assert "第八組 A" not in legacy_md

    pre_esc_dict = copy.deepcopy(rep_dict)
    for sub_key in ("diagnostic_subrun", "funded_subrun"):
        sb_sub = pre_esc_dict[sub_key].get("shipbuilding_telemetry")
        if isinstance(sb_sub, dict) and isinstance(sb_sub.get("summary"), dict):
            sb_sub["summary"].pop("escalated_orders_count", None)
            sb_sub["summary"].pop("max_escalation_multiplier_reached", None)
    pre_esc_sc = extract_scorecard(baseline_json=pre_esc_dict)
    pre_esc_md = format_scorecard_markdown(pre_esc_sc)
    assert "最高 `N/A`" in pre_esc_md


def test_l4c_10_buy_order_waiting_escalation_and_anti_arbitrage_clamp() -> None:
    """驗證 10：零參考分母港造船急單按籌料天數階梯追價至 2.00x、保留防同城套利夾制、不觸及城建單且維持船塢正毛利。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    world.set_trader_ai_handler(None)
    sbm = world.shipbuilding_manager
    ae = built.accounting_engine
    assert sbm is not None and ae is not None

    cfg = sbm.config
    q_scale = world.config.qty_scale
    m_scale = world.config.money_scale
    recipes_by_id = {r.recipe_id: r for r in bundle.recipes}
    produced_by_port = {
        c.city_id: {recipes_by_id[ws.recipe_id].output_good_id for ws in c.workshops}
        for c in bundle.world_map.cities
    }

    # 全船型在滿額觸頂倍率下仍維持 P - (實體原料上限 + 未啟用軍械) > 0 船塢毛利空間
    for st_data in sorted(bundle.ship_types, key=lambda s: s.ship_type_id):
        if not st_data.buildable:
            continue
        worst_mat_frac = Fraction(0, 1)
        ordnance_frac = Fraction(0, 1)
        for gid, qty_val in st_data.build_materials.items():
            qty_frac = Fraction(qty_val)
            base_px = next(g.base_price for g in bundle.goods if g.good_id == gid)
            if any(g.good_id == gid and g.active_in_simulation for g in bundle.goods):
                worst_mat_frac += qty_frac * base_px * cfg.buy_order_max_price_multiplier
            else:
                ordnance_frac += qty_frac * base_px * cfg.unactivated_material_cost_multiplier
        min_prepaid = min(
            world.quote_shipbuilding_order(pid, st_data.ship_type_id).prepaid_price
            for pid in sorted(world.list_city_ids())
            if world.quote_shipbuilding_order(pid, st_data.ship_type_id).eligible
        )
        assert min_prepaid.to_fraction() > worst_mat_frac + ordnance_frac

    # 動態尋找「本港零消耗且無本地產出」之造船實體建材與合資格港口
    chosen: tuple[str, ShipTypeSpec, str] | None = None
    for pid in sorted(world.list_city_ids()):
        city_obj = world.get_city(pid)
        for sp in sorted(built.ship_types.values(), key=lambda s: s.ship_type_id):
            if not (sp.buildable and sp.is_ai_trade_ship):
                continue
            q_check = world.quote_shipbuilding_order(pid, sp.ship_type_id)
            if not q_check.eligible or not q_check.physical_materials:
                continue
            for gid, _ in q_check.physical_materials:
                if (
                    city_obj.market.daily_consumption.consumption_of(gid) == 0
                    and gid not in produced_by_port[pid]
                ):
                    chosen = (pid, sp, gid)
                    break
            if chosen is not None:
                break
        if chosen is not None:
            break
    assert chosen is not None
    port_id, ship_spec, target_gid = chosen
    city = world.get_city(port_id)
    fac = sbm.facility_of(port_id)

    player = AccountId(AccountType.PLAYER, "esc_buyer")
    ext_owner = AccountId(AccountType.PLAYER, "esc_supplier")
    whole_cash = Money.from_whole(PLAYER_CASH_WHOLE, m_scale)
    world.ledger.register_account(player, whole_cash)
    world.ledger.register_account(ext_owner, whole_cash)

    giant_cargo = max(built.ship_types.values(), key=lambda s: s.cargo_capacity)
    drain_fl = world.fleet_registry.create_fleet(
        "esc_drain_fl",
        owner_account=player,
        port_id=port_id,
        ships=tuple(Ship(f"esc_d_{i}", giant_cargo) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    ext_fl = world.fleet_registry.create_fleet(
        "esc_ext_fl",
        owner_account=ext_owner,
        port_id=port_id,
        ships=tuple(Ship(f"esc_e_{i}", giant_cargo) for i in range(6)),
        sea_chart=world.sea_chart,
        arrived_tick=0,
    )
    ae.capture_initial_baselines(world)

    quote = world.quote_shipbuilding_order(port_id, ship_spec.ship_type_id)
    _prestock_fleet_for_ship_orders(
        world,
        fleet=ext_fl,
        return_port_id=port_id,
        requirements=_sum_physical_materials(
            bundle,
            ship_type_id=ship_spec.ship_type_id,
            count=2,
            qty_scale=q_scale,
            extra={target_gid: Quantity.from_whole(1, q_scale)},
        ),
    )
    for gid, _ in quote.physical_materials:
        _drain_city_good_surplus_to_player(
            world,
            port_id=port_id,
            good_id=gid,
            fleet_id=drain_fl.fleet_id,
            leave_above_safety_whole=0,
        )
    assert city.city_warehouse.quantity_of(target_gid).raw == 0

    base_px = next(g.base_price for g in bundle.goods if g.good_id == target_gid)
    initial_max_px = base_px * cfg.buy_order_price_multiplier
    const_bo = city.buy_order_book.create_order(
        owner_account=city.municipal_treasury_account,
        purpose=BuyOrderPurpose.CONSTRUCTION,
        target_id="l4c_test_const_guard",
        good_id=target_gid,
        quantity=Quantity.from_whole(1, q_scale),
        max_unit_price=initial_max_px,
        priority_rank=0,
        created_day=world.current_day,
        destination_warehouse_id=None,
        market_premium_multiplier=cfg.buy_order_market_premium_multiplier,
    )

    ord_esc = world.player_order_ship(
        player_account=player,
        port_id=port_id,
        ship_type_id=ship_spec.ship_type_id,
    )
    _advance_days(world, 1)
    assert _order_status(sbm, ord_esc.order_id) is ShipbuildingStatus.GATHERING_MATERIALS
    bo_id = ord_esc.buy_order_ids_by_good[target_gid]

    # 1) 寬限期內（gather_days == 0..grace_days）不調價
    if cfg.buy_order_escalation_grace_days > 0:
        _advance_days(world, cfg.buy_order_escalation_grace_days)
    assert city.buy_order_book.get_order(bo_id).max_unit_price == initial_max_px
    assert sbm.telemetry.escalated_orders_count == 0
    assert sbm.telemetry.max_escalation_multiplier_reached is None
    assert city.buy_order_book.get_order(const_bo.order_id).max_unit_price == initial_max_px

    # 2) 逾寬限期第 1 天（gather_days == grace_days + 1）升至第 1 階，城建急單完全不動
    _advance_days(world, 1)
    step1_mult = min(
        cfg.buy_order_max_price_multiplier,
        cfg.buy_order_price_multiplier + cfg.buy_order_escalation_step_increment,
    )
    expected_px_1 = Money.from_fraction(
        base_px * step1_mult, m_scale, rounding=MoneyRounding.CITY_RECEIVES
    ).to_fraction()
    if isinstance(city.market.price_model, FiveBandPriceModel):
        expected_px_1 = min(
            expected_px_1, city.market.price_model.profile_of(target_gid).price_ceiling
        )
    bo_step1 = city.buy_order_book.get_order(bo_id)
    assert bo_step1.max_unit_price == expected_px_1
    assert sbm.telemetry.escalated_orders_count == 1
    assert sbm.telemetry.max_escalation_multiplier_reached == step1_mult
    assert city.buy_order_book.get_order(const_bo.order_id).max_unit_price == initial_max_px

    # 3) 即使已追價，仍 100% 保留防同城套利硬護欄（stock > 0 與當日最低買價夾制）
    one_unit = Quantity.from_whole(1, q_scale)
    ref_rate = city.market.pricing_reference_rate.consumption_of(target_gid)
    probe_whole = max(1, int((ref_rate * 12).__ceil__())) if ref_rate > 0 else 1
    probe_qty = Quantity.from_whole(probe_whole, q_scale)
    # 確認外部船隊預備足夠探測貨量（若原先僅預留 1 件則直接補齊）
    ext_have = ext_fl.cargo_hold.quantity_of(target_gid)
    if ext_have.raw < probe_qty.raw:
        ext_fl.cargo_hold.deposit(
            target_gid,
            Quantity(probe_qty.raw - ext_have.raw, q_scale),
            Money.from_fraction(
                next(g.base_price for g in bundle.goods if g.good_id == target_gid),
                m_scale,
                rounding=MoneyRounding.CITY_PAYS,
            ),
        )
    fleet_sell_to_market(
        fleet=ext_fl,
        market=city.market,
        round_index=world.current_day,
        good_id=target_gid,
        quantity=probe_qty,
    )
    assert city.market.max_buyable_quantity(target_gid).raw > 0
    spot_px = city.market.current_price(target_gid)
    assert spot_px < bo_step1.max_unit_price
    assert effective_buy_order_unit_price(bo_step1, city.market) == spot_px
    assert (
        city.buy_order_book.quote_delivery(bo_id, one_unit, city.market).effective_unit_price
        == spot_px
    )
    # 當日買清庫存後仍受 min_buy_price_today 夾制；跨日重開盤後即恢復完整階梯追價
    world.player_buy_for_fleet(fleet_id=drain_fl.fleet_id, good_id=target_gid, quantity=probe_qty)
    assert city.market.max_buyable_quantity(target_gid).raw == 0
    assert effective_buy_order_unit_price(bo_step1, city.market) <= spot_px
    _advance_days(world, 1)
    bo_next_day = city.buy_order_book.get_order(bo_id)
    expected_next = max(bo_next_day.max_unit_price, bo_next_day.max_dynamic_unit_price) if bo_next_day.max_dynamic_unit_price is not None else bo_next_day.max_unit_price
    assert effective_buy_order_unit_price(bo_next_day, city.market) == expected_next

    # 4) 續等至觸頂封盤，驗證不超過 buy_order_max_price_multiplier (2.00x) 與貨物天花板價
    total_extra_days = (
        cfg.buy_order_escalation_step_days
        * (
            int(
                (cfg.buy_order_max_price_multiplier - cfg.buy_order_price_multiplier)
                / cfg.buy_order_escalation_step_increment
            )
            + MIN_ESCALATION_STEP_WEEKS_BUFFER
        )
    )
    _advance_days(world, total_extra_days)
    capped_px = Money.from_fraction(
        base_px * cfg.buy_order_max_price_multiplier,
        m_scale,
        rounding=MoneyRounding.CITY_RECEIVES,
    ).to_fraction()
    if isinstance(city.market.price_model, FiveBandPriceModel):
        capped_px = min(
            capped_px, city.market.price_model.profile_of(target_gid).price_ceiling
        )
    bo_capped = city.buy_order_book.get_order(bo_id)
    assert bo_capped.max_unit_price == capped_px
    assert sbm.telemetry.escalated_orders_count == 1
    assert sbm.telemetry.max_escalation_multiplier_reached == cfg.buy_order_max_price_multiplier
    assert city.buy_order_book.get_order(const_bo.order_id).max_unit_price == initial_max_px

    # 5) 撤去測試用城建單後交付全部急單料並完工，確認雙重 0 誤差與船塢維持正毛利
    city.buy_order_book.cancel_order(const_bo.order_id)
    _deliver_all_order_buy_orders(world, city=city, fleet=ext_fl, order=ord_esc)
    _advance_days(world, ord_esc.total_build_days + 1)
    assert _order_status(sbm, ord_esc.order_id) is ShipbuildingStatus.READY_FOR_PICKUP
    assert (
        ord_esc.prepaid_price_raw
        > ord_esc.spent_material_cost_raw + ord_esc.ordnance_outsourcing_cost_raw
    )
    assert world.ledger.verify_conservation().imbalance.raw == 0
    assert ae.verify_cash_reconciliation(world).max_abs_diff_raw == 0
    assert fac.owner_account.account_type is AccountType.DOCKYARD


def test_l4c_11_dual_deep_ship_dispatch_and_loop_pairing() -> None:
    """驗證 11：雙深船＋1 淺快船商號（500+300+100 與 300+200+100）嚴守純屬性三段派班與最少淺港環線交換。"""
    bundle = _load_real_bundle()
    built = build_world_from_data(bundle, seed_override=TEST_SEED)
    world = built.world
    base_cfg = built.trader_advisor_config
    assert base_cfg is not None

    deep_ids = sorted(
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.DEEP
    )
    shallow_ids = sorted(
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.SHALLOW
    )
    sym_s1 = shallow_ids[0]

    lt_rules = bundle.rules.harbor_lighterage
    lt_stay = lt_rules.extra_stay_ticks if (lt_rules is not None and lt_rules.enabled) else 0
    lt_fee = (
        lt_rules.fee_per_deep_cargo_capacity
        if (lt_rules is not None and lt_rules.enabled)
        else Fraction(0, 1)
    )
    cfg_on = dataclasses.replace(
        base_cfg,
        liner_fleet_ratio=Fraction(2, 3),
        prefer_shallow_draft_for_feeder=True,
    )

    all_deep_intels: dict[str, CityMarketIntel] = {
        pid: capture_live_city_intel(world, pid, current_tick=world.current_tick)
        for pid in deep_ids
    }
    all_deep_dists: dict[tuple[str, str], Fraction] = {
        (a, b): world.sea_chart.shortest_route(a, b).total_distance_cells
        for a in deep_ids
        for b in deep_ids
        if a != b
    }
    all_deep_profiles = extract_port_supply_demand_profiles(
        all_deep_intels, config=cfg_on
    )
    best_pair: tuple[int, str, str] | None = None
    for a in deep_ids:
        probe_large = FleetProfile(
            fleet_id="probe_large",
            home_port_id=a,
            bound_to_home_port=True,
            current_or_dest_port_id=a,
            cargo_capacity=SYNTHETIC_CAP_TRUNK_LARGE,
            speed_cells_per_tick=SYNTHETIC_SPEED_SLOW,
            has_deep_draft_ship=True,
            deep_draft_cargo_capacity=SYNTHETIC_CAP_TRUNK_LARGE,
        )
        for b in deep_ids:
            if a == b:
                continue
            sc_probe, *_ = score_candidate_loop(
                loop_ports=(a, b),
                fleet=probe_large,
                archetype=MerchantArchetype.TRUNK_MERCHANT,
                known_intels=all_deep_intels,
                profiles=all_deep_profiles,
                distance_cells_by_pair=all_deep_dists,
                current_tick=1,
                config=cfg_on,
                shallow_port_ids=frozenset({b}),
                lighterage_extra_stay_ticks=lt_stay,
                lighterage_fee_per_deep_cap=lt_fee,
            )
            if sc_probe > 0 and (best_pair is None or sc_probe > best_pair[0]):
                best_pair = (sc_probe, a, b)
    assert best_pair is not None
    _, sym_d0, sym_d1 = best_pair
    sym_ports = (sym_d0, sym_d1, sym_s1)

    # 僅提高 sym_d0 貧民必需品庫存避免觸發母港糧荒自救，保留其餘特產貿易價差完整不失真
    d0_intel = all_deep_intels[sym_d0]
    rich_d0_stocks = dict(d0_intel.stocks_by_good)
    for gid in base_cfg.staple_good_ids:
        cur_q = rich_d0_stocks.get(gid, Quantity.zero(world.config.qty_scale))
        cons_rate = d0_intel.daily_consumption.consumption_of(gid)
        if d0_intel.true_daily_consumption is not None:
            cons_rate = max(
                cons_rate, d0_intel.true_daily_consumption.consumption_of(gid)
            )
        min_rich = Quantity.from_fraction_ceil(
            cons_rate * (base_cfg.home_staple_recovery_stock_days + Fraction(1, 1)),
            world.config.qty_scale,
        )
        if cur_q < min_rich:
            rich_d0_stocks[gid] = min_rich
    sym_intels: dict[str, CityMarketIntel] = {
        sym_d0: dataclasses.replace(d0_intel, stocks_by_good=rich_d0_stocks),
        sym_d1: all_deep_intels[sym_d1],
        sym_s1: dataclasses.replace(all_deep_intels[sym_d1], city_id=sym_s1),
    }
    base_dist = all_deep_dists[(sym_d0, sym_d1)]
    # 令 (sym_d0, sym_d1) 航距略短於 (sym_d0, sym_s1)，確保 REGIONAL_STAPLE 先挑時搶得 (sym_d0, sym_d1) 並驗證成對交換
    sym_dists: dict[tuple[str, str], Fraction] = {}
    for a in sym_ports:
        for b in sym_ports:
            if a == b:
                continue
            if {a, b} == {sym_d0, sym_d1}:
                sym_dists[(a, b)] = base_dist
            elif {a, b} == {sym_d0, sym_s1}:
                sym_dists[(a, b)] = base_dist + SYNTHETIC_DIST_NEAR
            else:
                sym_dists[(a, b)] = base_dist * SYNTHETIC_DETOUR_FACTOR

    shallow_set = frozenset({sym_s1})

    def _run_case(
        *,
        large_cap: Fraction,
        med_cap: Fraction,
        arch: MerchantArchetype,
    ) -> None:
        fl_roamer = FleetProfile(
            fleet_id="fl_shallow_fast",
            home_port_id=sym_d0,
            bound_to_home_port=True,
            current_or_dest_port_id=sym_d0,
            cargo_capacity=SYNTHETIC_CAP_ROAMER,
            speed_cells_per_tick=SYNTHETIC_SPEED_FAST,
            has_deep_draft_ship=False,
            deep_draft_cargo_capacity=Fraction(0, 1),
        )
        fl_smaller_deep = FleetProfile(
            fleet_id="fl_deep_smaller",
            home_port_id=sym_d0,
            bound_to_home_port=True,
            current_or_dest_port_id=sym_d0,
            cargo_capacity=med_cap,
            speed_cells_per_tick=SYNTHETIC_SPEED_MED,
            has_deep_draft_ship=True,
            deep_draft_cargo_capacity=med_cap,
        )
        fl_larger_deep = FleetProfile(
            fleet_id="fl_deep_larger",
            home_port_id=sym_d0,
            bound_to_home_port=True,
            current_or_dest_port_id=sym_d0,
            cargo_capacity=large_cap,
            speed_cells_per_tick=SYNTHETIC_SPEED_SLOW,
            has_deep_draft_ship=True,
            deep_draft_cargo_capacity=large_cap,
        )
        mandates = assign_guild_mandates(
            owner_key=f"dual_deep_{arch.value}_{int(large_cap)}_{int(med_cap)}",
            archetype=arch,
            home_port_id=sym_d0,
            fleets=(fl_roamer, fl_smaller_deep, fl_larger_deep),
            known_intels=sym_intels,
            distance_cells_by_pair=sym_dists,
            current_tick=1,
            config=cfg_on,
            shallow_port_ids=shallow_set,
            lighterage_extra_stay_ticks=lt_stay,
            lighterage_fee_per_deep_cap=lt_fee,
        )
        assert mandates["fl_shallow_fast"].role is MandateRole.OPPORTUNIST_ROAMER
        assert mandates["fl_deep_smaller"].role is MandateRole.STAPLE_FEEDER_LOOP
        assert mandates["fl_deep_larger"].role is MandateRole.TRUNK_TRADE_LOOP
        shallow_cnt_large = sum(
            1 for p in mandates["fl_deep_larger"].loop_ports if p in shallow_set
        )
        shallow_cnt_small = sum(
            1 for p in mandates["fl_deep_smaller"].loop_ports if p in shallow_set
        )
        assert shallow_cnt_large == 0
        assert shallow_cnt_small >= 1
        assert shallow_cnt_large < shallow_cnt_small

    for arch in (MerchantArchetype.TRUNK_MERCHANT, MerchantArchetype.REGIONAL_STAPLE):
        _run_case(
            large_cap=SYNTHETIC_CAP_TRUNK_LARGE,
            med_cap=SYNTHETIC_CAP_TRUNK_MED,
            arch=arch,
        )
        _run_case(
            large_cap=SYNTHETIC_CAP_TRUNK_MED,
            med_cap=SYNTHETIC_CAP_MED,
            arch=arch,
        )
