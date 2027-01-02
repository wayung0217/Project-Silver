"""G43-P6 專項單元測試：`P2_RegionalBoom_4Tier` 參數落盤、官船米鹽生命線排序與 Tier 0 混裝上限豁免。"""

from __future__ import annotations

import json
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.fixed_point import Quantity
from silver_sim.official_staple_service import DEFAULT_STAPLE_RELAY_HUB_PORTS
from silver_sim.world_data import build_world_from_data, load_world_data

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"

EXPECTED_14_HUBS: tuple[str, ...] = (
    "ningbo",
    "hongkong",
    "anping",
    "melaka",
    "nagasaki",
    "hoian",
    "manila",
    "makassar",
    "dengzhou",
    "yuegang",
    "busan",
    "ayutthaya",
    "batavia",
    "naha",
)


def _assert_no_raw_float(obj: Any, path: str = "$") -> None:
    assert not isinstance(obj, float), f"StrictJson 禁止裸 float：{path}={obj!r}"
    if isinstance(obj, dict):
        for k, v in obj.items():
            _assert_no_raw_float(v, f"{path}.{k}")
    elif isinstance(obj, list):
        for idx, item in enumerate(obj):
            _assert_no_raw_float(item, f"{path}[{idx}]")


def _set_city_stock_days(world: Any, city_id: str, good_id: str, days: Fraction) -> None:
    city = world.get_city(city_id)
    q_scale = world.config.qty_scale
    ref = city.market.pricing_reference_rate.consumption_of(good_id)
    target = Quantity.from_fraction_floor(ref * days, q_scale)
    cur = city.city_warehouse.quantity_of(good_id)
    if cur.raw < target.raw:
        city.city_warehouse.deposit(
            good_id, Quantity(target.raw - cur.raw, q_scale), Fraction(10, 1)
        )
    elif cur.raw > target.raw:
        city.city_warehouse.withdraw(good_id, Quantity(cur.raw - target.raw, q_scale))


def _set_city_stock_units(world: Any, city_id: str, good_id: str, units: int) -> None:
    city = world.get_city(city_id)
    q_scale = world.config.qty_scale
    target_raw = units * q_scale
    cur_raw = city.city_warehouse.quantity_of(good_id).raw
    if cur_raw < target_raw:
        city.city_warehouse.deposit(
            good_id, Quantity(target_raw - cur_raw, q_scale), Fraction(10, 1)
        )
    elif cur_raw > target_raw:
        city.city_warehouse.withdraw(good_id, Quantity(cur_raw - target_raw, q_scale))


def _build_clean_world() -> Any:
    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=42, rival_count=0)
    return built.world


def test_g43_p6_data_tuning_and_strict_json() -> None:
    rules_raw = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    recipes_raw = json.loads((DATA_DIR / "recipes.json").read_text(encoding="utf-8"))
    cons_raw = json.loads((DATA_DIR / "consumption.json").read_text(encoding="utf-8"))

    _assert_no_raw_float(rules_raw, "economy_rules")
    _assert_no_raw_float(recipes_raw, "recipes")
    _assert_no_raw_float(cons_raw, "consumption")

    assert DEFAULT_STAPLE_RELAY_HUB_PORTS == EXPECTED_14_HUBS
    os_cfg = rules_raw["official_staple_service"]
    assert os_cfg["emergency_stock_days"] == "9"
    assert os_cfg["emergency_target_stock_days"] == "15"
    assert os_cfg["staple_relay_hub_trigger_days"] == "12"
    assert os_cfg["staple_relay_hub_target_days"] == "18"
    assert os_cfg["staple_relay_hub_origin_min_days"] == "11"
    assert os_cfg["staple_relay_hub_origin_reserve_days"] == "9"
    assert set(os_cfg["staple_relay_goods"]) == {"rice", "salt", "tea", "sugar"}
    assert tuple(os_cfg["staple_relay_hub_ports"]) == EXPECTED_14_HUBS

    assert rules_raw["city_expansion"]["lord_allow_higher_tier_workshops"] is True
    assert rules_raw["satisfaction"]["base_cap"] == "86"

    steady = rules_raw["rival_tycoon"]["industry_profiles"]["steady"]
    assert steady["max_warehouses_general"] == 2
    assert steady["max_warehouses_wealthy"] == 4

    ws_rice = next(r for r in recipes_raw["recipes"] if r["recipe_id"] == "ws_rice")
    # G43-P7 C12+T3B 定案：「12-9-6-3」整數配方 ws_rice 為 0.4（滿編日產 12）
    assert ws_rice["output_per_worker_per_day"] == "0.4"

    poor_bonus = cons_raw["consumer_good_bonuses"]["poor"]
    assert poor_bonus["tea"] == "14"
    assert poor_bonus["sugar"] == "14"


def test_g43_p6_tier0_rice_salt_prioritized_over_more_urgent_tea_sugar() -> None:
    world = _build_clean_world()
    svc = world.official_staple_service
    assert svc is not None
    fl = world.fleet_registry.get_fleet("official_staple_09_fleet")  # hoian <-> manila
    cfg = svc.config

    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(25, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(25, 1))

    # 讓 tea / sugar 急迫度遠高於 rice / salt（皆屬 Tier 0），並確保四品都有足夠需求
    _set_city_stock_days(world, "hoian", "rice", Fraction(40, 1))
    _set_city_stock_days(world, "hoian", "salt", Fraction(40, 1))
    _set_city_stock_days(world, "hoian", "tea", Fraction(40, 1))
    _set_city_stock_days(world, "hoian", "sugar", Fraction(40, 1))

    _set_city_stock_days(world, "manila", "rice", Fraction(7, 1))
    _set_city_stock_days(world, "manila", "salt", Fraction(7, 1))
    _set_city_stock_days(world, "manila", "tea", Fraction(1, 2))
    _set_city_stock_days(world, "manila", "sugar", Fraction(1, 2))

    picks, is_em = svc._plan_loads(world, "hoian", "manila", fl)  # noqa: SLF001
    assert is_em is True
    assert picks, "expected non-empty emergency picks"
    # 同一 Tier 0 下 rice / salt 必排在 tea / sugar 之前，且不受 35% 混裝上限切割
    pick_map = dict(picks)
    assert "rice" in pick_map
    picked_goods = [gid for gid, _ in picks]
    if "tea" in pick_map:
        assert picked_goods.index("rice") < picked_goods.index("tea")
    if "sugar" in pick_map:
        assert picked_goods.index("rice") < picked_goods.index("sugar")
    # 確認沒有被 tea / sugar 搶走第一順位；rice 吃滿需求或剩餘艙容
    free_space = fl.remaining_cargo_space(
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_space=world.config.default_good_cargo_space,
    )
    rice_unit_space = world.config.per_good_cargo_spaces.get(
        "rice", world.config.default_good_cargo_space
    )
    rice_cap = int(free_space // rice_unit_space)
    manila_rice_ref = world.get_city("manila").market.pricing_reference_rate.consumption_of("rice")
    manila_rice_qty = (
        world.get_city("manila").city_warehouse.quantity_of("rice").to_fraction()
    )
    rice_need = int((manila_rice_ref * cfg.staple_relay_hub_target_days - manila_rice_qty) + Fraction(999, 1000))
    assert pick_map["rice"] >= min(rice_cap, max(0, rice_need - 1))


def test_g43_p6_pass1_cap_exemption_scope() -> None:
    world = _build_clean_world()
    svc = world.official_staple_service
    assert svc is not None
    fl = world.fleet_registry.get_fleet("official_staple_09_fleet")  # hoian <-> manila
    cfg = svc.config
    free_space = fl.remaining_cargo_space(
        per_good_spaces=world.config.per_good_cargo_spaces,
        default_space=world.config.default_good_cargo_space,
    )

    # (A) Tier 0 米 + 茶（候選 >= 2 項）：米應突破第一輪 35% 上限，直接裝滿所需艙容或需求
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(25, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(25, 1))
    _set_city_stock_units(world, "hoian", "rice", 1000)
    _set_city_stock_units(world, "hoian", "tea", 1000)
    _set_city_stock_days(world, "manila", "rice", Fraction(2, 1))
    _set_city_stock_days(world, "manila", "tea", Fraction(2, 1))

    # 讓米需求本身 >= free_space（直接驗突破 35% 且吃滿整艙）
    rice_unit_sp = world.config.per_good_cargo_spaces.get(
        "rice", world.config.default_good_cargo_space
    )
    manila = world.get_city("manila")
    rice_ref = manila.market.pricing_reference_rate.consumption_of("rice")
    need_if_2d = rice_ref * (cfg.staple_relay_hub_target_days - Fraction(2, 1))
    picks_a, is_em_a = svc._plan_loads(world, "hoian", "manila", fl)  # noqa: SLF001
    assert is_em_a is True
    map_a = dict(picks_a)
    rice_space_ratio = (Fraction(map_a["rice"], 1) * rice_unit_sp) / free_space
    assert rice_space_ratio > Fraction(35, 100) or Fraction(map_a["rice"], 1) >= need_if_2d - 1
    assert "rice" in map_a
    # 如果單靠米就足以裝滿整船，茶不應搶到第一輪 35%
    if need_if_2d * rice_unit_sp >= free_space:
        assert "tea" not in map_a

    # (B) Tier 0 茶 + 糖（無米鹽候選，候選 >= 2 項）：兩者仍須受第一輪 35% 混裝上限約束
    # 透過把 hoian 茶/糖拉到足以填滿整艙、且讓米鹽保持安全（不進入候選）
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(25, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(25, 1))
    # 調高馬尼拉對茶/糖的庫存缺口並確認兩者同時在 Tier 0
    _set_city_stock_days(world, "hoian", "tea", Fraction(200, 1))
    _set_city_stock_days(world, "hoian", "sugar", Fraction(200, 1))
    _set_city_stock_days(world, "manila", "tea", Fraction(0, 1))
    _set_city_stock_days(world, "manila", "sugar", Fraction(0, 1))
    # 僅在兩者合計需求超過free_space時才能區分 35% 混裝；若單品需求 < 35%，檢查確實兩品皆被裝入
    picks_b, is_em_b = svc._plan_loads(world, "hoian", "manila", fl)  # noqa: SLF001
    assert is_em_b is True
    map_b = dict(picks_b)
    assert "tea" in map_b and "sugar" in map_b
    tea_sp = world.config.per_good_cargo_spaces.get("tea", world.config.default_good_cargo_space)
    sugar_sp = world.config.per_good_cargo_spaces.get("sugar", world.config.default_good_cargo_space)
    tea_need = int(manila.market.pricing_reference_rate.consumption_of("tea") * cfg.staple_relay_hub_target_days)
    sugar_need = int(manila.market.pricing_reference_rate.consumption_of("sugar") * cfg.staple_relay_hub_target_days)
    if (
        Fraction(tea_need, 1) * tea_sp > free_space * Fraction(35, 100)
        and Fraction(sugar_need, 1) * sugar_sp > free_space * Fraction(35, 100)
    ):
        tea_ratio_b = (Fraction(map_b["tea"], 1) * tea_sp) / free_space
        sugar_ratio_b = (Fraction(map_b["sugar"], 1) * sugar_sp) / free_space
        # 第一順位（sugar，同急迫度字典序較前）為 35% + 剩餘 30% = 65%，第二順位（tea）保留 35%
        assert sugar_ratio_b <= Fraction(66, 100)
        assert tea_ratio_b >= Fraction(34, 100)

    # (C) Tier 2 樞紐備糧（米 + 鹽皆在 10 天，低於 12 天觸發線、高於 9 天急救線）：
    # 非 Tier 0 即使為米鹽也仍須受第一輪 35% 混裝上限約束，故兩品皆應被裝入
    for gid in cfg.allowed_goods:
        _set_city_stock_days(world, "hoian", gid, Fraction(25, 1))
        _set_city_stock_days(world, "manila", gid, Fraction(25, 1))
    _set_city_stock_days(world, "hoian", "rice", Fraction(30, 1))
    _set_city_stock_days(world, "hoian", "salt", Fraction(30, 1))
    _set_city_stock_days(world, "manila", "rice", Fraction(10, 1))
    _set_city_stock_days(world, "manila", "salt", Fraction(10, 1))

    picks_c, is_em_c = svc._plan_loads(world, "hoian", "manila", fl)  # noqa: SLF001
    assert is_em_c is False
    map_c = dict(picks_c)
    assert "rice" in map_c and "salt" in map_c
    salt_sp = world.config.per_good_cargo_spaces.get("salt", world.config.default_good_cargo_space)
    salt_ratio_c = (Fraction(map_c["salt"], 1) * salt_sp) / free_space
    rice_ratio_c = (Fraction(map_c["rice"], 1) * rice_unit_sp) / free_space
    assert rice_ratio_c <= Fraction(66, 100)
    assert salt_ratio_c > Fraction(0, 1)
