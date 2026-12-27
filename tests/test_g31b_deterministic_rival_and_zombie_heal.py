"""《白銀世紀》G31B 宿敵確定性雜湊與超編閒置空艙船隊拆船整併自癒專項測試。"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

from silver_sim.fleet import Ship
from silver_sim.ledger import AccountId, AccountType
from silver_sim.rival_fleet_evolver import _deterministic_str_hash
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = Path(__file__).resolve().parent.parent / "data"


def _build_test_world(*, rival_count: int = 4, preset_id: str = "steady", seed: int = 42):
    bundle = load_world_data(DATA_DIR)
    return build_world_from_data(
        bundle,
        seed_override=seed,
        rival_count=rival_count,
        rival_starting_preset_id=preset_id,
    )


def _clone_ship(proto: Ship, ship_id: str) -> Ship:
    return Ship(
        ship_id=ship_id,
        ship_type=proto.ship_type,
        crew_count=proto.crew_count,
        hull_scale=proto.hull_scale,
        current_hull_raw=proto.current_hull_raw,
    )


def _assert_all_redlines(world, label: str = "") -> None:
    rep_m = world.ledger.verify_conservation(full_replay=True)
    assert rep_m.imbalance.raw == 0, f"[{label}] money imbalance={rep_m.imbalance.raw}"
    ae = world.accounting_engine
    if ae is not None:
        fr = ae.verify_fleet_to_owner_reconciliation(world)
        assert fr.max_abs_diff_raw == 0, f"[{label}] fleet recon max_abs_diff_raw={fr.max_abs_diff_raw}"


def test_deterministic_str_hash_and_cross_process_hashseed_invariance() -> None:
    for sample in ("", "ming_port", "quanzhou", "zhangzhou", "nanjing", "hangzhou"):
        expected = sum((i + 1) * ord(ch) for i, ch in enumerate(sample))
        assert _deterministic_str_hash(sample) == expected

    script = (
        "import json\n"
        "from fractions import Fraction\n"
        "from pathlib import Path\n"
        "from silver_sim.rival_fleet_evolver import _deterministic_str_hash\n"
        "from silver_sim.world_data import build_world_from_data, load_world_data\n"
        f"data_dir = Path({str(DATA_DIR)!r})\n"
        "bundle = load_world_data(data_dir)\n"
        "built = build_world_from_data(bundle, seed_override=42, rival_count=4, rival_starting_preset_id='steady')\n"
        "w = built.world\n"
        "ev = w.rival_fleet_evolver\n"
        "tid = ev.active_rival_ids[0]\n"
        "ports = sorted(w.sea_chart.list_port_ids())\n"
        "hashes = {pid: _deterministic_str_hash(pid) for pid in ports}\n"
        "picks = []\n"
        "for day in range(1, 16):\n"
        "    pick = ev._choose_best_ship_and_port(\n"
        "        w,\n"
        "        trader_id=tid,\n"
        "        cash_frac=Fraction(200000, 1),\n"
        "        owned_types=set(),\n"
        "        prefer_shallow=False,\n"
        "        allow_escort_for_fleet_speed=None,\n"
        "        budget_frac=Fraction(200000, 1),\n"
        "        day_index=day,\n"
        "    )\n"
        "    picks.append([day, list(pick) if pick is not None else None])\n"
        "print(json.dumps({'hashes': hashes, 'picks': picks}, sort_keys=True))\n"
    )

    src_dir = str(Path(__file__).resolve().parent.parent / "src")
    outputs: list[dict] = []
    for hash_seed in ("0", "999"):
        env = dict(os.environ)
        env["PYTHONHASHSEED"] = hash_seed
        env["PYTHONPATH"] = src_dir + (os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
        proc = subprocess.run(
            [sys.executable, "-c", script],
            env=env,
            capture_output=True,
            text=True,
            check=True,
        )
        outputs.append(json.loads(proc.stdout.strip()))

    assert outputs[0] == outputs[1]
    for pid, val in outputs[0]["hashes"].items():
        assert val == sum((i + 1) * ord(ch) for i, ch in enumerate(pid))


def test_zombie_heal_partial_transfer_when_combined_exceeds_max_ships() -> None:
    built = _build_test_world(rival_count=4, preset_id="steady")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    assert d.config.max_ships_per_fleet == 4
    assert d.config.trade_fleet_profiles["cutthroat"].max_ships_per_fleet == 5

    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001

    base_fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    proto = base_fl.ships[0]

    # 將既有船隊擴至 3 艘（s1, s2, s3），並另建同港空艙船隊共 3 艘（s4, s5, s6）
    base_extra_1 = _clone_ship(proto, f"{tid}_z_a2")
    base_extra_2 = _clone_ship(proto, f"{tid}_z_a3")
    w.fleet_registry.add_ship_to_fleet(base_fl.fleet_id, base_extra_1)
    w.fleet_registry.reserve_ship_id(base_extra_1.ship_id)
    w.fleet_registry.add_ship_to_fleet(base_fl.fleet_id, base_extra_2)
    w.fleet_registry.reserve_ship_id(base_extra_2.ship_id)

    donor_ships = (
        _clone_ship(proto, f"{tid}_z_b1"),
        _clone_ship(proto, f"{tid}_z_b2"),
        _clone_ship(proto, f"{tid}_z_b3"),
    )
    donor_fl = w.fleet_registry.create_fleet(
        f"{tid}_test_idle_donor_3",
        owner_account=acct,
        port_id=home,
        ships=donor_ships,
        sea_chart=w.sea_chart,
        home_port_id=home,
    )

    owner_fleets_before = sorted(
        (f for f in w.fleet_registry.list_fleets() if f.owner_account == acct),
        key=lambda f: (-len(f.ships), f.fleet_id),
    )
    assert [len(f.ships) for f in owner_fleets_before] == [3, 3]
    target_before, donor_before = owner_fleets_before[0], owner_fleets_before[1]
    all_ship_ids_before = {sh.ship_id for f in owner_fleets_before for sh in f.ships}
    expected_moved_ids = {sh.ship_id for sh in donor_before.ships[-1:]}
    expected_kept_ids = {sh.ship_id for sh in donor_before.ships[:-1]}

    threshold = d.config.zombie_idle_days_threshold
    for fl in owner_fleets_before:
        d._fleet_idle_days[fl.fleet_id] = threshold + 5  # noqa: SLF001
        d._fleet_last_state[fl.fleet_id] = (home, False, 0)  # noqa: SLF001

    d._update_idle_and_heal_zombies(w, 40, 960)  # noqa: SLF001

    remaining = sorted(
        (f for f in w.fleet_registry.list_fleets() if f.owner_account == acct),
        key=lambda f: (-len(f.ships), f.fleet_id),
    )
    assert len(remaining) == 2
    assert all(len(f.ships) > 0 for f in remaining)
    assert [len(f.ships) for f in remaining] == [4, 2]

    target_after = w.fleet_registry.get_fleet(target_before.fleet_id)
    donor_after = w.fleet_registry.get_fleet(donor_before.fleet_id)
    assert len(target_after.ships) == 4
    assert len(donor_after.ships) == 2
    assert expected_moved_ids.issubset({sh.ship_id for sh in target_after.ships})
    assert {sh.ship_id for sh in donor_after.ships} == expected_kept_ids

    all_ship_ids_after = {sh.ship_id for f in remaining for sh in f.ships}
    assert all_ship_ids_after == all_ship_ids_before
    assert all_ship_ids_after.issubset(w.fleet_registry._ship_ids)  # noqa: SLF001

    assert d._fleet_idle_days[target_after.fleet_id] == 0  # noqa: SLF001
    assert d._fleet_idle_days[donor_after.fleet_id] == 0  # noqa: SLF001
    assert d.telemetry["fleets_consolidated"] >= 1
    _assert_all_redlines(w, "zombie_partial_transfer")


def test_zombie_heal_full_merge_when_combined_within_max_ships() -> None:
    built = _build_test_world(rival_count=4, preset_id="steady")
    w = built.world
    d = w.rival_tycoon_director
    assert d is not None
    assert d.config.max_ships_per_fleet == 4
    assert d.config.trade_fleet_profiles["cutthroat"].max_ships_per_fleet == 5

    tid = d.active_rival_ids[0]
    acct = AccountId(AccountType.TRADER, tid)
    home = d._rival_home_ports[tid]  # noqa: SLF001

    base_fl = next(f for f in w.fleet_registry.list_fleets() if f.owner_account == acct)
    proto = base_fl.ships[0]

    base_extra = _clone_ship(proto, f"{tid}_fm_a2")
    w.fleet_registry.add_ship_to_fleet(base_fl.fleet_id, base_extra)
    w.fleet_registry.reserve_ship_id(base_extra.ship_id)

    donor_ships = (
        _clone_ship(proto, f"{tid}_fm_b1"),
        _clone_ship(proto, f"{tid}_fm_b2"),
    )
    donor_fl = w.fleet_registry.create_fleet(
        f"{tid}_test_idle_donor_2",
        owner_account=acct,
        port_id=home,
        ships=donor_ships,
        sea_chart=w.sea_chart,
        home_port_id=home,
    )

    owner_fleets_before = sorted(
        (f for f in w.fleet_registry.list_fleets() if f.owner_account == acct),
        key=lambda f: (-len(f.ships), f.fleet_id),
    )
    assert [len(f.ships) for f in owner_fleets_before] == [2, 2]
    target_before, donor_before = owner_fleets_before[0], owner_fleets_before[1]
    all_ship_ids_before = {sh.ship_id for f in owner_fleets_before for sh in f.ships}

    threshold = d.config.zombie_idle_days_threshold
    for fl in owner_fleets_before:
        d._fleet_idle_days[fl.fleet_id] = threshold + 5  # noqa: SLF001
        d._fleet_last_state[fl.fleet_id] = (home, False, 0)  # noqa: SLF001

    d._update_idle_and_heal_zombies(w, 40, 960)  # noqa: SLF001

    remaining = [f for f in w.fleet_registry.list_fleets() if f.owner_account == acct]
    assert len(remaining) == 1
    assert remaining[0].fleet_id == target_before.fleet_id
    assert len(remaining[0].ships) == 4
    assert not w.fleet_registry.has_fleet(donor_before.fleet_id)
    assert donor_before.fleet_id not in d._fleet_idle_days  # noqa: SLF001
    assert donor_before.fleet_id not in d._fleet_last_state  # noqa: SLF001
    assert d._fleet_idle_days[target_before.fleet_id] == 0  # noqa: SLF001

    all_ship_ids_after = {sh.ship_id for sh in remaining[0].ships}
    assert all_ship_ids_after == all_ship_ids_before
    assert all_ship_ids_after.issubset(w.fleet_registry._ship_ids)  # noqa: SLF001
    assert d.telemetry["fleets_consolidated"] >= 1
    _assert_all_redlines(w, "zombie_full_merge")
