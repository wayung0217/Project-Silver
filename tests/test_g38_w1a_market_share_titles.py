"""G38 W1A 模組 C 市佔封號引擎暨 WorldData 驗證同步單元測試（純整數零浮點）。"""

from __future__ import annotations

import dataclasses
import json
from dataclasses import dataclass
from fractions import Fraction
from pathlib import Path
from typing import Any

import pytest

from silver_sim import (
    AccountId,
    AccountType,
    MarketShareEngine,
    build_world_from_data,
    load_world_data,
    parse_market_share_titles_config,
    validate_world_data,
)
from silver_sim.world_data import _parse_rules, resolve_rival_3d_profile

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

EXPECTED_WORLD_GOOD_TITLES = {
    "rice": "天下米王",
    "meat": "庖廚脯王",
    "salt": "四海鹽魁",
    "liquor": "瓊漿酒魁",
    "tea": "茗山茶宗",
    "tools": "百工鐵主",
    "sugar": "南溟糖主",
    "cloth": "機杼布王",
    "timber": "巨木山主",
    "tung_oil": "丹漆油宗",
    "bricks": "督窯總造",
    "weapons": "神機兵主",
    "ore": "百鍊礦主",
    "porcelain": "景德瓷魁",
    "hemp": "績麻大戶",
    "silk": "江南絲霸",
    "raw_silk": "湖絲總號",
    "lacquerware": "描金漆宗",
    "spices": "南洋椒主",
    "cannons": "震海炮王",
}


@dataclass(frozen=True)
class _FakeQty:
    raw: int


@dataclass(frozen=True)
class _FakeWorkshop:
    workshop_id: str
    owner_account: AccountId
    output_good_id: str
    full_output_qty: _FakeQty
    is_mothballed: bool = False


class _FakeCitySim:
    def __init__(self, workshops: list[_FakeWorkshop]) -> None:
        self._workshops = tuple(workshops)

    def workshops(self) -> tuple[_FakeWorkshop, ...]:
        return self._workshops


class _FakeWorld:
    def __init__(
        self,
        cities: dict[str, list[_FakeWorkshop]],
        official_staple_trader_ids: frozenset[str] = frozenset(),
    ) -> None:
        self._cities = {cid: _FakeCitySim(ws_list) for cid, ws_list in cities.items()}
        self._official_ids = official_staple_trader_ids

    def list_city_ids(self) -> tuple[str, ...]:
        return tuple(sorted(self._cities.keys()))

    def get_city(self, city_id: str) -> _FakeCitySim:
        return self._cities[city_id]

    def official_staple_trader_ids(self) -> frozenset[str]:
        return self._official_ids


def _make_engine(official_ids: tuple[str, ...] = ("official_staple_1",)) -> MarketShareEngine:
    bundle = load_world_data(DATA_DIR)
    assert bundle.rules.market_share_titles is not None
    city_to_circle = {c.city_id: (c.trade_circle_id or c.gov_id) for c in bundle.world_map.cities}
    circle_ports: dict[str, list[str]] = {}
    for cid, cir in city_to_circle.items():
        circle_ports.setdefault(cir, []).append(cid)
    return MarketShareEngine(
        bundle.rules.market_share_titles,
        good_tiers={g.good_id: g.tier for g in bundle.active_goods()},
        good_names_zh={g.good_id: g.name_zh_tw for g in bundle.active_goods()},
        city_to_circle=city_to_circle,
        circle_ports=circle_ports,
        circle_names_zh={gov.gov_id: gov.name_zh_tw for gov in bundle.world_map.governments},
        city_names_zh={c.city_id: c.name_zh_tw for c in bundle.world_map.cities},
        official_staple_trader_ids=official_ids,
    )


def _assert_no_floats(obj: Any) -> None:
    assert not isinstance(obj, float), f"禁止浮點數出現在快照中：{obj!r}"
    if isinstance(obj, dict):
        for k, v in obj.items():
            _assert_no_floats(k)
            _assert_no_floats(v)
    elif isinstance(obj, (list, tuple)):
        for x in obj:
            _assert_no_floats(x)


def _assert_no_slash_or_pipe(text: str) -> None:
    for bad in ("/", "／", "|", "｜"):
        assert bad not in text, f"頭銜禁止含斜線或管道符：{text!r}"


def test_real_world_data_loads_all_20_titles_and_validates() -> None:
    bundle = load_world_data(DATA_DIR)
    issues = validate_world_data(bundle)
    assert issues == (), f"真實資料驗證不應有錯誤：{issues}"

    ms_cfg = bundle.rules.market_share_titles
    assert ms_cfg is not None
    assert ms_cfg.city_min_share_bps == 6000
    assert ms_cfg.city_min_workshops == 2
    assert ms_cfg.circle_min_share_bps == 5000
    assert ms_cfg.circle_min_workshops == 3
    assert ms_cfg.circle_reveal_min_explored_ports == 3
    assert ms_cfg.world_min_share_bps == 4000
    assert ms_cfg.world_min_workshops == 4
    assert ms_cfg.world_reveal_min_explored_ports == 12
    assert ms_cfg.default_merchant_title == "行商字號"
    assert dict(ms_cfg.world_good_titles) == EXPECTED_WORLD_GOOD_TITLES
    for title in ms_cfg.world_good_titles.values():
        _assert_no_slash_or_pipe(title)

    built = build_world_from_data(bundle)
    assert built.market_share is not None
    assert isinstance(built.market_share, MarketShareEngine)


def test_parse_market_share_titles_strict_rejection() -> None:
    with pytest.raises(ValueError, match=r"rules\.market_share_titles"):
        parse_market_share_titles_config(None)

    raw_rules = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    bad_bps = dict(raw_rules["market_share_titles"])
    bad_bps["world_min_share_bps"] = 10001
    with pytest.raises(ValueError, match=r"rules\.market_share_titles\.world_min_share_bps"):
        parse_market_share_titles_config(bad_bps)

    bad_bool = dict(raw_rules["market_share_titles"])
    bad_bool["city_min_workshops"] = True
    with pytest.raises(ValueError, match=r"rules\.market_share_titles\.city_min_workshops"):
        parse_market_share_titles_config(bad_bool)

    bad_title = dict(raw_rules["market_share_titles"])
    bad_title["world_good_titles"] = dict(bad_title["world_good_titles"])
    bad_title["world_good_titles"]["rice"] = "   "
    with pytest.raises(ValueError, match=r"rules\.market_share_titles\.world_good_titles\.rice"):
        parse_market_share_titles_config(bad_title)


def test_integer_bps_floor_threshold_3999_vs_4000() -> None:
    p1 = AccountId(AccountType.PLAYER, "p1")
    r1 = AccountId(AccountType.TRADER, "rival_a")
    r2 = AccountId(AccountType.TRADER, "rival_b")
    r3 = AccountId(AccountType.TRADER, "rival_c")

    # 3999 bps -> fails 4000
    w_fail = _FakeWorld(
        {
            "ningbo": [_FakeWorkshop("w1", p1, "rice", _FakeQty(3999))],
            "hongkong": [_FakeWorkshop("w2", r1, "rice", _FakeQty(2001))],
            "anping": [_FakeWorkshop("w3", r2, "rice", _FakeQty(2000))],
            "manila": [_FakeWorkshop("w4", r3, "rice", _FakeQty(2000))],
        }
    )
    eng = _make_engine()
    eng.recompute(w_fail, 1)
    assert eng.snapshot()["world_tables"]["rice"]["top_share_bps"] == 3999
    assert eng.snapshot()["world_tables"]["rice"]["winner_owner_key"] == ""
    assert eng.get_merchant_title_summary("player:p1")["display_title"] == "行商字號"
    _assert_no_floats(eng.snapshot())

    # 4000 bps -> passes 4000 (total=10000, p1=4000, r1=2000, r2=2000, r3=2000)
    w_pass = _FakeWorld(
        {
            "ningbo": [_FakeWorkshop("w1", p1, "rice", _FakeQty(4000))],
            "hongkong": [_FakeWorkshop("w2", r1, "rice", _FakeQty(2000))],
            "anping": [_FakeWorkshop("w3", r2, "rice", _FakeQty(2000))],
            "manila": [_FakeWorkshop("w4", r3, "rice", _FakeQty(2000))],
        }
    )
    eng.recompute(w_pass, 2)
    summ = eng.get_merchant_title_summary("player:p1")
    assert eng.snapshot()["world_tables"]["rice"]["winner_share_bps"] == 4000
    assert summ["highest_tier"] == "world"
    assert summ["primary_title"] == "天下米王"
    assert summ["display_title"] == "天下米王"


def test_mothballed_and_construction_ignored_public_and_official_denominator_only() -> None:
    p1 = AccountId(AccountType.PLAYER, "p1")
    city_acct = AccountId(AccountType.CITY, "ningbo")
    lord_acct = AccountId(AccountType.CITY_LORD, "hongkong")
    off_acct = AccountId(AccountType.TRADER, "official_staple_1")

    # Mothballed workshop for p1 must count 0; construction sites are never in sim.workshops().
    # Here: public holds 6000 (60%), p1 holds 4000 active + 99999 mothballed.
    w1 = _FakeWorld(
        {
            "ningbo": [
                _FakeWorkshop("pub1", city_acct, "salt", _FakeQty(3000)),
                _FakeWorkshop("pub2", lord_acct, "salt", _FakeQty(3000)),
                _FakeWorkshop("p_act", p1, "salt", _FakeQty(4000)),
                _FakeWorkshop("p_moth", p1, "salt", _FakeQty(99999), is_mothballed=True),
            ]
        }
    )
    eng = _make_engine()
    eng.recompute(w1, 3)
    rec = eng.snapshot()["city_tables"]["ningbo"]["salt"]
    assert rec["total_workshops"] == 3
    assert rec["total_cap_raw"] == 10000
    assert rec["winner_owner_key"] == ""

    # Official staple dominates 100% of 2 workshops -> counts in denominator, never awarded
    w2 = _FakeWorld(
        {
            "hongkong": [
                _FakeWorkshop("o1", off_acct, "tea", _FakeQty(5000)),
                _FakeWorkshop("o2", off_acct, "tea", _FakeQty(5000)),
            ]
        },
        official_staple_trader_ids=frozenset({"official_staple_1"}),
    )
    eng.recompute(w2, 4)
    assert eng.snapshot()["city_tables"]["hongkong"]["tea"]["winner_owner_key"] == ""
    assert eng.get_merchant_title_summary("trader:official_staple_1")["display_title"] == "行商字號"

    # City lord dominates 100% of 2 workshops -> never awarded
    w3 = _FakeWorld(
        {
            "hongkong": [
                _FakeWorkshop("l1", lord_acct, "tea", _FakeQty(5000)),
                _FakeWorkshop("l2", lord_acct, "tea", _FakeQty(5000)),
            ]
        }
    )
    eng.recompute(w3, 5)
    assert eng.snapshot()["city_tables"]["hongkong"]["tea"]["winner_owner_key"] == ""
    assert eng.get_merchant_title_summary("city_lord:hongkong")["display_title"] == "行商字號"


def test_strict_first_place_tie_rejection() -> None:
    p1 = AccountId(AccountType.PLAYER, "p1")
    r1 = AccountId(AccountType.TRADER, "rival_a")
    city_acct = AccountId(AccountType.CITY_LORD, "ningbo")

    # Private vs private tie (5000 vs 5000 = 5000 bps each >= circle_min_share_bps 5000, 4 ws)
    w_pp = _FakeWorld(
        {
            "ningbo": [
                _FakeWorkshop("w1", p1, "rice", _FakeQty(2500)),
                _FakeWorkshop("w2", p1, "rice", _FakeQty(2500)),
            ],
            "hongkong": [
                _FakeWorkshop("w3", r1, "rice", _FakeQty(2500)),
                _FakeWorkshop("w4", r1, "rice", _FakeQty(2500)),
            ],
        }
    )
    eng = _make_engine()
    eng.recompute(w_pp, 1)
    assert eng.snapshot()["circle_tables"]["circle_ming"]["rice"]["is_tied_top"] is True
    assert eng.snapshot()["circle_tables"]["circle_ming"]["rice"]["winner_owner_key"] == ""
    assert eng.snapshot()["world_tables"]["rice"]["winner_owner_key"] == ""

    # Private vs public tie (4000 vs 4000 vs 2000 -> 4000 bps >= world 4000 bps, 4 ws)
    r2 = AccountId(AccountType.TRADER, "rival_b")
    w_ppub = _FakeWorld(
        {
            "ningbo": [_FakeWorkshop("w1", p1, "rice", _FakeQty(4000))],
            "hongkong": [_FakeWorkshop("w2", city_acct, "rice", _FakeQty(4000))],
            "anping": [
                _FakeWorkshop("w3", r1, "rice", _FakeQty(1000)),
                _FakeWorkshop("w4", r2, "rice", _FakeQty(1000)),
            ],
        }
    )
    eng.recompute(w_ppub, 2)
    assert eng.snapshot()["world_tables"]["rice"]["is_tied_top"] is True
    assert eng.snapshot()["world_tables"]["rice"]["winner_owner_key"] == ""


def test_minimum_workshop_counts_2_3_4() -> None:
    p1 = AccountId(AccountType.PLAYER, "p1")
    eng = _make_engine()

    # 1 workshop in city -> fails city (2), circle (3), world (4)
    eng.recompute(_FakeWorld({"ningbo": [_FakeWorkshop("w1", p1, "rice", _FakeQty(1000))]}), 1)
    assert eng.get_merchant_title_summary("player:p1")["highest_tier"] == "none"

    # 2 workshops in 1 city -> passes city only (fails circle 3, world 4)
    eng.recompute(
        _FakeWorld(
            {
                "ningbo": [
                    _FakeWorkshop("w1", p1, "rice", _FakeQty(1000)),
                    _FakeWorkshop("w2", p1, "rice", _FakeQty(1000)),
                ]
            }
        ),
        2,
    )
    s2 = eng.get_merchant_title_summary("player:p1")
    assert s2["highest_tier"] == "city"
    assert s2["primary_title"] == "寧波米獨佔"
    assert s2["city_title_count"] == 1
    assert s2["circle_title_count"] == 0
    assert s2["world_title_count"] == 0

    # 3 workshops in 1 circle -> passes circle & city (fails world 4)
    eng.recompute(
        _FakeWorld(
            {
                "ningbo": [_FakeWorkshop("w1", p1, "rice", _FakeQty(1000))],
                "hongkong": [_FakeWorkshop("w2", p1, "rice", _FakeQty(1000))],
                "yuegang": [_FakeWorkshop("w3", p1, "rice", _FakeQty(1000))],
            }
        ),
        3,
    )
    s3 = eng.get_merchant_title_summary("player:p1")
    assert s3["highest_tier"] == "circle"
    assert s3["primary_title"] == "大明市舶米霸主"
    assert s3["circle_title_count"] == 1
    assert s3["world_title_count"] == 0

    # 4 workshops -> passes world
    eng.recompute(
        _FakeWorld(
            {
                "ningbo": [_FakeWorkshop("w1", p1, "rice", _FakeQty(1000))],
                "hongkong": [_FakeWorkshop("w2", p1, "rice", _FakeQty(1000))],
                "yuegang": [_FakeWorkshop("w3", p1, "rice", _FakeQty(1000))],
                "manila": [_FakeWorkshop("w4", p1, "rice", _FakeQty(1000))],
            }
        ),
        4,
    )
    s4 = eng.get_merchant_title_summary("player:p1")
    assert s4["highest_tier"] == "world"
    assert s4["primary_title"] == "天下米王"
    assert s4["world_title_count"] == 1


def test_multi_seat_priority_and_display_format() -> None:
    p1 = AccountId(AccountType.PLAYER, "p1")
    r1 = AccountId(AccountType.TRADER, "rival_a")
    r2 = AccountId(AccountType.TRADER, "rival_b")
    eng = _make_engine()

    # Player wins 3 world titles:
    # - rice (tier 1, 10000 bps)
    # - silk (tier 3, 6000 bps) -> beats rice (tier 1) and lacquerware (tier 3, 5000 bps)
    # - lacquerware (tier 3, 5000 bps)
    # - porcelain (tier 3, 6000 bps) -> same tier & bps as silk, "porcelain" < "silk" so wins tie-break!
    world = _FakeWorld(
        {
            "ningbo": [
                _FakeWorkshop("ri1", p1, "rice", _FakeQty(1000)),
                _FakeWorkshop("ri2", p1, "rice", _FakeQty(1000)),
                _FakeWorkshop("ri3", p1, "rice", _FakeQty(1000)),
                _FakeWorkshop("ri4", p1, "rice", _FakeQty(1000)),
                _FakeWorkshop("sk1", p1, "silk", _FakeQty(6000)),
                _FakeWorkshop("sk2", r1, "silk", _FakeQty(2000)),
                _FakeWorkshop("sk3", r2, "silk", _FakeQty(1000)),
                _FakeWorkshop("sk4", r2, "silk", _FakeQty(1000)),
                _FakeWorkshop("po1", p1, "porcelain", _FakeQty(6000)),
                _FakeWorkshop("po2", r1, "porcelain", _FakeQty(2000)),
                _FakeWorkshop("po3", r2, "porcelain", _FakeQty(1000)),
                _FakeWorkshop("po4", r2, "porcelain", _FakeQty(1000)),
                _FakeWorkshop("la1", p1, "lacquerware", _FakeQty(5000)),
                _FakeWorkshop("la2", r1, "lacquerware", _FakeQty(2000)),
                _FakeWorkshop("la3", r2, "lacquerware", _FakeQty(2000)),
                _FakeWorkshop("la4", r2, "lacquerware", _FakeQty(1000)),
            ]
        }
    )
    eng.on_day_end(world, 10)
    summ = eng.get_merchant_title_summary("player:p1")
    assert summ["world_title_count"] == 4
    assert [t["good_id"] for t in summ["world_titles"]] == [
        "porcelain",
        "silk",
        "lacquerware",
        "rice",
    ]
    assert summ["primary_title"] == "景德瓷魁"
    assert summ["display_title"] == "景德瓷魁（兼領 3 席）"
    _assert_no_slash_or_pipe(summ["display_title"])


def test_fog_reveal_circle_japan_clamp_and_world_12_ports() -> None:
    eng = _make_engine()
    # circle_japan only has 2 ports: sakai, nagasaki
    assert eng.is_circle_revealed(["sakai"], "circle_japan") is False
    assert eng.is_circle_revealed(["sakai", "sakai"], "circle_japan") is False
    assert eng.is_circle_revealed(["sakai", "nagasaki"], "circle_japan") is True

    # circle_ming has 5 ports -> needs 3
    assert eng.is_circle_revealed(["ningbo", "hongkong"], "circle_ming") is False
    assert eng.is_circle_revealed(["ningbo", "hongkong", "yuegang"], "circle_ming") is True

    # unknown circle -> False
    assert eng.is_circle_revealed(["ningbo", "hongkong", "yuegang"], "no_such_circle") is False

    # world reveal needs 12 unique ports
    eleven = [f"p{i}" for i in range(11)]
    twelve = [f"p{i}" for i in range(12)]
    assert eng.is_world_revealed(eleven + ["p0", "p1"]) is False
    assert eng.is_world_revealed(twelve) is True


def test_save_restore_roundtrip_and_legacy_empty_fallback() -> None:
    p1 = AccountId(AccountType.PLAYER, "p1")
    eng = _make_engine()
    eng.recompute(
        _FakeWorld(
            {
                "hongkong": [
                    _FakeWorkshop("w1", p1, "tea", _FakeQty(1000)),
                    _FakeWorkshop("w2", p1, "tea", _FakeQty(1000)),
                ]
            }
        ),
        7,
    )
    exported = eng.export_save_state()
    _assert_no_floats(exported)
    roundtripped = json.loads(json.dumps(exported, ensure_ascii=False))

    eng2 = _make_engine()
    eng2.restore_save_state(roundtripped)
    assert eng2.last_computed_day == 7
    assert eng2.get_merchant_title_summary("player:p1")["display_title"] == "香港茶獨佔"

    # Empty legacy save resets cleanly
    eng2.restore_save_state({})
    assert eng2.last_computed_day == -1
    assert eng2.get_merchant_title_summary("player:p1")["display_title"] == "行商字號"
    eng2.restore_save_state(None)
    assert eng2.last_computed_day == -1


def test_world_data_validation_for_w1a_modules() -> None:
    bundle = load_world_data(DATA_DIR)

    # Module D: workshop_rebuild_*
    bad_ce = dataclasses.replace(
        bundle.rules.city_expansion,
        workshop_rebuild_cash_cost_multiplier=Fraction(0),
        workshop_rebuild_cooldown_days=-1,
        workshop_rebuild_loss_window_days=0,
        workshop_rebuild_ai_material_buffer_multiplier=Fraction(-1),
    )
    issues_d = validate_world_data(
        dataclasses.replace(bundle, rules=dataclasses.replace(bundle.rules, city_expansion=bad_ce))
    )
    for expected in (
        "rules.city_expansion.workshop_rebuild_cash_cost_multiplier",
        "rules.city_expansion.workshop_rebuild_cooldown_days",
        "rules.city_expansion.workshop_rebuild_loss_window_days",
        "rules.city_expansion.workshop_rebuild_ai_material_buffer_multiplier",
    ):
        assert any(expected in msg for msg in issues_d), (expected, issues_d)

    # Module B.2: official_staple_service commercial keys
    bad_os = dict(bundle.rules.official_staple_service_raw or {})
    bad_os["commercial_emergency_stock_days"] = "6"
    bad_os["commercial_emergency_target_stock_days"] = "4"
    bad_os["commercial_origin_min_reserve_days"] = "-1"
    bad_os["commercial_route_cooldown_ticks"] = -5
    issues_os = validate_world_data(
        dataclasses.replace(
            bundle, rules=dataclasses.replace(bundle.rules, official_staple_service_raw=bad_os)
        )
    )
    assert any(
        "rules.official_staple_service.commercial_emergency_target_stock_days" in msg
        for msg in issues_os
    )
    assert any(
        "rules.official_staple_service.commercial_origin_min_reserve_days" in msg
        for msg in issues_os
    )
    assert any(
        "rules.official_staple_service.commercial_route_cooldown_ticks" in msg
        for msg in issues_os
    )

    # Fail-fast float rejection in _parse_rules
    raw_rules = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    raw_rules["official_staple_service"]["commercial_emergency_stock_days"] = 2.5
    with pytest.raises(ValueError, match=r"rules\.official_staple_service"):
        _parse_rules(raw_rules)

    # Module B.1 & B.3: rival_tycoon resolve_rival_3d_profile and validation
    rt_raw = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))[
        "rival_tycoon"
    ]
    _, _, _, _, merged_std = resolve_rival_3d_profile(
        rt_raw, rival_difficulty_preset="standard"
    )
    assert merged_std["max_tramp_fleets"] == 2
    assert merged_std["liner_review_interval_days"] == 15
    assert merged_std["liner_empty_loop_replan_threshold"] == 2
    assert merged_std["max_concurrent_shipbuilding_orders_per_rival"] == 1
    assert merged_std["shipyard_queue_penalty_per_order"] == 40
    assert merged_std["shipyard_material_full_bonus"] == 60
    assert merged_std["shipyard_light_fallback_material_threshold_pct"] == 50

    bad_rt = json.loads(json.dumps(rt_raw))
    bad_rt["max_tramp_fleets"] = -1
    bad_rt["shipyard_light_fallback_material_threshold_pct"] = 101
    bad_rt["trade_fleet_profiles"]["standard"]["liner_empty_loop_replan_threshold"] = 0
    issues_rt = validate_world_data(
        dataclasses.replace(bundle, rules=dataclasses.replace(bundle.rules, rival_tycoon_raw=bad_rt))
    )
    assert any("rules.rival_tycoon.max_tramp_fleets" in msg for msg in issues_rt)
    assert any(
        "rules.rival_tycoon.shipyard_light_fallback_material_threshold_pct" in msg
        for msg in issues_rt
    )
    assert any(
        "rules.rival_tycoon.trade_fleet_profiles.standard.liner_empty_loop_replan_threshold"
        in msg
        for msg in issues_rt
    )

    # Module C: missing good title rejected by validate_world_data
    assert bundle.rules.market_share_titles is not None
    missing_titles = dict(bundle.rules.market_share_titles.world_good_titles)
    missing_titles.pop("cannons")
    bad_ms = dataclasses.replace(
        bundle.rules.market_share_titles, world_good_titles=missing_titles
    )
    issues_ms = validate_world_data(
        dataclasses.replace(bundle, rules=dataclasses.replace(bundle.rules, market_share_titles=bad_ms))
    )
    assert any(
        "rules.market_share_titles.world_good_titles" in msg and "cannons" in msg
        for msg in issues_ms
    )
