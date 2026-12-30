"""《白銀世紀》G39-W1A 雙核 AI 難度三檔重調單元與整合測試。"""

from __future__ import annotations

import copy
import dataclasses
import json
from pathlib import Path
from fractions import Fraction

from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    Money,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.rival_fleet_evolver import (
    RivalFleetEvolver,
    compute_deterministic_initial_review_day,
    parse_rival_tycoon_config,
)
from silver_sim.trader_ai import TraderAIConfig, capture_live_city_intel, plan_trade_route
from silver_sim.world_data import (
    build_world_from_data,
    load_world_data,
    validate_world_data,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"


def _load_rt_raw() -> dict:
    raw = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    return raw["rival_tycoon"]


def _fund_account(world, acct: AccountId, silver: int, day_index: int = 1) -> None:
    m_scale = world.config.money_scale
    raw = silver * m_scale
    world.ledger.transfer(
        day_index,
        TransferSpec(
            category=MoneyFlowCategory.RENT,
            from_account=MARS_POOL_ACCOUNT,
            to_account=acct,
            amount=Money(raw=raw, scale=m_scale),
            nature=ExpenseNature.PASSIVE,
            memo=f"g39_w1a_fund:{acct.entity_id}",
        ),
    )


def test_g39_w1a_three_profiles_exact_values_and_no_json_floats() -> None:
    def _reject_float(raw_s: str):
        raise AssertionError(f"JSON float disallowed in economy_rules.json: {raw_s}")

    rules_all = json.loads(
        (DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"),
        parse_float=_reject_float,
    )
    cfg = parse_rival_tycoon_config(rules_all["rival_tycoon"])
    assert cfg.max_fleets_general == 20
    assert cfg.max_fleets_wealthy == 20

    expected = {
        "relaxed": (72, 84, 1, 120, 150, 20, 20, 1),
        "standard": (58, 70, 2, 75, 95, 20, 20, 2),
        "cutthroat": (8, 14, 4, 25, 35, 20, 20, 3),
    }
    for pid, (dmin, dmax, mg, irmin, irmax, fg, fw, tramp) in expected.items():
        tf = cfg.trade_fleet_profiles[pid]
        assert (
            tf.port_dwell_min_ticks,
            tf.port_dwell_max_ticks,
            tf.max_goods_per_dispatch,
            tf.initial_fleet_review_min_day_min,
            tf.initial_fleet_review_min_day_max,
            tf.max_fleets_general,
            tf.max_fleets_wealthy,
            tf.max_tramp_fleets,
        ) == (dmin, dmax, mg, irmin, irmax, fg, fw, tramp)

    bundle = load_world_data(DATA_DIR)
    for pid, (_, _, mg, irmin, irmax, _, _, _) in expected.items():
        built = build_world_from_data(
            bundle,
            seed_override=42,
            rival_count=4,
            rival_difficulty_preset=pid,
        )
        rfe = built.world.rival_fleet_evolver
        rdir = built.world.rival_tycoon_director
        assert rfe is not None
        assert rdir is not None
        assert rfe.get_max_goods_per_dispatch() == mg
        assert rdir.get_max_goods_per_dispatch() == mg
        assert rfe.get_initial_fleet_review_day_range() == (irmin, irmax)
        assert rdir.get_initial_fleet_review_day_range() == (irmin, irmax)


def test_g39_w1a_validator_bounds() -> None:
    bundle = load_world_data(DATA_DIR)
    base_rt = copy.deepcopy(bundle.rules.rival_tycoon_raw)

    bad_mg = copy.deepcopy(base_rt)
    bad_mg["trade_fleet_profiles"]["standard"]["max_goods_per_dispatch"] = -1
    issues_mg = validate_world_data(
        dataclasses.replace(bundle, rules=dataclasses.replace(bundle.rules, rival_tycoon_raw=bad_mg))
    )
    assert any("max_goods_per_dispatch" in str(x) for x in issues_mg)

    bad_ir_zero = copy.deepcopy(base_rt)
    bad_ir_zero["trade_fleet_profiles"]["relaxed"]["initial_fleet_review_min_day_min"] = 0
    issues_zero = validate_world_data(
        dataclasses.replace(
            bundle, rules=dataclasses.replace(bundle.rules, rival_tycoon_raw=bad_ir_zero)
        )
    )
    assert any("initial_fleet_review_min_day_min" in str(x) for x in issues_zero)

    bad_ir_order = copy.deepcopy(base_rt)
    bad_ir_order["trade_fleet_profiles"]["cutthroat"]["initial_fleet_review_min_day_min"] = 25
    bad_ir_order["trade_fleet_profiles"]["cutthroat"]["initial_fleet_review_min_day_max"] = 20
    issues_ord = validate_world_data(
        dataclasses.replace(
            bundle, rules=dataclasses.replace(bundle.rules, rival_tycoon_raw=bad_ir_order)
        )
    )
    assert any(
        "1 <= initial_fleet_review_min_day_min <= initial_fleet_review_min_day_max"
        in str(x)
        for x in issues_ord
    )


def test_g39_w1a_deterministic_initial_review_day_vectors() -> None:
    vectors = [
        (42, "trader_east", 30, 45, 34),
        (42, "trader_west", 30, 45, 36),
        (20260401, "rival_he", 80, 120, 86),
        (7, "ming_海商_1", 10, 20, 19),
        (999, "rival_alpha", 30, 30, 30),
        (999, "rival_alpha", 0, 0, 0),
    ]
    for seed, acct, lo, hi, want in vectors:
        got_fn = compute_deterministic_initial_review_day(seed, acct, lo, hi)
        got_cls = RivalFleetEvolver.compute_deterministic_initial_review_day(
            seed, acct, lo, hi
        )
        assert got_fn == want
        assert got_cls == want


def test_g39_w1a_plan_trade_route_caps_goods_both_fast_and_exact() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=4,
        rival_difficulty_preset="standard",
    )
    w = built.world
    ai = built.trader_ai
    cids = sorted(w.list_city_ids())
    origin_id = cids[0]
    dest_id = cids[1]
    origin_intel = capture_live_city_intel(w, origin_id, current_tick=w.current_tick)
    dest_intel = capture_live_city_intel(w, dest_id, current_tick=w.current_tick)

    for perf_fast in (False, True):
        cfg = TraderAIConfig(
            min_dispatch_profit=Fraction(0, 1),
            min_dispatch_roi=Fraction(0, 1),
            idle_recheck_ticks=ai.config.idle_recheck_ticks,
            hop_discount_step=ai.config.hop_discount_step,
            min_discount_floor_ratio=ai.config.min_discount_floor_ratio,
            max_cargo_hops=ai.config.max_cargo_hops,
            max_cargo_hold_ticks=ai.config.max_cargo_hold_ticks,
            voyage_consumption_projection_ratio=ai.config.voyage_consumption_projection_ratio,
            perf_enabled=perf_fast,
            perf_enable_fast_candidate_pruning=perf_fast,
        )
        unlimited = plan_trade_route(
            origin_intel=origin_intel,
            dest_intel=dest_intel,
            travel_ticks=24,
            remaining_cargo_space=Fraction(500, 1),
            available_cash=Money(raw=1000000 * w.config.money_scale, scale=w.config.money_scale),
            unlimited_cash=False,
            per_good_spaces=w.config.per_good_cargo_spaces,
            default_good_cargo_space=w.config.default_good_cargo_space,
            leftover_goods=None,
            config=cfg,
            max_goods_per_dispatch=0,
        )
        capped_2 = plan_trade_route(
            origin_intel=origin_intel,
            dest_intel=dest_intel,
            travel_ticks=24,
            remaining_cargo_space=Fraction(500, 1),
            available_cash=Money(raw=1000000 * w.config.money_scale, scale=w.config.money_scale),
            unlimited_cash=False,
            per_good_spaces=w.config.per_good_cargo_spaces,
            default_good_cargo_space=w.config.default_good_cargo_space,
            leftover_goods=None,
            config=cfg,
            max_goods_per_dispatch=2,
        )
        capped_4 = plan_trade_route(
            origin_intel=origin_intel,
            dest_intel=dest_intel,
            travel_ticks=24,
            remaining_cargo_space=Fraction(500, 1),
            available_cash=Money(raw=1000000 * w.config.money_scale, scale=w.config.money_scale),
            unlimited_cash=False,
            per_good_spaces=w.config.per_good_cargo_spaces,
            default_good_cargo_space=w.config.default_good_cargo_space,
            leftover_goods=None,
            config=cfg,
            max_goods_per_dispatch=4,
        )
        assert len(capped_2.buy_quantities) <= 2
        assert len(capped_4.buy_quantities) <= 4
        assert len(capped_2.buy_quantities) <= len(unlimited.buy_quantities)


def test_g39_w1a_max_goods_scoping_and_live_tramp_dispatch() -> None:
    bundle = load_world_data(DATA_DIR)
    for preset, cap in (("relaxed", 1), ("standard", 2)):
        built = build_world_from_data(
            bundle,
            seed_override=42,
            rival_count=6,
            rival_starting_preset_id="wealthy",
            rival_difficulty_preset=preset,
        )
        w = built.world
        ai = built.trader_ai
        ev = w.rival_fleet_evolver
        assert ev is not None
        official_ids = set(w.official_staple_trader_ids)
        rival_ids = set(ev.active_rival_ids)

        # 作用域檢查：官督漕船回傳 0、自由跑商宿敵回傳 cap
        for fl in w.fleet_registry.list_fleets():
            oid = fl.owner_account.entity_id
            got = ai._max_goods_per_dispatch_for_fleet(w, fl)  # noqa: SLF001
            if oid in official_ids:
                assert got == 0
            elif oid in rival_ids and not w._has_active_auto_route(fl):  # noqa: SLF001
                assert got == cap

        # 實跑 15 天：驗證每次民商出航「新買貨種數 <= cap」（既有未賣完剩貨不被誤判）
        import silver_sim.trader_ai as tai

        orig_plan = tai.plan_trade_route
        max_buy_seen = 0
        calls_seen = 0

        def _spy_plan(*args, **kwargs):
            nonlocal max_buy_seen, calls_seen
            res = orig_plan(*args, **kwargs)
            mg = kwargs.get("max_goods_per_dispatch", 0)
            if mg > 0:
                calls_seen += 1
                cnt = len(res.buy_quantities)
                max_buy_seen = max(max_buy_seen, cnt)
                assert cnt <= mg, f"[{preset}] plan_trade_route bought {cnt} > {mg}: {res.buy_quantities}"
            return res

        tai.plan_trade_route = _spy_plan
        try:
            # 額外追蹤每艘民商船隊首航（空艙出發）實際載貨種類數 <= cap
            first_sail_checked: set[str] = set()
            for _ in range(15):
                w.advance_day()
                for fl in w.fleet_registry.list_fleets():
                    oid = fl.owner_account.entity_id
                    if oid not in rival_ids:
                        continue
                    if w._has_active_auto_route(fl):  # noqa: SLF001
                        continue
                    if fl.fleet_id in first_sail_checked:
                        continue
                    active = [
                        g for g in fl.cargo_hold.list_active_goods()
                        if fl.cargo_hold.quantity_of(g).raw > 0
                    ]
                    if active:
                        first_sail_checked.add(fl.fleet_id)
                        assert len(active) <= cap, (
                            f"[{preset}] first voyage {fl.fleet_id} loaded {len(active)} goods > {cap}: {active}"
                        )
            assert calls_seen >= 1, f"[{preset}] expected at least one capped plan_trade_route call"
            assert max_buy_seen >= 1, f"[{preset}] expected at least one rival cargo purchase"
            assert len(first_sail_checked) >= 1, f"[{preset}] expected at least one rival first voyage"
        finally:
            tai.plan_trade_route = orig_plan


def test_g39_w1a_standard_initial_review_buffer_and_saveload_determinism() -> None:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=6,
        rival_starting_preset_id="wealthy",
        rival_difficulty_preset="standard",
    )
    w = built.world
    ev = w.rival_fleet_evolver
    assert ev is not None
    # 資金充裕確保前 29 天是因首輪緩衝擋下，而非因沒錢
    for tid in ev.active_rival_ids:
        _fund_account(w, AccountId(AccountType.TRADER, tid), 300000, day_index=1)

    expected_init_days = {
        tid: compute_deterministic_initial_review_day(w.world_seed, tid, 75, 95)
        for tid in ev.active_rival_ids
    }
    assert all(75 <= d <= 95 for d in expected_init_days.values())
    assert len(set(expected_init_days.values())) > 1

    # Days 0..74: zero orders placed by rival fleet evolver
    for day in range(0, 75):
        ev.on_day_end(w, day_index=day, tick_idx=day * 24)
        assert ev.telemetry["track_a_orders"] + ev.telemetry["track_b_orders"] == 0, (
            f"unexpected order placed on day {day}"
        )

    # Save/load mid-buffer (day 29) and compare branch vs original through day 46
    saved = w.export_save_state()
    built_fork = build_world_from_data(
        bundle,
        seed_override=42,
        rival_count=6,
        rival_starting_preset_id="wealthy",
        rival_difficulty_preset="standard",
    )
    w_fork = built_fork.world
    for tid in w_fork.rival_fleet_evolver.active_rival_ids:
        _fund_account(w_fork, AccountId(AccountType.TRADER, tid), 300000, day_index=1)
    w_fork.restore_save_state(saved)
    ev_fork = w_fork.rival_fleet_evolver
    assert ev_fork is not None

    placed_on_days_orig: dict[str, int] = {}
    placed_on_days_fork: dict[str, int] = {}
    prev_orig = 0
    prev_fork = 0
    for day in range(75, 96):
        ev.on_day_end(w, day_index=day, tick_idx=day * 24)
        ev_fork.on_day_end(w_fork, day_index=day, tick_idx=day * 24)
        cur_orig = ev.telemetry["track_a_orders"] + ev.telemetry["track_b_orders"]
        cur_fork = (
            ev_fork.telemetry["track_a_orders"] + ev_fork.telemetry["track_b_orders"]
        )
        assert cur_orig == cur_fork
        if cur_orig > prev_orig:
            placed_on_days_orig[str(day)] = cur_orig - prev_orig
        if cur_fork > prev_fork:
            placed_on_days_fork[str(day)] = cur_fork - prev_fork
        prev_orig = cur_orig
        prev_fork = cur_fork

    assert prev_orig > 0, "expected standard rivals to start placing orders in days 75..95"
    assert placed_on_days_orig == placed_on_days_fork
    assert ev.snapshot_state() == ev_fork.snapshot_state()
