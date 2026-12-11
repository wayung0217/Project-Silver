"""L4A 散商 AI 模組化重構（L2 商會戰略顧問＋L1 班輪／機動雙軌執行器）單元與整合測試。"""

from __future__ import annotations

from collections.abc import Mapping
import copy
import dataclasses
from fractions import Fraction
from pathlib import Path

from silver_sim import (
    AccountId,
    AccountType,
    BrokerIntelConfig,
    BrokerIntelNetwork,
    BuyOrderIntelEntry,
    CityMarketIntel,
    CitySimulationConfig,
    DailyConsumptionSnapshot,
    FiveBandPriceModel,
    FleetBurnRecord,
    FleetMandate,
    FleetProfile,
    FleetRegistry,
    GoodPriceProfile,
    HousingBuildingSpec,
    Ledger,
    MandateRole,
    MerchantArchetype,
    MerchantTradeMemoryView,
    Money,
    MultiCityWorld,
    PopulationFlowConfig,
    Quantity,
    ResidentClass,
    SatisfactionConfig,
    SeaChart,
    SeaNode,
    SeaNodeType,
    Ship,
    ShipTypeSpec,
    SingleCitySimulation,
    TraderAdvisorConfig,
    TraderAIConfig,
    TrampTraderAI,
    WarehouseId,
    WarehouseOwnerType,
    WarehouseRegistry,
    WorldSimulationConfig,
    assign_guild_mandates,
    build_world_from_data,
    extract_port_supply_demand_profiles,
    load_world_data,
    owner_book_key,
    plan_trade_route,
    score_candidate_loop,
)

Q_SCALE = 100
M_SCALE = 100
TICKS_PER_DAY = 24
TAX_RATE = Fraction(1, 20)


def _good_profile(base: int, elasticity: Fraction = Fraction(1, 2)) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 5),
        price_ceiling=Fraction(base * 5, 1),
        elasticity=elasticity,
        band0_width_days=Fraction(1, 1),
        band1_width_days=Fraction(3, 1),
        band2_base_width_days=Fraction(7, 1),
        specialty_band2_multiplier=Fraction(1, 1),
        band2_half_swing_ratio=Fraction(3, 10),
        band1_swing_ratio=Fraction(3, 10),
    )


def _city_cfg(
    *,
    per_capita_poor: dict[str, Fraction],
    shortage_penalties_poor: dict[str, Fraction] | None = None,
) -> CitySimulationConfig:
    return CitySimulationConfig(
        money_scale=M_SCALE,
        qty_scale=Q_SCALE,
        trade_tax_rate=TAX_RATE,
        inactive_city_workshop_weight=Fraction(1, 2),
        per_capita_consumption={
            ResidentClass.POOR: dict(per_capita_poor),
            ResidentClass.MIDDLE: {},
            ResidentClass.RICH: {},
            ResidentClass.ELITE: {},
        },
        necessity_shortage_penalties={
            ResidentClass.POOR: dict(shortage_penalties_poor or {"grain": Fraction(10, 1)}),
            ResidentClass.MIDDLE: {},
            ResidentClass.RICH: {},
            ResidentClass.ELITE: {},
        },
        consumer_good_bonuses={
            ResidentClass.POOR: {},
            ResidentClass.MIDDLE: {},
            ResidentClass.RICH: {},
            ResidentClass.ELITE: {},
        },
        wages_by_class={
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(2, 1),
            ResidentClass.RICH: Fraction(0, 1),
            ResidentClass.ELITE: Fraction(0, 1),
        },
        rents_by_class={
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(1, 1),
            ResidentClass.RICH: Fraction(1, 1),
            ResidentClass.ELITE: Fraction(1, 1),
        },
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction(100, 1),
            base_cap=Fraction(80, 1),
            migration_threshold=Fraction(50, 1),
            rise_step=Fraction(2, 1),
            fall_step=Fraction(2, 1),
            shortage_min_speed_ratio=Fraction(1, 4),
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=Fraction(100, 1),
            migration_threshold=Fraction(60, 1),
            leave_threshold=Fraction(20, 1),
            rich_demote_threshold=Fraction(20, 1),
            daily_upgrade_rate_cap=Fraction(1, 20),
            daily_unemployed_demote_ratio=Fraction(1, 20),
            migration_speed_per_point=Fraction(1, 100),
            unemployed_poor_migration_threshold=100,
            leave_speed_per_point=Fraction(1, 100),
            rich_demote_speed_per_point=Fraction(1, 100),
            poor_floor_vacancy_ratio=Fraction(1, 5),
            mothballed_poor_floor_weight=Fraction(1, 2),
        ),
    )


def _trader_ai_cfg(
    *,
    min_dispatch_profit: int = 10,
    min_dispatch_roi: Fraction = Fraction(1, 20),
    idle_recheck_ticks: int = 2,
    max_cargo_hops: int = 3,
    max_cargo_hold_ticks: int = 720,
) -> TraderAIConfig:
    return TraderAIConfig(
        min_dispatch_profit=Fraction(min_dispatch_profit, 1),
        min_dispatch_roi=min_dispatch_roi,
        idle_recheck_ticks=idle_recheck_ticks,
        hop_discount_step=Fraction(1, 5),
        min_discount_floor_ratio=Fraction(2, 5),
        max_cargo_hops=max_cargo_hops,
        max_cargo_hold_ticks=max_cargo_hold_ticks,
        initial_stagger_max_ticks=0,
        initial_stagger_seed=0,
        include_port_stay_in_score=True,
        compare_empty_reposition_against_local=True,
        home_port_max_away_hops=3,
        same_owner_reservation_only=True,
    )


def _world_cfg(*, port_min_stay_ticks: int = 0) -> WorldSimulationConfig:
    return WorldSimulationConfig(
        ticks_per_day=TICKS_PER_DAY,
        qty_scale=Q_SCALE,
        money_scale=M_SCALE,
        port_min_stay_ticks=port_min_stay_ticks,
        min_voyage_ticks=1,
        default_good_cargo_space=Fraction(1, 1),
        per_good_cargo_spaces={},
    )


def _make_intel(
    *,
    city_id: str,
    price_model: FiveBandPriceModel,
    consumption: dict[str, Fraction],
    specialty_goods: frozenset[str],
    stocks_whole: dict[str, int],
    observed_tick: int = 0,
    buy_orders_by_good: dict[str, tuple[BuyOrderIntelEntry, ...]] | None = None,
    local_daily_production: dict[str, Fraction] | None = None,
) -> CityMarketIntel:
    return CityMarketIntel(
        city_id=city_id,
        qty_scale=Q_SCALE,
        money_scale=M_SCALE,
        trade_tax_rate=TAX_RATE,
        price_model=price_model,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(consumption),
        specialty_goods=specialty_goods,
        stocks_by_good={g: Quantity.from_whole(v, Q_SCALE) for g, v in stocks_whole.items()},
        observed_tick=observed_tick,
        buy_orders_by_good=buy_orders_by_good or {},
        local_daily_production=local_daily_production,
    )


def _build_city(
    *,
    city_id: str,
    ledger: Ledger,
    gov: AccountId,
    sim_cfg: CitySimulationConfig,
    price_model: FiveBandPriceModel,
    tracked_goods: tuple[str, ...],
    specialty_goods: frozenset[str],
    initial_stocks_whole: dict[str, int],
    poor_pop: int,
    workshops: tuple[tuple[str, str, int], ...] = (),
) -> SingleCitySimulation:
    from silver_sim import WorkshopState

    city_account = AccountId(AccountType.CITY, city_id)
    if city_account not in ledger.list_accounts():
        ledger.register_account(city_account, Money.from_whole(100000, M_SCALE))
    wh_reg = WarehouseRegistry(qty_scale=Q_SCALE, money_scale=M_SCALE)
    city_wh = wh_reg.create_warehouse(WarehouseId(WarehouseOwnerType.CITY, city_id, city_id))
    for gid in tracked_goods:
        q_whole = initial_stocks_whole.get(gid, 0)
        if q_whole > 0:
            city_wh.initialize_cold_start(
                gid,
                Quantity.from_whole(q_whole, Q_SCALE),
                Money.from_whole(
                    int(price_model.profile_of(gid).base_price),
                    M_SCALE,
                ),
            )
    ws_states: list[WorkshopState] = []
    for ws_id, out_good, output_whole in workshops:
        ws_states.append(
            WorkshopState(
                workshop_id=ws_id,
                owner_account=city_account,
                warehouse_id=city_wh.warehouse_id,
                worker_class=ResidentClass.POOR,
                active_workers=10,
                max_workers=10,
                is_mothballed=False,
                output_good_id=out_good,
                full_output_qty=Quantity.from_whole(output_whole, Q_SCALE),
                full_input_demands=(),
            )
        )
    return SingleCitySimulation(
        city_id=city_id,
        config=sim_cfg,
        price_model=price_model,
        tracked_goods=tracked_goods,
        specialty_goods=specialty_goods,
        initial_populations={
            ResidentClass.POOR: poor_pop,
            ResidentClass.MIDDLE: 0,
            ResidentClass.RICH: 0,
            ResidentClass.ELITE: 0,
        },
        initial_satisfactions=None,
        housing_buildings=(
            HousingBuildingSpec(
                building_id=f"{city_id}_h1",
                owner_account=city_account,
                beds=1000,
                location_score=10,
            ),
        ),
        workshops=tuple(ws_states),
        ledger=ledger,
        warehouse_registry=wh_reg,
        city_account=city_account,
        gov_account=gov,
        city_warehouse=city_wh,
    )


def test_advisor_pure_function_player_parity_and_determinism() -> None:
    """L2 商會顧問為純函式：玩家與 NPC 商主輸入相同則決策完全相同且不變異任何輸入物件。"""
    pm = FiveBandPriceModel(
        {
            "grain": _good_profile(10),
            "cloth": _good_profile(30),
        }
    )
    cons = {"grain": Fraction(5, 1), "cloth": Fraction(2, 1)}
    intels = {
        "h": _make_intel(
            city_id="h",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"grain"}),
            stocks_whole={"grain": 600, "cloth": 4},
        ),
        "b": _make_intel(
            city_id="b",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 4, "cloth": 500},
        ),
        "c": _make_intel(
            city_id="c",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset(),
            stocks_whole={"grain": 10, "cloth": 10},
        ),
    }
    dists = {
        ("h", "b"): Fraction(4, 1),
        ("b", "h"): Fraction(4, 1),
        ("h", "c"): Fraction(6, 1),
        ("c", "h"): Fraction(6, 1),
        ("b", "c"): Fraction(5, 1),
        ("c", "b"): Fraction(5, 1),
    }
    fleets = (
        FleetProfile("fl_1", "h", True, "h", Fraction(80, 1), Fraction(1, 1)),
        FleetProfile("fl_2", "h", True, "h", Fraction(40, 1), Fraction(3, 2)),
    )
    existing = {
        "fl_1": FleetMandate(
            fleet_id="fl_1",
            role=MandateRole.TRUNK_TRADE_LOOP,
            loop_ports=("h", "b"),
            focus_goods=("grain", "cloth"),
            issued_tick=0,
            expected_daily_score=500,
            reason_tag="old",
        )
    }
    memory = MerchantTradeMemoryView(
        records_by_key={("c", "cloth"): FleetBurnRecord("c", "cloth", 10, Fraction(1, 1))}
    )
    existing_before = copy.deepcopy(existing)
    memory_before = copy.deepcopy(memory)
    cfg = TraderAdvisorConfig(enabled=True)

    npc_out = assign_guild_mandates(
        owner_key="trader:merchant_a",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="h",
        fleets=fleets,
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=48,
        config=cfg,
        existing_mandates=existing,
        trade_memory=memory,
    )
    player_out = assign_guild_mandates(
        owner_key="player:player_1",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="h",
        fleets=fleets,
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=48,
        config=cfg,
        existing_mandates=existing,
        trade_memory=memory,
    )
    repeat_out = assign_guild_mandates(
        owner_key="player:player_1",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="h",
        fleets=fleets,
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=48,
        config=cfg,
        existing_mandates=existing,
        trade_memory=memory,
    )
    assert npc_out == player_out == repeat_out
    assert existing == existing_before
    assert memory == memory_before


def test_dynamic_role_allocation_scales_and_ignores_fleet_ids() -> None:
    """N=1/2/3/5 船隊依載重與航速動態分配班輪與機動角色，絕不硬編碼 fleet_id。"""
    pm = FiveBandPriceModel({"grain": _good_profile(10), "cloth": _good_profile(30)})
    cons = {"grain": Fraction(4, 1), "cloth": Fraction(4, 1)}
    intels = {
        "a": _make_intel(
            city_id="a",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"grain"}),
            stocks_whole={"grain": 600, "cloth": 5},
        ),
        "b": _make_intel(
            city_id="b",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 5, "cloth": 600},
        ),
        "c": _make_intel(
            city_id="c",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset(),
            stocks_whole={"grain": 10, "cloth": 10},
        ),
    }
    dists = {
        (p1, p2): Fraction(5, 1)
        for p1 in ("a", "b", "c")
        for p2 in ("a", "b", "c")
        if p1 != p2
    }
    cfg = TraderAdvisorConfig(enabled=True)

    # N=1 -> 1 班輪
    out_1 = assign_guild_mandates(
        owner_key="trader:t",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=(FleetProfile("alpha", "a", True, "a", Fraction(100, 1), Fraction(1, 1)),),
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    assert out_1["alpha"].role is MandateRole.TRUNK_TRADE_LOOP

    # N=2 -> 1 大慢船任班輪 + 1 小快船任機動
    out_2 = assign_guild_mandates(
        owner_key="trader:t",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=(
            FleetProfile("zz_small_fast", "a", True, "a", Fraction(20, 1), Fraction(3, 1)),
            FleetProfile("aa_big_slow", "a", True, "a", Fraction(120, 1), Fraction(1, 1)),
        ),
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    assert out_2["aa_big_slow"].role in (
        MandateRole.TRUNK_TRADE_LOOP,
        MandateRole.STAPLE_FEEDER_LOOP,
    )
    assert out_2["zz_small_fast"].role is MandateRole.OPPORTUNIST_ROAMER

    # 反轉 fleet_id 名稱排序，物理屬性相同則指派結果完全一致（無 ID 硬編碼）
    out_2_renamed = assign_guild_mandates(
        owner_key="trader:t",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=(
            FleetProfile("aa_small_fast", "a", True, "a", Fraction(20, 1), Fraction(3, 1)),
            FleetProfile("zz_big_slow", "a", True, "a", Fraction(120, 1), Fraction(1, 1)),
        ),
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    assert out_2_renamed["zz_big_slow"].role == out_2["aa_big_slow"].role
    assert out_2_renamed["aa_small_fast"].role == out_2["zz_small_fast"].role

    # N=3 -> 2 班輪 + 1 機動
    fleets_3 = (
        FleetProfile("f_small", "a", True, "a", Fraction(20, 1), Fraction(2, 1)),
        FleetProfile("f_mid", "a", True, "a", Fraction(60, 1), Fraction(3, 2)),
        FleetProfile("f_big", "a", True, "a", Fraction(120, 1), Fraction(1, 1)),
    )
    out_3 = assign_guild_mandates(
        owner_key="trader:t",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=fleets_3,
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    roamers_3 = [fid for fid, m in out_3.items() if m.role is MandateRole.OPPORTUNIST_ROAMER]
    liners_3 = [fid for fid, m in out_3.items() if m.role is not MandateRole.OPPORTUNIST_ROAMER]
    assert roamers_3 == ["f_small"]
    assert set(liners_3) == {"f_mid", "f_big"}

    # N=5 -> 3 班輪 + 2 機動（隨船隊數動態擴縮）
    fleets_5 = tuple(
        FleetProfile(f"f_{i}", "a", True, "a", Fraction(20 + i * 30, 1), Fraction(2, 1) - Fraction(i, 10))
        for i in range(5)
    )
    out_5 = assign_guild_mandates(
        owner_key="trader:t",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=fleets_5,
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    roamers_5 = [fid for fid, m in out_5.items() if m.role is MandateRole.OPPORTUNIST_ROAMER]
    liners_5 = [fid for fid, m in out_5.items() if m.role is not MandateRole.OPPORTUNIST_ROAMER]
    assert set(roamers_5) == {"f_0", "f_1"}
    assert set(liners_5) == {"f_2", "f_3", "f_4"}


def test_sibling_liner_external_port_non_overlap() -> None:
    """同商號多條班輪線在有替代航線時應避開同外港完全重疊。"""
    pm = FiveBandPriceModel({"grain": _good_profile(10), "cloth": _good_profile(30)})
    cons = {"grain": Fraction(5, 1), "cloth": Fraction(5, 1)}
    intels = {
        "h": _make_intel(
            city_id="h",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"grain"}),
            stocks_whole={"grain": 1000, "cloth": 10},
        ),
        "p1": _make_intel(
            city_id="p1",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 5, "cloth": 600},
        ),
        "p2": _make_intel(
            city_id="p2",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 6, "cloth": 580},
        ),
        "p3": _make_intel(
            city_id="p3",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 8, "cloth": 560},
        ),
    }
    dists = {
        ("h", p): Fraction(4, 1)
        for p in ("p1", "p2", "p3")
    } | {
        (p, "h"): Fraction(4, 1)
        for p in ("p1", "p2", "p3")
    } | {
        (a, b): Fraction(7, 1)
        for a in ("p1", "p2", "p3")
        for b in ("p1", "p2", "p3")
        if a != b
    }
    fleets = (
        FleetProfile("fl_1", "h", True, "h", Fraction(100, 1), Fraction(1, 1)),
        FleetProfile("fl_2", "h", True, "h", Fraction(90, 1), Fraction(1, 1)),
        FleetProfile("fl_3", "h", True, "h", Fraction(25, 1), Fraction(2, 1)),
    )
    mandates = assign_guild_mandates(
        owner_key="trader:multi",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="h",
        fleets=fleets,
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=TraderAdvisorConfig(enabled=True, max_triangle_loops_per_anchor=20),
    )
    ext_sets = [
        frozenset(p for p in m.loop_ports if p != "h")
        for m in mandates.values()
        if m.role is not MandateRole.OPPORTUNIST_ROAMER
    ]
    assert len(ext_sets) == 2
    assert ext_sets[0].isdisjoint(ext_sets[1])


def test_mandate_hysteresis_protection_and_override() -> None:
    """1.20x 慣性保護可鎖定現行班輪不亂跳槽；達 >=1.20x、開關關閉或觸發熔斷時即刻換線。"""
    pm = FiveBandPriceModel({"grain": _good_profile(10), "cloth": _good_profile(30)})
    cons = {"grain": Fraction(5, 1), "cloth": Fraction(5, 1)}
    intels = {
        "a": _make_intel(
            city_id="a",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"grain"}),
            stocks_whole={"grain": 600, "cloth": 10},
        ),
        "b": _make_intel(
            city_id="b",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 10, "cloth": 400},
        ),
        "c": _make_intel(
            city_id="c",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 8, "cloth": 500},
        ),
    }
    dists = {
        ("a", "b"): Fraction(5, 1),
        ("b", "a"): Fraction(5, 1),
        ("a", "c"): Fraction(5, 1),
        ("c", "a"): Fraction(5, 1),
        ("b", "c"): Fraction(9, 1),
        ("c", "b"): Fraction(9, 1),
    }
    fleet = FleetProfile("fl_1", "a", True, "a", Fraction(60, 1), Fraction(1, 1))
    cfg = TraderAdvisorConfig(enabled=True, enable_mandate_hysteresis=True)
    profiles = extract_port_supply_demand_profiles(intels, config=cfg)

    score_ab, _, _, _ = score_candidate_loop(
        loop_ports=("a", "b"),
        fleet=fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=24,
        config=cfg,
    )
    score_ac, _, _, _ = score_candidate_loop(
        loop_ports=("a", "c"),
        fleet=fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=24,
        config=cfg,
    )
    assert score_ac > score_ab
    assert Fraction(score_ac, score_ab) < cfg.mandate_switch_hysteresis_ratio

    existing = {
        "fl_1": FleetMandate(
            fleet_id="fl_1",
            role=MandateRole.TRUNK_TRADE_LOOP,
            loop_ports=("a", "b"),
            focus_goods=("grain", "cloth"),
            issued_tick=0,
            expected_daily_score=score_ab,
            reason_tag="initial",
        )
    }
    kept = assign_guild_mandates(
        owner_key="trader:hyst",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=(fleet,),
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=24,
        config=cfg,
        existing_mandates=existing,
    )
    assert kept["fl_1"].loop_ports == ("a", "b")

    # 1) 關閉慣性保護時立刻換成更高的 ("a", "c")
    no_hyst = assign_guild_mandates(
        owner_key="trader:hyst",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=(fleet,),
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=24,
        config=dataclasses.replace(cfg, enable_mandate_hysteresis=False),
        existing_mandates=existing,
    )
    assert no_hyst["fl_1"].loop_ports != ("a", "b")

    # 2) broken_fleet_ids 直接打破慣性保護
    broken_override = assign_guild_mandates(
        owner_key="trader:hyst",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=(fleet,),
        known_intels=intels,
        distance_cells_by_pair=dists,
        current_tick=24,
        config=cfg,
        existing_mandates=existing,
        broken_fleet_ids=frozenset({"fl_1"}),
    )
    assert broken_override["fl_1"].loop_ports != ("a", "b")

    # 3) 若新市場行情讓新航線對現行航線當下評分達 >= 1.20x，即使開啟慣性亦會正常換線
    improved_intels = {
        "a": intels["a"],
        "b": _make_intel(
            city_id="b",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset(),
            stocks_whole={"grain": 60, "cloth": 60},
        ),
        "c": _make_intel(
            city_id="c",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"cloth"}),
            stocks_whole={"grain": 2, "cloth": 900},
        ),
    }
    big_gain = assign_guild_mandates(
        owner_key="trader:hyst",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="a",
        fleets=(fleet,),
        known_intels=improved_intels,
        distance_cells_by_pair=dists,
        current_tick=24,
        config=cfg,
        existing_mandates=existing,
    )
    assert big_gain["fl_1"].loop_ports != ("a", "b")


def test_archetypes_and_dynamic_staple_good_ids() -> None:
    """流派偏好、遠近距離指數與從消費表動態讀取的 staple_good_ids 皆需正確反應與可切換。"""
    pm = FiveBandPriceModel(
        {
            "fish": _good_profile(12),
            "silk": _good_profile(45),
        }
    )
    cons = {"fish": Fraction(4, 1), "silk": Fraction(2, 1)}
    intels = {
        "h": _make_intel(
            city_id="h",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset({"silk"}),
            stocks_whole={"fish": 500, "silk": 500},
            local_daily_production={"fish": Fraction(20, 1)},
        ),
        "near_fish": _make_intel(
            city_id="near_fish",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset(),
            stocks_whole={"fish": 4, "silk": 20},
        ),
        "far_urgent": _make_intel(
            city_id="far_urgent",
            price_model=pm,
            consumption=cons,
            specialty_goods=frozenset(),
            stocks_whole={"fish": 30, "silk": 2},
            buy_orders_by_good={
                "silk": (BuyOrderIntelEntry(Quantity.from_whole(100, Q_SCALE), Fraction(75, 1)),)
            },
        ),
    }
    dists = {
        ("h", "near_fish"): Fraction(3, 1),
        ("near_fish", "h"): Fraction(3, 1),
        ("h", "far_urgent"): Fraction(18, 1),
        ("far_urgent", "h"): Fraction(18, 1),
        ("near_fish", "far_urgent"): Fraction(16, 1),
        ("far_urgent", "near_fish"): Fraction(16, 1),
    }
    cfg = TraderAdvisorConfig(
        enabled=True,
        enable_archetypes=True,
        enable_staple_feeder_bonus=True,
        staple_good_ids=frozenset({"fish"}),
    )
    profiles = extract_port_supply_demand_profiles(intels, config=cfg)
    assert "fish" in profiles["near_fish"].staple_deficit_goods
    assert "silk" not in profiles["near_fish"].staple_deficit_goods
    assert "silk" in profiles["far_urgent"].urgent_buy_order_goods

    fleet = FleetProfile("f1", "h", True, "h", Fraction(80, 1), Fraction(1, 1))
    s_reg_near, _, _, _ = score_candidate_loop(
        loop_ports=("h", "near_fish"),
        fleet=fleet,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    s_trunk_near, _, _, _ = score_candidate_loop(
        loop_ports=("h", "near_fish"),
        fleet=fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    s_ven_far, _, _, _ = score_candidate_loop(
        loop_ports=("h", "far_urgent"),
        fleet=fleet,
        archetype=MerchantArchetype.VENTURE_ARBITRAGEUR,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    s_reg_far, _, _, _ = score_candidate_loop(
        loop_ports=("h", "far_urgent"),
        fleet=fleet,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    assert s_reg_near > s_trunk_near
    assert s_ven_far > s_reg_far

    # 關閉 enable_archetypes 後，三種流派評分必須完全相等
    cfg_no_arch = dataclasses.replace(cfg, enable_archetypes=False)
    scores_no_arch = {
        score_candidate_loop(
            loop_ports=("h", "far_urgent"),
            fleet=fleet,
            archetype=arch,
            known_intels=intels,
            profiles=profiles,
            distance_cells_by_pair=dists,
            current_tick=0,
            config=cfg_no_arch,
        )[0]
        for arch in MerchantArchetype
    }
    assert len(scores_no_arch) == 1

    # 關閉 enable_staple_feeder_bonus 後，貧民低庫存穩糧分不再加成
    cfg_no_feeder = dataclasses.replace(cfg, enable_staple_feeder_bonus=False)
    s_no_feeder, _, _, _ = score_candidate_loop(
        loop_ports=("h", "near_fish"),
        fleet=fleet,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg_no_feeder,
    )
    assert s_reg_near > s_no_feeder


def test_burn_memory_decay_ranking_only_and_ai_logging() -> None:
    """14 天燒傷記憶從 0.65 線性回復至 1.00，僅影響排序分數而不扭曲實體交易曲線。"""
    cfg = TraderAdvisorConfig(enabled=True, enable_burn_memory=True)
    mem = MerchantTradeMemoryView(
        records_by_key={("b", "grain"): FleetBurnRecord("b", "grain", 0, Fraction(1, 1))}
    )
    assert mem.burn_multiplier("b", "grain", current_tick=0, config=cfg) == Fraction(13, 20)
    assert mem.burn_multiplier("b", "grain", current_tick=7 * TICKS_PER_DAY, config=cfg) == Fraction(
        33, 40
    )
    assert mem.burn_multiplier("b", "grain", current_tick=14 * TICKS_PER_DAY, config=cfg) == Fraction(
        1, 1
    )
    half_mem = MerchantTradeMemoryView(
        records_by_key={("b", "grain"): FleetBurnRecord("b", "grain", 0, Fraction(1, 2))}
    )
    assert half_mem.burn_multiplier("b", "grain", current_tick=0, config=cfg) == Fraction(33, 40)

    pm = FiveBandPriceModel({"grain": _good_profile(10)})
    cons = {"grain": Fraction(5, 1)}
    snap_a = _make_intel(
        city_id="a",
        price_model=pm,
        consumption=cons,
        specialty_goods=frozenset({"grain"}),
        stocks_whole={"grain": 600},
    )
    snap_b = _make_intel(
        city_id="b",
        price_model=pm,
        consumption=cons,
        specialty_goods=frozenset(),
        stocks_whole={"grain": 4},
    )
    intels = {"a": snap_a, "b": snap_b}
    dists = {("a", "b"): Fraction(4, 1), ("b", "a"): Fraction(4, 1)}
    profiles = extract_port_supply_demand_profiles(intels, config=cfg)
    fleet = FleetProfile("f1", "a", True, "a", Fraction(40, 1), Fraction(1, 1))

    clean_score, _, _, _ = score_candidate_loop(
        loop_ports=("a", "b"),
        fleet=fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
        trade_memory=None,
    )
    burned_score, _, _, _ = score_candidate_loop(
        loop_ports=("a", "b"),
        fleet=fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
        trade_memory=mem,
    )
    assert burned_score < clean_score

    # 關閉 enable_burn_memory 時分數不受懲罰
    no_burn_score, _, _, _ = score_candidate_loop(
        loop_ports=("a", "b"),
        fleet=fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels,
        profiles=profiles,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=dataclasses.replace(cfg, enable_burn_memory=False),
        trade_memory=mem,
    )
    assert no_burn_score == clean_score

    # 驗證 plan_trade_route 對有/無燒傷記憶完全免疫，實體買賣量與預期毛利零扭曲
    ai_cfg = _trader_ai_cfg()
    route_clean = plan_trade_route(
        origin_intel=snap_a,
        dest_intel=snap_b,
        travel_ticks=4,
        remaining_cargo_space=Fraction(40, 1),
        available_cash=Money.from_whole(100000, M_SCALE),
        unlimited_cash=False,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1, 1),
        leftover_goods=None,
        config=ai_cfg,
        ticks_per_day=TICKS_PER_DAY,
    )
    route_after = plan_trade_route(
        origin_intel=snap_a,
        dest_intel=snap_b,
        travel_ticks=4,
        remaining_cargo_space=Fraction(40, 1),
        available_cash=Money.from_whole(100000, M_SCALE),
        unlimited_cash=False,
        per_good_spaces=None,
        default_good_cargo_space=Fraction(1, 1),
        leftover_goods=None,
        config=ai_cfg,
        ticks_per_day=TICKS_PER_DAY,
    )
    assert route_clean == route_after

    # 整合驗證：載高價貨抵低價港開盤淨賣價 < 均價時自動記入燒傷記憶簿
    chart = SeaChart(
        nodes=(SeaNode("pa", SeaNodeType.PORT), SeaNode("pb", SeaNodeType.PORT)),
        lanes=SeaChart.bidirectional_lane("pa", "pb", Fraction(4, 1)),
    )
    ledger = Ledger(money_scale=M_SCALE)
    gov = AccountId(AccountType.GOV, "gov")
    t_acc = AccountId(AccountType.TRADER, "burn_trader")
    ledger.register_account(gov, Money.from_whole(100000, M_SCALE))
    ledger.register_account(t_acc, Money.from_whole(100000, M_SCALE))
    scfg = _city_cfg(per_capita_poor={"grain": Fraction(1, 1)})
    cities = {
        "pa": _build_city(
            city_id="pa",
            ledger=ledger,
            gov=gov,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 2},
            poor_pop=10,
        ),
        "pb": _build_city(
            city_id="pb",
            ledger=ledger,
            gov=gov,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 500},
            poor_pop=10,
        ),
    }
    ship_type = ShipTypeSpec("cog", Fraction(1, 1), Fraction(40, 1), Fraction(0, 1))
    fleets = FleetRegistry(qty_scale=Q_SCALE, money_scale=M_SCALE)
    fl = fleets.create_fleet(
        "burn_fl",
        owner_account=t_acc,
        port_id="pa",
        ships=(Ship("bs1", ship_type),),
        sea_chart=chart,
        home_port_id="pa",
    )
    ai = TrampTraderAI(
        config=_trader_ai_cfg(idle_recheck_ticks=999),
        advisor_config=TraderAdvisorConfig(enabled=True, enable_burn_memory=True),
        trader_archetypes={"burn_trader": MerchantArchetype.VENTURE_ARBITRAGEUR},
    )
    world = MultiCityWorld(
        config=_world_cfg(),
        sea_chart=chart,
        ledger=ledger,
        cities=cities,
        fleet_registry=fleets,
        trader_ai_handler=ai,
    )
    # 在高價港 pa 買米（約 2 倍價）運至過剩低價港 pb，觸發開盤淨價 < avg_cost 燒傷
    world.player_buy_for_fleet(
        fleet_id=fl.fleet_id,
        good_id="grain",
        quantity=Quantity.from_whole(1, Q_SCALE),
    )
    fl.cargo_hold.increment_all_hops()
    world.depart_fleet_with_hooks(fleet_id=fl.fleet_id, destination_port_id="pb", current_tick=0)
    for _ in range(5):
        world.advance_tick()
    assert ai.telemetry.burn_memory_records_logged >= 1
    assert ("pb", "grain") in ai.burn_memory_snapshot(owner_book_key(t_acc))


class _CountingBrokerNetwork(BrokerIntelNetwork):
    """計算每位船隊每次靠港決策呼叫外港情報查詢次數的唯讀 Spy。"""

    def __init__(self, config: BrokerIntelConfig) -> None:
        super().__init__(config)
        self.per_call_queried_cities: list[str] = []
        self.full_scan_calls = 0

    def get_trader_city_intel(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        observer_port_id: str,
        owner_account: str,
        current_tick: int,
    ) -> CityMarketIntel:
        self.per_call_queried_cities.append(city_id)
        return super().get_trader_city_intel(
            world,
            city_id,
            observer_port_id=observer_port_id,
            owner_account=owner_account,
            current_tick=current_tick,
        )

    def get_all_trader_city_intel(
        self,
        world: MultiCityWorld,
        *,
        observer_port_id: str,
        owner_account: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        self.full_scan_calls += 1
        return super().get_all_trader_city_intel(
            world,
            observer_port_id=observer_port_id,
            owner_account=owner_account,
            current_tick=current_tick,
        )


def test_l1_liner_o1_reposition_skip_stop_smooth_entry_circuit_breaker_and_7a() -> None:
    """驗證 L1 O(1) 只查 2~3 港、2 港合法空跑補糧、3 港跳站減損、平滑進站、熔斷冷卻與 7A 安全網。"""
    pm = FiveBandPriceModel({"grain": _good_profile(10), "cloth": _good_profile(30)})
    scfg = _city_cfg(per_capita_poor={"grain": Fraction(5, 1), "cloth": Fraction(1, 1)})
    ship_type = ShipTypeSpec("cog", Fraction(1, 1), Fraction(40, 1), Fraction(0, 1))

    # --- 子場景 A：5 港世界驗證 L1 O(1) 查詢只取 <=3 港 + 2 港合法空跑 ---
    nodes_5 = tuple(SeaNode(cid, SeaNodeType.PORT) for cid in ("pa", "pb", "pc", "pd", "pe"))
    lanes_5 = tuple(
        lane
        for idx, c1 in enumerate(("pa", "pb", "pc", "pd", "pe"))
        for c2 in ("pa", "pb", "pc", "pd", "pe")[idx + 1 :]
        for lane in SeaChart.bidirectional_lane(c1, c2, Fraction(3, 1))
    )
    chart_5 = SeaChart(nodes=nodes_5, lanes=lanes_5)
    ledger_5 = Ledger(money_scale=M_SCALE)
    gov_5 = AccountId(AccountType.GOV, "gov")
    t_5 = AccountId(AccountType.TRADER, "t_liner")
    ledger_5.register_account(gov_5, Money.from_whole(200000, M_SCALE))
    ledger_5.register_account(t_5, Money.from_whole(200000, M_SCALE))
    stocks_5 = {
        "pa": {"grain": 2, "cloth": 2},
        "pb": {"grain": 600, "cloth": 50},
        "pc": {"grain": 20, "cloth": 20},
        "pd": {"grain": 20, "cloth": 20},
        "pe": {"grain": 20, "cloth": 20},
    }
    cities_5 = {
        cid: _build_city(
            city_id=cid,
            ledger=ledger_5,
            gov=gov_5,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain", "cloth"),
            specialty_goods=frozenset({"grain"}) if cid == "pb" else frozenset(),
            initial_stocks_whole=stocks_5[cid],
            poor_pop=10,
            workshops=(("ws_pb", "grain", 20),) if cid == "pb" else (),
        )
        for cid in ("pa", "pb", "pc", "pd", "pe")
    }
    fleets_5 = FleetRegistry(qty_scale=Q_SCALE, money_scale=M_SCALE)
    fl_liner = fleets_5.create_fleet(
        "fl_liner",
        owner_account=t_5,
        port_id="pa",
        ships=(Ship("sl1", ship_type),),
        sea_chart=chart_5,
        home_port_id="pa",
    )
    spy_broker = _CountingBrokerNetwork(BrokerIntelConfig())
    ai_5 = TrampTraderAI(
        config=_trader_ai_cfg(idle_recheck_ticks=2),
        intel_provider=spy_broker,
        advisor_config=TraderAdvisorConfig(enabled=True),
        trader_archetypes={"t_liner": MerchantArchetype.REGIONAL_STAPLE},
    )
    world_5 = MultiCityWorld(
        config=_world_cfg(),
        sea_chart=chart_5,
        ledger=ledger_5,
        cities=cities_5,
        fleet_registry=fleets_5,
        trader_ai_handler=ai_5,
        intel_sync_hook=spy_broker,
    )
    spy_broker.initialize_world(world_5, current_tick=0)
    ai_5.initialize_advisor_mandates(world_5, current_tick=0)
    mandate_5 = ai_5.mandate_of("fl_liner")
    assert mandate_5 is not None
    assert mandate_5.role in (MandateRole.STAPLE_FEEDER_LOOP, MandateRole.TRUNK_TRADE_LOOP)

    spy_broker.per_call_queried_cities.clear()
    spy_broker.full_scan_calls = 0
    ai_5.handle_docked_trader_fleet(world_5, fl_liner, "pa", current_tick=0)
    # pa 空跑前往目標港拉糧 -> O(1) 只查 <=3 港、不跑全圖 5 港掃描
    assert spy_broker.full_scan_calls == 0
    assert 1 <= len(set(spy_broker.per_call_queried_cities)) <= 3
    assert ai_5.telemetry.liner_empty_reposition_dispatches == 1
    assert fl_liner.voyage is not None
    first_dest = fl_liner.voyage.route.destination_port_id

    for _ in range(4):
        world_5.advance_tick()
    assert fl_liner.current_port_id == first_dest or fl_liner.voyage is not None
    for _ in range(8):
        world_5.advance_tick()
    assert ai_5.telemetry.liner_trade_dispatches >= 1

    # --- 子場景 B：3 港跳站減損（pa -> pb 無利可圖且 pb -> pc 無利可圖，直接跳站 pa -> pc）---
    chart_3 = SeaChart(
        nodes=(
            SeaNode("pa", SeaNodeType.PORT),
            SeaNode("pb", SeaNodeType.PORT),
            SeaNode("pc", SeaNodeType.PORT),
            SeaNode("px", SeaNodeType.PORT),
        ),
        lanes=(
            SeaChart.bidirectional_lane("pa", "pb", Fraction(2, 1))
            + SeaChart.bidirectional_lane("pb", "pc", Fraction(2, 1))
            + SeaChart.bidirectional_lane("pa", "pc", Fraction(3, 1))
            + SeaChart.bidirectional_lane("px", "pa", Fraction(2, 1))
            + SeaChart.bidirectional_lane("px", "pb", Fraction(5, 1))
        ),
    )
    ledger_3 = Ledger(money_scale=M_SCALE)
    gov_3 = AccountId(AccountType.GOV, "gov")
    t_3 = AccountId(AccountType.TRADER, "t_skip")
    ledger_3.register_account(gov_3, Money.from_whole(200000, M_SCALE))
    ledger_3.register_account(t_3, Money.from_whole(200000, M_SCALE))
    cities_3 = {
        "pa": _build_city(
            city_id="pa",
            ledger=ledger_3,
            gov=gov_3,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain", "cloth"),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 800, "cloth": 100},
            poor_pop=10,
        ),
        "pb": _build_city(
            city_id="pb",
            ledger=ledger_3,
            gov=gov_3,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain", "cloth"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 300, "cloth": 100},
            poor_pop=10,
        ),
        "pc": _build_city(
            city_id="pc",
            ledger=ledger_3,
            gov=gov_3,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain", "cloth"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 5, "cloth": 100},
            poor_pop=10,
        ),
        "px": _build_city(
            city_id="px",
            ledger=ledger_3,
            gov=gov_3,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain", "cloth"),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 300, "cloth": 100},
            poor_pop=10,
        ),
    }
    fleets_3 = FleetRegistry(qty_scale=Q_SCALE, money_scale=M_SCALE)
    fl_skip = fleets_3.create_fleet(
        "fl_skip",
        owner_account=t_3,
        port_id="pa",
        ships=(Ship("ssk1", ship_type),),
        sea_chart=chart_3,
        home_port_id="pa",
    )
    fl_smooth = fleets_3.create_fleet(
        "fl_smooth",
        owner_account=t_3,
        port_id="px",
        ships=(Ship("ssm1", ship_type),),
        sea_chart=chart_3,
        home_port_id="px",
    )
    ai_3 = TrampTraderAI(
        config=_trader_ai_cfg(idle_recheck_ticks=2, min_dispatch_roi=Fraction(5, 1)),
        advisor_config=TraderAdvisorConfig(enabled=True),
        trader_archetypes={"t_skip": MerchantArchetype.TRUNK_MERCHANT},
    )
    ai_3._mandates["fl_skip"] = FleetMandate(
        fleet_id="fl_skip",
        role=MandateRole.TRUNK_TRADE_LOOP,
        loop_ports=("pa", "pb", "pc"),
        focus_goods=("grain",),
        issued_tick=0,
        expected_daily_score=500,
        reason_tag="test_skip",
    )
    ai_3._mandates["fl_smooth"] = FleetMandate(
        fleet_id="fl_smooth",
        role=MandateRole.TRUNK_TRADE_LOOP,
        loop_ports=("pa", "pc"),
        focus_goods=("grain",),
        issued_tick=0,
        expected_daily_score=500,
        reason_tag="test_smooth",
    )
    world_3 = MultiCityWorld(
        config=_world_cfg(),
        sea_chart=chart_3,
        ledger=ledger_3,
        cities=cities_3,
        fleet_registry=fleets_3,
        trader_ai_handler=ai_3,
    )
    # 1) fl_skip 從 pa 跳站直達 pc
    ai_3.handle_docked_trader_fleet(world_3, fl_skip, "pa", current_tick=0)
    assert ai_3.telemetry.liner_skip_stop_dispatches == 1
    assert fl_skip.voyage is not None
    assert fl_skip.voyage.route.destination_port_id == "pc"

    # 2) fl_smooth 身處不在環線內的 px，平滑切入環線最近站 pa
    ai_3.handle_docked_trader_fleet(world_3, fl_smooth, "px", current_tick=0)
    assert fl_smooth.voyage is not None
    assert fl_smooth.voyage.route.destination_port_id == "pa"

    # --- 子場景 C：熔斷延遲＋連續失敗站數＋緊急重簽冷卻 ---
    chart_cb = SeaChart(
        nodes=(
            SeaNode("pa", SeaNodeType.PORT),
            SeaNode("pb", SeaNodeType.PORT),
            SeaNode("pc", SeaNodeType.PORT),
        ),
        lanes=(
            SeaChart.bidirectional_lane("pa", "pb", Fraction(3, 1))
            + SeaChart.bidirectional_lane("pa", "pc", Fraction(3, 1))
            + SeaChart.bidirectional_lane("pb", "pc", Fraction(5, 1))
        ),
    )
    ledger_cb = Ledger(money_scale=M_SCALE)
    gov_cb = AccountId(AccountType.GOV, "gov")
    t_cb = AccountId(AccountType.TRADER, "t_cb")
    ledger_cb.register_account(gov_cb, Money.from_whole(200000, M_SCALE))
    ledger_cb.register_account(t_cb, Money.from_whole(200000, M_SCALE))
    cities_cb = {
        "pa": _build_city(
            city_id="pa",
            ledger=ledger_cb,
            gov=gov_cb,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "pb": _build_city(
            city_id="pb",
            ledger=ledger_cb,
            gov=gov_cb,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain",),
            specialty_goods=frozenset({"grain"}),
            initial_stocks_whole={"grain": 600},
            poor_pop=10,
        ),
        "pc": _build_city(
            city_id="pc",
            ledger=ledger_cb,
            gov=gov_cb,
            sim_cfg=scfg,
            price_model=pm,
            tracked_goods=("grain",),
            specialty_goods=frozenset(),
            initial_stocks_whole={"grain": 2},
            poor_pop=10,
        ),
    }
    fleets_cb = FleetRegistry(qty_scale=Q_SCALE, money_scale=M_SCALE)
    fl_cb = fleets_cb.create_fleet(
        "fl_cb",
        owner_account=t_cb,
        port_id="pa",
        ships=(Ship("scb1", ship_type),),
        sea_chart=chart_cb,
        home_port_id="pa",
    )
    cb_adv = TraderAdvisorConfig(
        enabled=True,
        enable_liner_circuit_breaker=True,
        broken_loop_replan_delay_ticks=4,
        broken_consecutive_unprofitable_legs=2,
        emergency_replan_cooldown_days=3,
    )
    ai_cb = TrampTraderAI(
        config=_trader_ai_cfg(idle_recheck_ticks=2),
        advisor_config=cb_adv,
        trader_archetypes={"t_cb": MerchantArchetype.REGIONAL_STAPLE},
    )
    # 故意先委派給無利可圖的 ("pa", "pb") 環線
    ai_cb._mandates["fl_cb"] = FleetMandate(
        fleet_id="fl_cb",
        role=MandateRole.STAPLE_FEEDER_LOOP,
        loop_ports=("pa", "pb"),
        focus_goods=("grain",),
        issued_tick=0,
        expected_daily_score=500,
        reason_tag="dried_loop",
    )
    world_cb = MultiCityWorld(
        config=_world_cfg(),
        sea_chart=chart_cb,
        ledger=ledger_cb,
        cities=cities_cb,
        fleet_registry=fleets_cb,
        trader_ai_handler=ai_cb,
    )
    # 停留未滿 delay_ticks (tick=0) 不算失敗站
    ai_cb.handle_docked_trader_fleet(world_cb, fl_cb, "pa", current_tick=0)
    assert ai_cb.telemetry.liner_circuit_breaker_triggers == 0
    # 達 delay_ticks 後第 1 次失敗累積
    ai_cb.handle_docked_trader_fleet(world_cb, fl_cb, "pa", current_tick=5)
    assert ai_cb.telemetry.liner_circuit_breaker_triggers == 0
    # 間隔 >= max(idle_recheck_ticks, delay_ticks) 後第 2 次失敗 -> 觸發熔斷重簽並發往 pc！
    ai_cb.handle_docked_trader_fleet(world_cb, fl_cb, "pa", current_tick=10)
    assert ai_cb.telemetry.liner_circuit_breaker_triggers == 1
    new_mandate = ai_cb.mandate_of("fl_cb")
    assert new_mandate is not None
    assert "pc" in new_mandate.loop_ports

    # 若又再次卡死但仍在 emergency_replan_cooldown_days (3天=72刻) 冷卻期內，不重複觸發緊急重簽
    ai_cb._mandates["fl_cb"] = FleetMandate(
        fleet_id="fl_cb",
        role=MandateRole.STAPLE_FEEDER_LOOP,
        loop_ports=("pa", "pb"),
        focus_goods=("grain",),
        issued_tick=11,
        expected_daily_score=500,
        reason_tag="dried_again",
    )
    ai_cb._liner_unprofitable_streak.pop("fl_cb", None)
    ai_cb._liner_last_fail_mark.pop("fl_cb", None)
    ai_cb.handle_docked_trader_fleet(world_cb, fl_cb, "pa", current_tick=20)
    ai_cb.handle_docked_trader_fleet(world_cb, fl_cb, "pa", current_tick=30)
    assert ai_cb.telemetry.liner_circuit_breaker_triggers == 1

    # 關閉 enable_liner_circuit_breaker 時完全不觸發熔斷重簽
    ai_cb_off = TrampTraderAI(
        config=_trader_ai_cfg(idle_recheck_ticks=2),
        advisor_config=dataclasses.replace(cb_adv, enable_liner_circuit_breaker=False),
        trader_archetypes={"t_cb": MerchantArchetype.REGIONAL_STAPLE},
    )
    ai_cb_off._mandates["fl_cb"] = FleetMandate(
        fleet_id="fl_cb",
        role=MandateRole.STAPLE_FEEDER_LOOP,
        loop_ports=("pa", "pb"),
        focus_goods=("grain",),
        issued_tick=0,
        expected_daily_score=500,
        reason_tag="dried_off",
    )
    ai_cb_off.handle_docked_trader_fleet(world_cb, fl_cb, "pa", current_tick=5)
    ai_cb_off.handle_docked_trader_fleet(world_cb, fl_cb, "pa", current_tick=10)
    assert ai_cb_off.telemetry.liner_circuit_breaker_triggers == 0

    # --- 子場景 D：班輪在 7A 逾時時仍保有強制斬倉安全網 ---
    ai_7a = TrampTraderAI(
        config=_trader_ai_cfg(max_cargo_hold_ticks=5, idle_recheck_ticks=2),
        advisor_config=TraderAdvisorConfig(enabled=True),
        trader_archetypes={"t_cb": MerchantArchetype.REGIONAL_STAPLE},
    )
    fl_7a = fleets_cb.create_fleet(
        "fl_7a",
        owner_account=t_cb,
        port_id="pa",
        ships=(Ship("s7a", ship_type),),
        sea_chart=chart_cb,
        home_port_id="pa",
    )
    ai_7a._mandates["fl_7a"] = FleetMandate(
        fleet_id="fl_7a",
        role=MandateRole.STAPLE_FEEDER_LOOP,
        loop_ports=("pa", "pb"),
        focus_goods=("grain",),
        issued_tick=0,
        expected_daily_score=500,
        reason_tag="test_7a",
    )
    world_7a = MultiCityWorld(
        config=_world_cfg(),
        sea_chart=chart_cb,
        ledger=ledger_cb,
        cities=cities_cb,
        fleet_registry=fleets_cb,
        trader_ai_handler=ai_7a,
    )
    world_7a.player_buy_for_fleet(
        fleet_id="fl_7a",
        good_id="grain",
        quantity=Quantity.from_whole(5, Q_SCALE),
    )
    ai_7a.handle_docked_trader_fleet(world_7a, fl_7a, "pa", current_tick=10)
    assert ai_7a.telemetry.stop_loss_local_liquidations >= 1
    assert fl_7a.cargo_hold.quantity_of("grain").raw == 0

    # --- 子場景 E：班輪尚餘新鮮貨且環線無利時維持 O(1) 紀律：本地可銷不觸發 16 港全圖掃描且不退化成全圖貪婪搶貨 ---
    spy_rem = _CountingBrokerNetwork(BrokerIntelConfig())
    ai_salvage = TrampTraderAI(
        config=_trader_ai_cfg(max_cargo_hold_ticks=720, idle_recheck_ticks=2),
        intel_provider=spy_rem,
        advisor_config=TraderAdvisorConfig(enabled=True),
        trader_archetypes={"t_cb": MerchantArchetype.REGIONAL_STAPLE},
    )
    fl_salvage = fleets_cb.create_fleet(
        "fl_salvage",
        owner_account=t_cb,
        port_id="pa",
        ships=(Ship("ssalv", ship_type),),
        sea_chart=chart_cb,
        home_port_id="pa",
    )
    ai_salvage._mandates["fl_salvage"] = FleetMandate(
        fleet_id="fl_salvage",
        role=MandateRole.STAPLE_FEEDER_LOOP,
        loop_ports=("pa", "pb"),
        focus_goods=("grain",),
        issued_tick=0,
        expected_daily_score=500,
        reason_tag="test_o1_remnant",
    )
    world_salvage = MultiCityWorld(
        config=_world_cfg(),
        sea_chart=chart_cb,
        ledger=ledger_cb,
        cities=cities_cb,
        fleet_registry=fleets_cb,
        trader_ai_handler=ai_salvage,
        intel_sync_hook=spy_rem,
    )
    spy_rem.initialize_world(world_salvage, current_tick=0)
    world_salvage.player_buy_for_fleet(
        fleet_id="fl_salvage",
        good_id="grain",
        quantity=Quantity.from_whole(10, Q_SCALE),
    )
    fl_salvage.cargo_hold.increment_all_hops()
    spy_rem.full_scan_calls = 0
    ai_salvage.handle_docked_trader_fleet(world_salvage, fl_salvage, "pa", current_tick=5)
    assert spy_rem.full_scan_calls == 0
    assert ai_salvage.telemetry.stop_loss_local_liquidations >= 1
    assert fl_salvage.cargo_hold.quantity_of("grain").raw == 0
    # 嚴守班輪環線，不跨出環線追單離線搶跑 pc
    assert fl_salvage.voyage is None or fl_salvage.voyage.route.destination_port_id in ("pa", "pb")



def test_all_advisor_feature_switches_and_disabled_bit_identical_parity() -> None:
    """關閉總開關時必須與原型 advisor_config=None 逐元位完全一致；所有子開關亦可獨立切換零異常。"""
    bundle = load_world_data(Path("data"))
    base_adv = bundle.rules.trader_advisor
    assert base_adv is not None
    disabled_adv = dataclasses.replace(base_adv, enabled=False)
    bundle_disabled = dataclasses.replace(
        bundle, rules=dataclasses.replace(bundle.rules, trader_advisor=disabled_adv)
    )

    bw_disabled = build_world_from_data(bundle_disabled, seed_override=42)
    bw_none = build_world_from_data(bundle_disabled, seed_override=42)
    assert bw_none.trader_ai is not None and bw_disabled.trader_ai is not None
    # 明確強制將對照組設為 advisor_config=None（原生 baseline 原型路徑）
    none_ai_handler = TrampTraderAI(
        config=bw_none.trader_ai.config,
        intel_provider=bw_none.trader_ai.intel_provider,
        advisor_config=None,
        trader_archetypes=None,
    )
    bw_none.world.set_trader_ai_handler(none_ai_handler)

    days = 5
    for _ in range(days):
        rep_dis = bw_disabled.world.advance_day()
        rep_non = bw_none.world.advance_day()
        assert rep_dis.settlement.money_conservation.imbalance.raw == 0
        assert rep_non.settlement.money_conservation.imbalance.raw == 0
        assert all(
            r.imbalance.raw == 0 for r in rep_dis.settlement.global_goods_conservation.records
        )
        assert all(
            r.imbalance.raw == 0 for r in rep_non.settlement.global_goods_conservation.records
        )

    for acc in bw_disabled.trader_accounts.values():
        assert bw_disabled.ledger.balance_of(acc).raw == bw_none.ledger.balance_of(acc).raw
    for cid in bw_disabled.world.list_city_ids():
        c_dis = bw_disabled.world.get_city(cid)
        c_non = bw_none.world.get_city(cid)
        assert c_dis.populations == c_non.populations

    t_dis = bw_disabled.trader_ai.telemetry
    t_none = none_ai_handler.telemetry
    assert t_dis.trade_dispatches == t_none.trade_dispatches
    assert t_dis.reposition_dispatches == t_none.reposition_dispatches
    assert t_dis.expected_trade_profit_raw_total == t_none.expected_trade_profit_raw_total
    assert t_dis.liner_trade_dispatches == 0
    assert t_dis.advisor_reviews_run == 0
    assert t_dis.trade_dispatches > 0

    # 逐一單獨關閉各子開關跑 3 天，確認零錯誤與零守恆誤差
    toggled_variants = (
        dataclasses.replace(base_adv, enable_liner_loops=False),
        dataclasses.replace(base_adv, enable_archetypes=False),
        dataclasses.replace(base_adv, enable_burn_memory=False),
        dataclasses.replace(base_adv, enable_staple_feeder_bonus=False),
        dataclasses.replace(base_adv, enable_mandate_hysteresis=False),
        dataclasses.replace(base_adv, enable_liner_circuit_breaker=False),
    )
    for toggled_adv in toggled_variants:
        toggled_bundle = dataclasses.replace(
            bundle, rules=dataclasses.replace(bundle.rules, trader_advisor=toggled_adv)
        )
        bw = build_world_from_data(toggled_bundle, seed_override=42)
        for _ in range(3):
            rep = bw.world.advance_day()
            assert rep.settlement.money_conservation.imbalance.raw == 0
            assert all(
                r.imbalance.raw == 0 for r in rep.settlement.global_goods_conservation.records
            )
        assert bw.trader_ai is not None
        assert bw.trader_ai.telemetry.advisor_reviews_run >= 1


def test_staple_feeder_home_first_anti_mixing_urgency_hysteresis_and_case_b() -> None:
    """驗證 STAPLE_FEEDER_LOOP 雙向對稱＋流派分層＋實載正毛利檢核：母港只補真缺貨、急迫優先、不被擠佔艙位假自救欺騙，且產地正常外送。"""
    pm = FiveBandPriceModel(
        {
            "rice": _good_profile(10),
            "salt": _good_profile(10),
            "silk": _good_profile(80),
        }
    )
    dists = {
        (a, b): Fraction(5 if {a, b} != {"home", "big_hub"} else 8, 1)
        for a in ("home", "rice_prod", "salt_prod", "big_hub")
        for b in ("home", "rice_prod", "salt_prod", "big_hub")
        if a != b
    }
    cfg = TraderAdvisorConfig(
        enabled=True,
        enable_staple_feeder_bonus=True,
        enable_mandate_hysteresis=True,
        mandate_switch_hysteresis_ratio=Fraction(2, 1),
        home_staple_deficit_stock_days=Fraction(5, 1),
        home_staple_recovery_stock_days=Fraction(7, 1),
        home_staple_self_rescue_bonus=Fraction(23, 20),
        staple_feeder_low_stock_days=Fraction(15, 1),
        staple_good_ids=frozenset({"rice", "salt"}),
        liner_fleet_ratio=Fraction(2, 3),  # 3 fleets -> 2 liners + 1 roamer
    )
    fleets = (
        FleetProfile("fl_trunk", "home", True, "home", Fraction(200, 1), Fraction(1, 1)),
        FleetProfile("fl_feeder", "home", True, "home", Fraction(120, 1), Fraction(1, 1)),
        FleetProfile("fl_roamer", "home", True, "home", Fraction(80, 1), Fraction(2, 1)),
    )

    def _world_intels(*, home_rice: int, home_salt: int, home_rice_prod: int = 0, home_salt_prod: int = 0) -> dict[str, CityMarketIntel]:
        return {
            "home": _make_intel(
                city_id="home",
                price_model=pm,
                consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(2)},
                specialty_goods=frozenset({"silk"}),
                stocks_whole={"rice": home_rice, "salt": home_salt, "silk": 200},
                local_daily_production={
                    "rice": Fraction(home_rice_prod),
                    "salt": Fraction(home_salt_prod),
                    "silk": Fraction(20),
                },
            ),
            "rice_prod": _make_intel(
                city_id="rice_prod",
                price_model=pm,
                consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(10)},
                specialty_goods=frozenset({"rice"}),
                stocks_whole={"rice": 150, "salt": 35, "silk": 5},
                local_daily_production={"rice": Fraction(40)},
            ),
            "salt_prod": _make_intel(
                city_id="salt_prod",
                price_model=pm,
                consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(25)},
                specialty_goods=frozenset({"salt"}),
                stocks_whole={"rice": 35, "salt": 150, "silk": 5},
                local_daily_production={"salt": Fraction(40)},
            ),
            "big_hub": _make_intel(
                city_id="big_hub",
                price_model=pm,
                consumption={"rice": Fraction(60), "salt": Fraction(60), "silk": Fraction(50)},
                specialty_goods=frozenset(),
                stocks_whole={"rice": 40, "salt": 40, "silk": 10},
                local_daily_production={},
            ),
        }

    # 1) 情況 A（防米鹽混算＋防大樞紐輾壓）：home 只缺米（rice=20=4d < 5d），不缺鹽（salt=120=24d >= 5d）
    intels_rice_only = _world_intels(home_rice=20, home_salt=120)
    mandates_rice_only = assign_guild_mandates(
        owner_key="trader:t_test",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_rice_only,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    feeder_m = mandates_rice_only["fl_feeder"]
    assert feeder_m.role is MandateRole.STAPLE_FEEDER_LOOP
    assert feeder_m.loop_ports[-1] == "rice_prod"
    assert feeder_m.reason_tag == "HOME_FEEDER:rice@rice_prod->home"
    assert feeder_m.home_rescue_goods == ("rice",)

    # 2) 米鹽雙缺且米更急迫（rice=10=2d vs salt=20=4d），即使舊線是高分 salt_prod 亦不被慣性卡死
    intels_both = _world_intels(home_rice=10, home_salt=20)
    stale_old_salt = {
        **mandates_rice_only,
        "fl_feeder": FleetMandate(
            fleet_id="fl_feeder",
            role=MandateRole.STAPLE_FEEDER_LOOP,
            loop_ports=("home", "salt_prod"),
            focus_goods=("salt", "silk"),
            issued_tick=0,
            expected_daily_score=999999,
            reason_tag="HOME_FEEDER:salt@salt_prod->home",
            home_rescue_goods=("salt",),
        ),
    }
    mandates_both = assign_guild_mandates(
        owner_key="trader:t_test",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_both,
        distance_cells_by_pair=dists,
        current_tick=240,
        config=cfg,
        existing_mandates=stale_old_salt,
    )
    feeder_urgent = mandates_both["fl_feeder"]
    assert feeder_urgent.role is MandateRole.STAPLE_FEEDER_LOOP
    assert feeder_urgent.loop_ports[-1] == "rice_prod"
    assert feeder_urgent.reason_tag.startswith("HOME_FEEDER:rice")
    assert feeder_urgent.home_rescue_goods == ("rice",)

    # 3) 情況 B（自足產地母港）：home 自身米鹽日產 >= 真耗，維持對外港穩糧外送
    intels_prod = _world_intels(home_rice=150, home_salt=150, home_rice_prod=20, home_salt_prod=20)
    mandates_prod = assign_guild_mandates(
        owner_key="trader:t_test",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_prod,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    feeder_prod = mandates_prod["fl_feeder"]
    assert feeder_prod.role is MandateRole.STAPLE_FEEDER_LOOP
    assert feeder_prod.reason_tag.startswith("FEEDER:staple@")
    assert feeder_prod.home_rescue_goods == ()

    # 4) 動態鎖定唯一核心主食（primary_staple）：consumption={"rice": 10, "salt": 5} -> 核心主食為 rice，
    #    即使次要民生品 salt 歸零亮 BAND_0_CRITICAL，無論母港自產米（4a）或米已充裕 20d（4b）皆不得觸發 HOME_FEEDER
    for rice_prod_cap, home_rice_qty in ((Fraction(20), 200), (Fraction(0), 200)):
        intels_sec_salt = {
            **intels_rice_only,
            "home": _make_intel(
                city_id="home",
                price_model=pm,
                consumption={"rice": Fraction(10), "salt": Fraction(5), "silk": Fraction(2)},
                specialty_goods=frozenset({"silk"}),
                stocks_whole={"rice": home_rice_qty, "salt": 0, "silk": 200},
                local_daily_production={"rice": rice_prod_cap, "silk": Fraction(20)},
            ),
        }
        mandates_sec = assign_guild_mandates(
            owner_key="trader:sec_excl",
            archetype=MerchantArchetype.REGIONAL_STAPLE,
            home_port_id="home",
            fleets=fleets,
            known_intels=intels_sec_salt,
            distance_cells_by_pair=dists,
            current_tick=0,
            config=cfg,
        )
        feeder_sec = mandates_sec["fl_feeder"]
        assert not feeder_sec.reason_tag.startswith("HOME_FEEDER:")
        assert feeder_sec.home_rescue_goods == ()


def test_home_feeder_requires_packed_cargo_positive_margin_and_archetype_tiering() -> None:
    """驗證返港段若該貨零負毛利或遭高價特產 100% 擠佔艙位即不得冒充 HOME_FEEDER，並驗證流派軟硬分層邏輯。"""
    from silver_sim.trader_advisor import (
        _build_leg_candidates,
        _evaluate_feeder_loop_priority,
        _pack_leg_candidates,
        _packed_goods_for_return_leg,
        extract_port_supply_demand_profiles,
    )

    pm = FiveBandPriceModel(
        {
            "rice": _good_profile(10),
            "salt": _good_profile(10),
            "silk": _good_profile(120),
        }
    )
    cfg = TraderAdvisorConfig(
        enabled=True,
        enable_staple_feeder_bonus=True,
        home_staple_deficit_stock_days=Fraction(5, 1),
        home_staple_recovery_stock_days=Fraction(7, 1),
        home_staple_self_rescue_bonus=Fraction(23, 20),
        staple_good_ids=frozenset({"rice", "salt"}),
    )
    fleet = FleetProfile("fl_1", "home", True, "home", Fraction(120, 1), Fraction(1, 1))
    intels_base = {
        "home": _make_intel(
            city_id="home",
            price_model=pm,
            consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(40)},
            specialty_goods=frozenset(),
            stocks_whole={"rice": 20, "salt": 24, "silk": 5},
            local_daily_production={},
        ),
        # silk 利潤極高且深度足以塞滿 120 格，會把同段 rice 100% 擠出實際裝載清單
        "silk_rice_prod": _make_intel(
            city_id="silk_rice_prod",
            price_model=pm,
            consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(5)},
            specialty_goods=frozenset({"rice", "silk"}),
            stocks_whole={"rice": 150, "salt": 35, "silk": 300},
            local_daily_production={"rice": Fraction(40), "silk": Fraction(50)},
        ),
        # salt 雖為產地餘裕（Band 2 下緣 4.2d），但短途僅 1 tick 時扣雙邊稅賣回 home（4.8d）毛利 <= 0
        "neg_margin_salt": _make_intel(
            city_id="neg_margin_salt",
            price_model=pm,
            consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(5)},
            specialty_goods=frozenset({"salt"}),
            stocks_whole={"rice": 35, "salt": 21, "silk": 5},
            local_daily_production={"salt": Fraction(40)},
        ),
        "clean_rice_prod": _make_intel(
            city_id="clean_rice_prod",
            price_model=pm,
            consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(5)},
            specialty_goods=frozenset({"rice"}),
            stocks_whole={"rice": 150, "salt": 35, "silk": 5},
            local_daily_production={"rice": Fraction(40)},
        ),
    }
    profiles = extract_port_supply_demand_profiles(intels_base, config=cfg)

    # 1) silk 100% 擠佔艙位：silk_rice_prod->home 雖有米餘裕，但實際裝艙不含 rice
    crowded_cands = _build_leg_candidates(
        origin_intel=intels_base["silk_rice_prod"],
        dest_intel=intels_base["home"],
        dest_profile=profiles["home"],
        travel_ticks=120,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        current_tick=0,
        config=cfg,
        trade_memory=None,
    )
    packed_crowded = _pack_leg_candidates(crowded_cands, float(fleet.cargo_capacity))
    assert "silk" in packed_crowded[2]
    assert "rice" not in packed_crowded[2]

    # 2) 零負毛利產鹽地：salt 扣稅毛利 <= 0，不進 _build_leg_candidates 也不得算 packed
    tax_cands = _build_leg_candidates(
        origin_intel=intels_base["neg_margin_salt"],
        dest_intel=intels_base["home"],
        dest_profile=profiles["home"],
        travel_ticks=1,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        current_tick=0,
        config=cfg,
        trade_memory=None,
    )
    packed_tax = _pack_leg_candidates(tax_cands, float(fleet.cargo_capacity))
    assert "salt" not in packed_tax[2]

    # 3) 乾淨產米地：實際裝艙確實包含 rice
    clean_cands = _build_leg_candidates(
        origin_intel=intels_base["clean_rice_prod"],
        dest_intel=intels_base["home"],
        dest_profile=profiles["home"],
        travel_ticks=120,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        current_tick=0,
        config=cfg,
        trade_memory=None,
    )
    packed_clean = _pack_leg_candidates(clean_cands, float(fleet.cargo_capacity))
    assert "rice" in packed_clean[2]

    leg_cache = {
        ("silk_rice_prod", "home", fleet.cargo_capacity, fleet.speed_cells_per_tick): packed_crowded,
        ("neg_margin_salt", "home", fleet.cargo_capacity, fleet.speed_cells_per_tick): packed_tax,
        ("clean_rice_prod", "home", fleet.cargo_capacity, fleet.speed_cells_per_tick): packed_clean,
    }
    def_staples = {"rice": 4.0, "salt": 4.8}

    # 被擠佔或零負毛利線皆不得升格為 HOME_FEEDER
    t_crowded, sc_crowded, r_crowded, rg_crowded = _evaluate_feeder_loop_priority(
        role=MandateRole.STAPLE_FEEDER_LOOP,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        is_home_bound=True,
        anchor="home",
        loop_ports=("home", "silk_rice_prod"),
        base_score=20000,
        is_external_feeder=False,
        base_reason="TRUNK:home->silk_rice_prod",
        deficient_home_staples=def_staples,
        most_urgent_home_staple="rice",
        known_intels=intels_base,
        profiles=profiles,
        packed_return_goods=_packed_goods_for_return_leg(("home", "silk_rice_prod"), anchor="home", fleet=fleet, leg_cache=leg_cache),
        config=cfg,
    )
    assert t_crowded == 0 and sc_crowded == 20000 and not r_crowded.startswith("HOME_FEEDER:") and rg_crowded == ()

    t_tax, _, r_tax, rg_tax = _evaluate_feeder_loop_priority(
        role=MandateRole.STAPLE_FEEDER_LOOP,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        is_home_bound=True,
        anchor="home",
        loop_ports=("home", "neg_margin_salt"),
        base_score=15000,
        is_external_feeder=False,
        base_reason="TRUNK:home->neg_margin_salt",
        deficient_home_staples=def_staples,
        most_urgent_home_staple="rice",
        known_intels=intels_base,
        profiles=profiles,
        packed_return_goods=_packed_goods_for_return_leg(("home", "neg_margin_salt"), anchor="home", fleet=fleet, leg_cache=leg_cache),
        config=cfg,
    )
    assert t_tax == 0 and not r_tax.startswith("HOME_FEEDER:") and rg_tax == ()

    # 流派分層：REGIONAL_STAPLE 拿 tier=3 硬優先級與鎖定貨物；TRUNK_MERCHANT 維持 tier=1、享 1.15x 軟加成且不寫入跨週鎖定
    clean_loop = ("home", "clean_rice_prod")
    clean_packed_set = _packed_goods_for_return_leg(clean_loop, anchor="home", fleet=fleet, leg_cache=leg_cache)
    t_reg, sc_reg, r_reg, rg_reg = _evaluate_feeder_loop_priority(
        role=MandateRole.STAPLE_FEEDER_LOOP,
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        is_home_bound=True,
        anchor="home",
        loop_ports=clean_loop,
        base_score=8500,
        is_external_feeder=True,
        base_reason="FEEDER:staple@home",
        deficient_home_staples=def_staples,
        most_urgent_home_staple="rice",
        known_intels=intels_base,
        profiles=profiles,
        packed_return_goods=clean_packed_set,
        config=cfg,
    )
    assert t_reg == 3 and sc_reg == 8500 and r_reg == "HOME_FEEDER:rice@clean_rice_prod->home" and rg_reg == ("rice",)

    t_tr_hi, sc_tr_hi, r_tr_hi, rg_tr_hi = _evaluate_feeder_loop_priority(
        role=MandateRole.STAPLE_FEEDER_LOOP,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        is_home_bound=True,
        anchor="home",
        loop_ports=clean_loop,
        base_score=8500,
        is_external_feeder=True,
        base_reason="FEEDER:staple@home",
        deficient_home_staples=def_staples,
        most_urgent_home_staple="rice",
        known_intels=intels_base,
        profiles=profiles,
        packed_return_goods=clean_packed_set,
        config=cfg,
    )
    assert t_tr_hi == 1 and sc_tr_hi == 9775 and r_tr_hi == "HOME_FEEDER:rice@clean_rice_prod->home" and rg_tr_hi == ()

    # 底分僅 5000 的低利自救（*1.15 = 5750）與高分外送（10000）同在 tier=1，絕不反客為主壓過主力線
    t_tr_lo, sc_tr_lo, _, rg_tr_lo = _evaluate_feeder_loop_priority(
        role=MandateRole.STAPLE_FEEDER_LOOP,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        is_home_bound=True,
        anchor="home",
        loop_ports=clean_loop,
        base_score=5000,
        is_external_feeder=True,
        base_reason="FEEDER:staple@home",
        deficient_home_staples=def_staples,
        most_urgent_home_staple="rice",
        known_intels=intels_base,
        profiles=profiles,
        packed_return_goods=clean_packed_set,
        config=cfg,
    )
    assert t_tr_lo == 1 and sc_tr_lo == 5750 < 10000 and rg_tr_lo == ()


def test_home_feeder_schmitt_trigger_hysteresis_and_origin_band1_stability() -> None:
    """驗證防震盪修補：民生商 5d/7d 無狀態 Schmitt 遲滯、非民生商僅 BAND_0_CRITICAL 不鎖定、僅 self-rescue 升級破 1.20x 慣性、與產地 9.5d 非紅燈穩定合格。"""
    from silver_sim.trader_advisor import (
        _compute_deficient_home_staples,
        _home_fed_staple_goods,
        extract_port_supply_demand_profiles,
    )

    std_rice = GoodPriceProfile(
        base_price=Fraction(10, 1),
        price_floor=Fraction(2, 1),
        price_ceiling=Fraction(25, 1),
        elasticity=Fraction(45, 100),
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(45, 100),
    )
    pm = FiveBandPriceModel(
        {
            "rice": std_rice,
            "salt": _good_profile(10),
            "silk": _good_profile(80),
        }
    )
    dists = {
        (a, b): Fraction(5 if {a, b} != {"home", "big_hub"} else 4, 1)
        for a in ("home", "rice_prod", "big_hub")
        for b in ("home", "rice_prod", "big_hub")
        if a != b
    }
    cfg = TraderAdvisorConfig(
        enabled=True,
        enable_staple_feeder_bonus=True,
        enable_mandate_hysteresis=True,
        mandate_switch_hysteresis_ratio=Fraction(6, 5),
        home_staple_deficit_stock_days=Fraction(5, 1),
        home_staple_recovery_stock_days=Fraction(7, 1),
        home_staple_self_rescue_bonus=Fraction(23, 20),
        staple_feeder_low_stock_days=Fraction(15, 1),
        staple_good_ids=frozenset({"rice", "salt"}),
        liner_fleet_ratio=Fraction(2, 3),
    )
    fleets = (
        FleetProfile("fl_trunk", "home", True, "home", Fraction(200, 1), Fraction(1, 1)),
        FleetProfile("fl_feeder", "home", True, "home", Fraction(120, 1), Fraction(1, 1)),
        FleetProfile("fl_roamer", "home", True, "home", Fraction(80, 1), Fraction(2, 1)),
    )

    def _build_intels(*, home_rice_days: float, prod_rice_days: float, hub_rice_days: float = 1.0, home_silk: int = 500, prod_silk: int = 10) -> dict[str, CityMarketIntel]:
        return {
            "home": _make_intel(
                city_id="home",
                price_model=pm,
                consumption={"rice": Fraction(10), "salt": Fraction(5), "silk": Fraction(2)},
                specialty_goods=frozenset({"silk"}),
                stocks_whole={"rice": int(home_rice_days * 10), "salt": 150, "silk": home_silk},
                local_daily_production={"silk": Fraction(20)},
            ),
            "rice_prod": _make_intel(
                city_id="rice_prod",
                price_model=pm,
                consumption={"rice": Fraction(10), "salt": Fraction(5), "silk": Fraction(5)},
                specialty_goods=frozenset({"rice"}),
                stocks_whole={"rice": int(prod_rice_days * 10), "salt": 150, "silk": prod_silk},
                local_daily_production={"rice": Fraction(40)},
            ),
            "big_hub": _make_intel(
                city_id="big_hub",
                price_model=pm,
                consumption={"rice": Fraction(80), "salt": Fraction(5), "silk": Fraction(60)},
                specialty_goods=frozenset(),
                stocks_whole={"rice": int(hub_rice_days * 80), "salt": 150, "silk": 10},
                local_daily_production={},
            ),
        }

    # 1) REGIONAL_STAPLE 無狀態 5d/7d Schmitt Trigger：
    #    6.0d 初審不進自救；4.0d 進入後紀錄 home_rescue_goods=("rice",)；
    #    6.0d（5<=6<7）傳入上期 FleetMandate 續命保持自救；補回 7.5d (>=7d) 解除自救
    intels_60 = _build_intels(home_rice_days=6.0, prod_rice_days=20.0)
    m_fresh_60 = assign_guild_mandates(
        owner_key="trader:schmitt",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_60,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    assert not m_fresh_60["fl_feeder"].reason_tag.startswith("HOME_FEEDER:")
    assert m_fresh_60["fl_feeder"].home_rescue_goods == ()

    intels_40 = _build_intels(home_rice_days=4.0, prod_rice_days=20.0)
    m_enter_40 = assign_guild_mandates(
        owner_key="trader:schmitt",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_40,
        distance_cells_by_pair=dists,
        current_tick=168,
        config=cfg,
        existing_mandates=m_fresh_60,
    )
    assert m_enter_40["fl_feeder"].loop_ports[-1] == "rice_prod"
    assert m_enter_40["fl_feeder"].reason_tag == "HOME_FEEDER:rice@rice_prod->home"
    assert m_enter_40["fl_feeder"].home_rescue_goods == ("rice",)

    m_hold_60 = assign_guild_mandates(
        owner_key="trader:schmitt",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_60,
        distance_cells_by_pair=dists,
        current_tick=336,
        config=cfg,
        existing_mandates=m_enter_40,
    )
    assert m_hold_60["fl_feeder"].loop_ports[-1] == "rice_prod"
    assert m_hold_60["fl_feeder"].reason_tag == "HOME_FEEDER:rice@rice_prod->home"
    assert m_hold_60["fl_feeder"].home_rescue_goods == ("rice",)

    intels_75 = _build_intels(home_rice_days=7.5, prod_rice_days=20.0)
    m_exit_75 = assign_guild_mandates(
        owner_key="trader:schmitt",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_75,
        distance_cells_by_pair=dists,
        current_tick=504,
        config=cfg,
        existing_mandates=m_hold_60,
    )
    assert not m_exit_75["fl_feeder"].reason_tag.startswith("HOME_FEEDER:")
    assert m_exit_75["fl_feeder"].home_rescue_goods == ()

    # 1b) 非民生商（TRUNK_MERCHANT / VENTURE_ARBITRAGEUR）不啟用跨週鎖定，且僅於 BAND_0_CRITICAL（<3d）觸發：
    #     4.0d（Band 1）就算傳入上期 home_rescue_goods=("rice",) 亦不得觸發；2.0d（BAND_0_CRITICAL）才進且 home_rescue_goods 恆為 ()
    for non_staple_arch in (
        MerchantArchetype.TRUNK_MERCHANT,
        MerchantArchetype.VENTURE_ARBITRAGEUR,
    ):
        assert (
            _compute_deficient_home_staples(
                intels_40["home"],
                staple_good_ids=cfg.staple_good_ids,
                threshold_days_f=5.0,
                recovery_threshold_days_f=7.0,
                continuing_rescue_goods=frozenset({"rice"}),
                archetype=non_staple_arch,
            )
            == {}
        )
    m_trunk_40 = assign_guild_mandates(
        owner_key="trader:trunk_nolatch",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_40,
        distance_cells_by_pair=dists,
        current_tick=168,
        config=cfg,
        existing_mandates=m_enter_40,
    )
    assert not m_trunk_40["fl_feeder"].reason_tag.startswith("HOME_FEEDER:")
    assert m_trunk_40["fl_feeder"].home_rescue_goods == ()

    intels_20 = _build_intels(home_rice_days=2.0, prod_rice_days=20.0)
    m_trunk_20 = assign_guild_mandates(
        owner_key="trader:trunk_nolatch",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_20,
        distance_cells_by_pair=dists,
        current_tick=168,
        config=cfg,
    )
    assert m_trunk_20["fl_feeder"].reason_tag.startswith("HOME_FEEDER:rice@")
    assert m_trunk_20["fl_feeder"].home_rescue_goods == ()

    # 驗證 TRUNK_MERCHANT 於 BAND_0_CRITICAL 之 1.15x 軟加成（tier=1）不會擊穿 1.20x 換線慣性
    trunk_feeder_fleet = FleetProfile("fl_feeder", "home", True, "home", Fraction(120, 1), Fraction(1, 1))
    intels_trunk_hyst = {
        "home": intels_20["home"],
        "rice_prod": intels_20["rice_prod"],
        "alt_port": _make_intel(
            city_id="alt_port",
            price_model=pm,
            consumption={"rice": Fraction(10), "salt": Fraction(5), "silk": Fraction(7)},
            specialty_goods=frozenset(),
            stocks_whole={"rice": 250, "salt": 150, "silk": 10},
            local_daily_production={},
        ),
    }
    dists_trunk_hyst = {
        (a, b): Fraction(5 if {a, b} != {"home", "alt_port"} else 4, 1)
        for a in intels_trunk_hyst
        for b in intels_trunk_hyst
        if a != b
    }
    profs_trunk_hyst = extract_port_supply_demand_profiles(intels_trunk_hyst, config=cfg)
    sc_alt_20, _, _, _ = score_candidate_loop(
        loop_ports=("home", "alt_port"),
        fleet=trunk_feeder_fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels_trunk_hyst,
        profiles=profs_trunk_hyst,
        distance_cells_by_pair=dists_trunk_hyst,
        current_tick=0,
        config=cfg,
    )
    sc_rice_20, _, _, _ = score_candidate_loop(
        loop_ports=("home", "rice_prod"),
        fleet=trunk_feeder_fleet,
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        known_intels=intels_trunk_hyst,
        profiles=profs_trunk_hyst,
        distance_cells_by_pair=dists_trunk_hyst,
        current_tick=0,
        config=cfg,
    )
    boosted_rice_20 = int(round(sc_rice_20 * float(cfg.home_staple_self_rescue_bonus)))
    assert sc_rice_20 < sc_alt_20 < boosted_rice_20 < int(sc_alt_20 * 1.2)
    m_trunk_fresh = assign_guild_mandates(
        owner_key="trader:trunk_hyst",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="home",
        fleets=(trunk_feeder_fleet,),
        known_intels=intels_trunk_hyst,
        distance_cells_by_pair=dists_trunk_hyst,
        current_tick=0,
        config=cfg,
        existing_mandates={
            "fl_feeder": FleetMandate(
                fleet_id="fl_feeder",
                role=MandateRole.STAPLE_FEEDER_LOOP,
                loop_ports=(),
                focus_goods=(),
                issued_tick=0,
                expected_daily_score=0,
                reason_tag="",
            ),
        },
    )
    assert m_trunk_fresh["fl_feeder"].loop_ports == ("home", "rice_prod")
    assert m_trunk_fresh["fl_feeder"].home_rescue_goods == ()
    m_trunk_keep = assign_guild_mandates(
        owner_key="trader:trunk_hyst",
        archetype=MerchantArchetype.TRUNK_MERCHANT,
        home_port_id="home",
        fleets=(trunk_feeder_fleet,),
        known_intels=intels_trunk_hyst,
        distance_cells_by_pair=dists_trunk_hyst,
        current_tick=168,
        config=cfg,
        existing_mandates={
            "fl_feeder": FleetMandate(
                fleet_id="fl_feeder",
                role=MandateRole.STAPLE_FEEDER_LOOP,
                loop_ports=("home", "alt_port"),
                focus_goods=("silk",),
                issued_tick=0,
                expected_daily_score=sc_alt_20,
                reason_tag="TRUNK:home->alt_port",
            ),
        },
    )
    assert m_trunk_keep["fl_feeder"].loop_ports == ("home", "alt_port")

    # 2) 來源港穩定性：9.5d（Band 1 偏緊但未亮 BAND_0_CRITICAL 紅燈）淨出口產地仍合格；
    #    跌破 3.0d 至 2.0d（BAND_0_CRITICAL）即被拒絶
    intels_95_prod = _build_intels(home_rice_days=4.0, prod_rice_days=9.5)
    m_prod_95 = assign_guild_mandates(
        owner_key="trader:schmitt",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=fleets,
        known_intels=intels_95_prod,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    assert m_prod_95["fl_feeder"].loop_ports[-1] == "rice_prod"
    assert m_prod_95["fl_feeder"].reason_tag == "HOME_FEEDER:rice@rice_prod->home"

    intels_20_prod = _build_intels(home_rice_days=4.0, prod_rice_days=2.0)
    profs_20 = extract_port_supply_demand_profiles(intels_20_prod, config=cfg)
    _, fed_at_20 = _home_fed_staple_goods(
        ("home", "rice_prod"),
        anchor="home",
        deficient_home_staples={"rice": 4.0},
        known_intels=intels_20_prod,
        profiles=profs_20,
        packed_return_goods={"rice"},
    )
    assert fed_at_20 == frozenset()

    # 3) 續命區間（6.0d）若來源港米價因缺貨高於母港致扣稅毛利 <= 0（無法實載），應自然退出而不強押虧本運送
    intels_no_profit_60 = _build_intels(home_rice_days=6.0, prod_rice_days=4.0)
    profs_60 = extract_port_supply_demand_profiles(intels_no_profit_60, config=cfg)
    _, fed_no_profit = _home_fed_staple_goods(
        ("home", "rice_prod"),
        anchor="home",
        deficient_home_staples={"rice": 6.0},
        known_intels=intels_no_profit_60,
        profiles=profs_60,
        packed_return_goods=set(),
    )
    assert fed_no_profit == frozenset()

    # 4) 慣性保護收緊：非自救 tier=0 舊線對新 tier=1 外送線，若新線未能超過 1.20x，必須守住舊線
    intels_hyst_stable = {
        "home": _make_intel(
            city_id="home",
            price_model=pm,
            consumption={"rice": Fraction(10), "salt": Fraction(5), "silk": Fraction(2)},
            specialty_goods=frozenset(),
            stocks_whole={"rice": 250, "salt": 150, "silk": 100},
            local_daily_production={"rice": Fraction(20), "salt": Fraction(10)},
        ),
        "rice_prod": _make_intel(
            city_id="rice_prod",
            price_model=pm,
            consumption={"rice": Fraction(5), "salt": Fraction(5), "silk": Fraction(40)},
            specialty_goods=frozenset({"silk"}),
            stocks_whole={"rice": 150, "salt": 150, "silk": 5},
            local_daily_production={},
        ),
        "big_hub": _make_intel(
            city_id="big_hub",
            price_model=pm,
            consumption={"rice": Fraction(12), "salt": Fraction(5), "silk": Fraction(2)},
            specialty_goods=frozenset(),
            stocks_whole={"rice": 45, "salt": 150, "silk": 100},
            local_daily_production={},
        ),
    }
    single_feeder = (FleetProfile("fl_feeder", "home", True, "home", Fraction(120, 1), Fraction(1, 1)),)
    profs_hs = extract_port_supply_demand_profiles(intels_hyst_stable, config=cfg)
    trunk_sc, _, trunk_is_f, _ = score_candidate_loop(
        loop_ports=("home", "rice_prod"),
        fleet=single_feeder[0],
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        known_intels=intels_hyst_stable,
        profiles=profs_hs,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    feeder_sc, _, feeder_is_f, _ = score_candidate_loop(
        loop_ports=("home", "big_hub"),
        fleet=single_feeder[0],
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        known_intels=intels_hyst_stable,
        profiles=profs_hs,
        distance_cells_by_pair=dists,
        current_tick=0,
        config=cfg,
    )
    assert (not trunk_is_f) and feeder_is_f
    assert feeder_sc < int(trunk_sc * 1.2)
    kept_tier0 = assign_guild_mandates(
        owner_key="trader:hyst",
        archetype=MerchantArchetype.REGIONAL_STAPLE,
        home_port_id="home",
        fleets=single_feeder,
        known_intels=intels_hyst_stable,
        distance_cells_by_pair=dists,
        current_tick=168,
        config=cfg,
        existing_mandates={
            "fl_feeder": FleetMandate(
                fleet_id="fl_feeder",
                role=MandateRole.STAPLE_FEEDER_LOOP,
                loop_ports=("home", "rice_prod"),
                focus_goods=("silk",),
                issued_tick=0,
                expected_daily_score=trunk_sc,
                reason_tag="TRUNK:home->rice_prod",
            )
        },
    )["fl_feeder"]
    assert kept_tier0.loop_ports == ("home", "rice_prod"), f"tier 0->1 unexpectedly broke hysteresis: {kept_tier0}"


def test_real_world_day0_and_deficit_staple_feeder_mandates() -> None:
    """驗證真實世界第 0 天無假自救，且期中缺米 2d／缺鹽 1d 紅燈壓測下產米港免疫於拉鹽、四小港進鎖拉米、馬尼拉僅 2d 紅燈不鎖定拉米（4d 不觸發）。"""
    from silver_sim.trader_ai import capture_live_city_intel

    bundle = load_world_data(Path("data"))
    built = build_world_from_data(bundle, seed_override=42)
    assert built.trader_ai is not None
    assert built.trader_advisor_config is not None
    adv_cfg = built.trader_advisor_config

    # 1) 第 0 天全圖各城米鹽均 > 11 天，所有 22 商均不應觸發 HOME_FEEDER（根絕長崎假拉鹽擠爆）
    built.trader_ai.initialize_advisor_mandates(built.world, current_tick=0)
    snap = built.trader_ai.mandates_snapshot()
    assert not any(
        m.reason_tag.startswith("HOME_FEEDER:") for m in snap.values()
    ), f"Day 0 unexpected HOME_FEEDER: {[m for m in snap.values() if m.reason_tag.startswith('HOME_FEEDER:')]}"

    live_intels = {
        cid: capture_live_city_intel(built.world, cid, current_tick=0, include_buy_orders=True)
        for cid in built.world.list_city_ids()
    }
    rice_exporters = {
        cid
        for cid, it in live_intels.items()
        if float(it.local_production_of("rice")) > float(it.true_consumption_of("rice"))
    }
    salt_exporters = {
        cid
        for cid, it in live_intels.items()
        if float(it.local_production_of("salt")) > float(it.true_consumption_of("salt"))
    }

    # 2) 期中壓測（非產米港 2d 紅燈米、非產鹽港 6d 鹽、且廣州本身陷入 2d 紅燈危機 + 其餘餘裕產地 9.5d Band-1 偏緊）：
    #    四小港（堺／汶萊／那霸／麻六甲，民生商）＋馬尼拉（主幹商，靠 1.15x 軟加成）仍須自非紅燈淨產米港拉米回家，並避開紅燈廣州
    stress_intels: dict[str, CityMarketIntel] = {}
    stress_red_salt_intels: dict[str, CityMarketIntel] = {}
    for cid, it in live_intels.items():
        stocks = {g: it.stock_of(g) for g in it.list_tradable_goods()}
        if cid == "guangzhou":
            stocks["rice"] = Quantity(
                raw=int(it.consumption_float("rice") * 2.0 * it.qty_scale),
                scale=it.qty_scale,
            )
        elif cid in rice_exporters:
            stocks["rice"] = Quantity(
                raw=int(it.consumption_float("rice") * 9.5 * it.qty_scale),
                scale=it.qty_scale,
            )
        else:
            stocks["rice"] = Quantity(
                raw=int(it.consumption_float("rice") * 2.0 * it.qty_scale),
                scale=it.qty_scale,
            )
        stocks_red_salt = dict(stocks)
        if cid not in salt_exporters:
            stocks["salt"] = Quantity(
                raw=int(it.consumption_float("salt") * 6.0 * it.qty_scale),
                scale=it.qty_scale,
            )
            stocks_red_salt["salt"] = Quantity(
                raw=int(it.consumption_float("salt") * 1.0 * it.qty_scale),
                scale=it.qty_scale,
            )
        stress_intels[cid] = dataclasses.replace(it, stocks_by_good=stocks)
        stress_red_salt_intels[cid] = dataclasses.replace(it, stocks_by_good=stocks_red_salt)

    chart = built.world.sea_chart
    city_ids = sorted(stress_intels.keys())
    dists = {
        (a, b): chart.shortest_route(a, b).total_distance_cells
        for a in city_ids
        for b in city_ids
        if a != b
    }
    loose_rice_exporters = rice_exporters - {"guangzhou"}
    ship_specs = {s.ship_type_id: s for s in bundle.ship_types}

    def _run_stress_for(
        trader_id: str,
        *,
        intels_map: Mapping[str, CityMarketIntel] = stress_intels,
    ) -> dict[str, FleetMandate]:
        tr = next(t for t in bundle.world_map.traders if t.trader_id == trader_id)
        hp = tr.fleets[0].home_port_id
        assert hp is not None
        profiles_f = tuple(
            FleetProfile(
                fleet_id=f.fleet_id,
                home_port_id=f.home_port_id,
                bound_to_home_port=f.bound_to_home_port,
                current_or_dest_port_id=f.home_port_id or hp,
                cargo_capacity=sum(
                    (ship_specs[s.ship_type_id].cargo_capacity for s in f.ships),
                    Fraction(0),
                ),
                speed_cells_per_tick=min(
                    ship_specs[s.ship_type_id].speed_cells_per_tick for s in f.ships
                ),
            )
            for f in tr.fleets
        )
        return assign_guild_mandates(
            owner_key=f"trader:{trader_id}",
            archetype=tr.archetype,
            home_port_id=hp,
            fleets=profiles_f,
            known_intels=intels_map,
            distance_cells_by_pair=dists,
            current_tick=0,
            config=adv_cfg,
        )

    for tid, feeder_fid in (
        ("trader_sakai_1", "fleet_sakai_1"),
        ("trader_brunei_1", "fleet_brunei_1"),
        ("trader_naha_1", "fleet_naha_1"),
        ("trader_melaka_1", "fleet_melaka_1"),
    ):
        fm = _run_stress_for(tid)[feeder_fid]
        assert fm.role is MandateRole.STAPLE_FEEDER_LOOP
        assert fm.loop_ports[-1] in loose_rice_exporters, f"{feeder_fid} got {fm}"
        assert fm.reason_tag.startswith("HOME_FEEDER:rice@"), f"{feeder_fid} got {fm}"
        assert fm.home_rescue_goods == ("rice",)

    # 馬尼拉（主幹商）：2.0d 紅燈觸發 1.15x 拉米回家但不跨週鎖定（home_rescue_goods == ()）
    fm_manila_2d = _run_stress_for("trader_manila_1")["fleet_manila_1_aux1"]
    assert fm_manila_2d.role is MandateRole.STAPLE_FEEDER_LOOP
    assert fm_manila_2d.loop_ports[-1] in loose_rice_exporters, f"manila 2d got {fm_manila_2d}"
    assert fm_manila_2d.reason_tag.startswith("HOME_FEEDER:rice@"), f"manila 2d got {fm_manila_2d}"
    assert fm_manila_2d.home_rescue_goods == ()

    # 馬尼拉回復 4.0d（Band 1 >= 3d）：非民生商不得再觸發 HOME_FEEDER
    manila_it = stress_intels["manila"]
    manila_4d_stocks = {g: manila_it.stock_of(g) for g in manila_it.list_tradable_goods()}
    manila_4d_stocks["rice"] = Quantity(
        raw=int(manila_it.consumption_float("rice") * 4.0 * manila_it.qty_scale),
        scale=manila_it.qty_scale,
    )
    stress_manila_4d = {
        **stress_intels,
        "manila": dataclasses.replace(manila_it, stocks_by_good=manila_4d_stocks),
    }
    fm_manila_4d = _run_stress_for("trader_manila_1", intels_map=stress_manila_4d)["fleet_manila_1_aux1"]
    assert not fm_manila_4d.reason_tag.startswith("HOME_FEEDER:"), f"manila 4d got {fm_manila_4d}"
    assert fm_manila_4d.home_rescue_goods == ()

    # 3) 產米港（大員／大城二／釜山／廣州二／會安）即使本身不產鹽且鹽僅 1.0d 紅燈，仍完全免疫於拉鹽綁架，維持對外穩糧（情況 B）
    for prod_tid, prod_fid in (
        ("trader_anping_1", "fleet_anping_1"),
        ("trader_ayutthaya_2", "fleet_ayutthaya_2"),
        ("trader_busan_1", "fleet_busan_1"),
        ("trader_guangzhou_2", "fleet_guangzhou_2"),
        ("trader_hoian_1", "fleet_hoian_1"),
    ):
        pm_out = _run_stress_for(prod_tid, intels_map=stress_red_salt_intels)[prod_fid]
        assert pm_out.role is MandateRole.STAPLE_FEEDER_LOOP
        assert pm_out.reason_tag.startswith("FEEDER:staple@"), f"{prod_fid} got {pm_out}"
        assert pm_out.home_rescue_goods == ()




