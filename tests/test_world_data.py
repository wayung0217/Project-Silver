"""測試跨引擎通用 `data/` 資料檔載入、靜態防呆驗證與 F4 多政府建世運作。"""

from __future__ import annotations

import dataclasses
import json
from fractions import Fraction
from pathlib import Path
from typing import Any

import pytest

from silver_sim import (
    AccountId,
    AccountType,
    Money,
    PriceBand,
    Quantity,
    ResidentClass,
    SeaNodeType,
    WorldDataBundle,
    WorldDataValidationError,
    build_world_from_data,
    compute_base_price_processing_costs,
    compute_min_production_costs,
    load_world_data,
    parse_exact_fraction,
    validate_world_data,
)
from silver_sim.world_data import CityShipyardData, HullWearRepairRulesData

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"


def _load_bundle() -> WorldDataBundle:
    return load_world_data(DATA_DIR)


# === 一、真實 `data/` 資料檔完整載入與規格斷言 ===


def test_load_real_world_data_counts_and_structure() -> None:
    bundle = _load_bundle()
    assert validate_world_data(bundle) == ()

    goods_map = bundle.goods_by_id()
    assert len(bundle.goods) == 20
    active_goods = bundle.active_goods()
    assert len(active_goods) == 20
    reserved_ids = {g.good_id for g in bundle.goods if not g.active_in_simulation}
    assert reserved_ids == set()

    assert len(bundle.recipes) == 20
    assert len(bundle.ship_types) == 8

    wm = bundle.world_map
    ports = [n for n in wm.nodes if n.node_type is SeaNodeType.PORT]
    chokepoints = [n for n in wm.nodes if n.node_type is SeaNodeType.CHOKEPOINT]
    assert len(ports) == 18
    assert len(chokepoints) == 13
    assert len(wm.cities) == 18
    assert len(wm.governments) == 5


def test_ming_no_salt_specialty_counts_and_l3a3_uniform_tax_with_gov_hongkong() -> None:
    bundle = _load_bundle()
    cities = bundle.cities_by_id()
    govs = {g.gov_id: g for g in bundle.world_map.governments}

    ming_cities = ("dengzhou", "ningbo", "yuegang", "yazhou")
    for cid in ming_cities:
        assert "salt" not in cities[cid].specialty_goods
        assert cities[cid].gov_id == "circle_ming"

    goods_map = bundle.goods_by_id()
    assert govs["circle_ming"].default_trade_tax_rate == Fraction(2, 100)
    for cid, city in cities.items():
        active_specs = [
            gid for gid in city.specialty_goods if goods_map[gid].active_in_simulation
        ]
        assert 4 <= len(active_specs) <= 7, f"{cid} 啟用特產數量不在 4-7 之間"
        if cid == "hongkong":
            assert city.gov_id == "circle_ming"
            assert city.trade_circle_id == "circle_ming"
            assert city.local_polity_label == "大明朝廷"
        assert city.trade_tax_rate == Fraction(2, 100)


def test_specific_recipes_and_ship_tier_material_rules() -> None:
    bundle = _load_bundle()
    goods_map = bundle.goods_by_id()
    recipes_by_out = bundle.recipes_by_output_good()

    # 磚瓦放貧民且無原料
    assert goods_map["bricks"].tier == 1
    assert recipes_by_out["bricks"].worker_class is ResidentClass.POOR
    assert dict(recipes_by_out["bricks"].inputs_per_worker_per_day) == {}

    # 工具僅用金屬礦
    assert goods_map["tools"].tier == 2
    assert recipes_by_out["tools"].worker_class is ResidentClass.MIDDLE
    assert set(recipes_by_out["tools"].inputs_per_worker_per_day.keys()) == {"ore"}

    # 肉放二級中產且原料為鹽
    assert goods_map["meat"].tier == 2
    assert recipes_by_out["meat"].worker_class is ResidentClass.MIDDLE
    assert set(recipes_by_out["meat"].inputs_per_worker_per_day.keys()) == {"salt"}

    # 8 種史實特色船型材料、吃水、火炮、用途與兩段式水手編制規則
    from silver_sim.fleet import DraftClass, ShipRole

    ships_map = bundle.ship_types_by_id()
    assert set(ships_map.keys()) == {
        "niaochuan",
        "shachuan",
        "fuchuan",
        "guangchuan",
        "galleon",
        "sekibune",
        "geobukseon",
        "lancaran",
    }
    shallow_ships = {
        sid for sid, st in ships_map.items() if st.draft_class is DraftClass.SHALLOW
    }
    deep_ships = {
        sid for sid, st in ships_map.items() if st.draft_class is DraftClass.DEEP
    }
    assert shallow_ships == {"niaochuan", "shachuan", "sekibune", "lancaran"}
    assert deep_ships == {"fuchuan", "guangchuan", "galleon", "geobukseon"}

    niao = ships_map["niaochuan"]
    assert niao.ship_role is ShipRole.TRADE
    assert niao.buildable is True
    assert not niao.has_cannons
    assert (niao.min_crew, niao.standard_crew, niao.max_crew) == (10, 10, 14)
    assert "cannons" not in niao.build_materials

    guang = ships_map["guangchuan"]
    assert guang.ship_role is ShipRole.ARMED_TRADE
    assert guang.has_cannons and guang.cannons == 12
    assert guang.build_materials["cannons"] == Fraction(12, 1)

    lanc = ships_map["lancaran"]
    assert lanc.ship_role is ShipRole.PIRATE_EXCLUSIVE
    assert lanc.buildable is False
    assert lanc.capturable is True

    for st in bundle.ship_types:
        assert st.standard_crew == st.min_crew
        assert st.max_crew > st.min_crew
        assert st.effective_reference_price > 0
        if st.buildable and st.cannons > 0:
            assert st.build_materials.get("cannons") == Fraction(st.cannons, 1)


def test_all_twenty_goods_pass_b2_anti_arbitrage_margin() -> None:
    bundle = _load_bundle()
    min_costs = compute_min_production_costs(bundle)
    assert len(min_costs) == 20

    rules = bundle.rules
    for g in bundle.goods:
        floor = g.resolved_floor(rules.default_floor_ratio_of_base)
        ceiling = g.resolved_ceiling(rules.default_ceiling_ratio_of_base)
        min_cost = min_costs[g.good_id]
        assert 0 <= floor < min_cost < g.base_price < ceiling, (
            f"{g.good_id}: floor={floor}, cost={min_cost}, "
            f"base={g.base_price}, ceiling={ceiling}"
        )


# === 二、靜態防呆負向測試（精準攔截至少 10 類破壞情境） ===


def test_rejects_json_float_in_file_and_direct_parser(tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="浮點數"):
        parse_exact_fraction(0.25, field_name="test_val")

    for p in DATA_DIR.glob("*.json"):
        (tmp_path / p.name).write_text(p.read_text(encoding="utf-8"), encoding="utf-8")

    goods_json = json.loads((tmp_path / "goods.json").read_text(encoding="utf-8"))
    goods_json["goods"][0]["elasticity"] = 0.35
    (tmp_path / "goods.json").write_text(json.dumps(goods_json), encoding="utf-8")

    with pytest.raises(WorldDataValidationError, match="浮點數"):
        load_world_data(tmp_path)


def test_rejects_unknown_good_id() -> None:
    bundle = _load_bundle()
    bad_recipes = list(bundle.recipes)
    r0 = bad_recipes[0]
    bad_recipes[0] = dataclasses.replace(
        r0, inputs_per_worker_per_day={"nonexistent_good": Fraction(1, 2)}
    )
    bad_bundle = dataclasses.replace(bundle, recipes=tuple(bad_recipes))
    issues = validate_world_data(bad_bundle)
    assert any("未知原料" in msg for msg in issues)


def test_rejects_chicken_and_egg_violation() -> None:
    bundle = _load_bundle()
    per_cap = {cls: dict(m) for cls, m in bundle.consumption.per_capita_daily.items()}
    per_cap[ResidentClass.POOR]["tools"] = Fraction(1, 20)
    bonuses = {cls: dict(m) for cls, m in bundle.consumption.consumer_good_bonuses.items()}
    bonuses[ResidentClass.POOR]["tools"] = Fraction(5, 1)
    bad_cons = dataclasses.replace(
        bundle.consumption,
        per_capita_daily=per_cap,
        consumer_good_bonuses=bonuses,
    )
    bad_bundle = dataclasses.replace(bundle, consumption=bad_cons)
    issues = validate_world_data(bad_bundle)
    assert any("不雞生蛋" in msg for msg in issues)


def test_rejects_broken_consumption_ladder() -> None:
    bundle = _load_bundle()
    penalties = {
        cls: dict(m) for cls, m in bundle.consumption.necessity_shortage_penalties.items()
    }
    del penalties[ResidentClass.MIDDLE]["tea"]
    bad_cons = dataclasses.replace(
        bundle.consumption, necessity_shortage_penalties=penalties
    )
    bad_bundle = dataclasses.replace(bundle, consumption=bad_cons)
    issues = validate_world_data(bad_bundle)
    assert any("消費階梯斷鏈" in msg for msg in issues)


def test_rejects_recipe_cycle() -> None:
    bundle = _load_bundle()
    recipes_list = list(bundle.recipes)
    idx_rice = next(i for i, r in enumerate(recipes_list) if r.output_good_id == "rice")
    idx_salt = next(i for i, r in enumerate(recipes_list) if r.output_good_id == "salt")
    recipes_list[idx_rice] = dataclasses.replace(
        recipes_list[idx_rice], inputs_per_worker_per_day={"salt": Fraction(1, 2)}
    )
    recipes_list[idx_salt] = dataclasses.replace(
        recipes_list[idx_salt], inputs_per_worker_per_day={"rice": Fraction(1, 2)}
    )
    bad_bundle = dataclasses.replace(bundle, recipes=tuple(recipes_list))
    issues = validate_world_data(bad_bundle)
    assert any("循環依賴" in msg for msg in issues)


def test_rejects_active_recipe_using_reserved_inactive_input() -> None:
    bundle = _load_bundle()
    goods_list = [
        dataclasses.replace(g, active_in_simulation=False) if g.good_id == "weapons" else g
        for g in bundle.goods
    ]
    recipes_list = list(bundle.recipes)
    idx_tools = next(i for i, r in enumerate(recipes_list) if r.output_good_id == "tools")
    recipes_list[idx_tools] = dataclasses.replace(
        recipes_list[idx_tools],
        inputs_per_worker_per_day={"ore": Fraction(4, 5), "weapons": Fraction(1, 5)},
    )
    bad_bundle = dataclasses.replace(
        bundle, goods=tuple(goods_list), recipes=tuple(recipes_list)
    )
    issues = validate_world_data(bad_bundle)
    assert any("未啟用預留原料" in msg for msg in issues)


def test_rejects_b2_floor_not_below_min_cost() -> None:
    bundle = _load_bundle()
    goods_list = list(bundle.goods)
    idx_rice = next(i for i, g in enumerate(goods_list) if g.good_id == "rice")
    goods_list[idx_rice] = dataclasses.replace(
        goods_list[idx_rice], price_floor_override=Fraction(7, 1)
    )
    bad_bundle = dataclasses.replace(bundle, goods=tuple(goods_list))
    issues = validate_world_data(bad_bundle)
    assert any("B2 刷錢風險" in msg for msg in issues)


def test_rejects_ship_tier_material_and_cannon_violations() -> None:
    from silver_sim.fleet import ShipRole

    bundle = _load_bundle()
    ships_list = list(bundle.ship_types)
    idx_niao = next(i for i, s in enumerate(ships_list) if s.ship_type_id == "niaochuan")
    idx_fu = next(i for i, s in enumerate(ships_list) if s.ship_type_id == "fuchuan")
    idx_seki = next(i for i, s in enumerate(ships_list) if s.ship_type_id == "sekibune")
    idx_lanc = next(i for i, s in enumerate(ships_list) if s.ship_type_id == "lancaran")

    # 1) 無炮船型偷塞火炮材料
    bad_niao = dataclasses.replace(
        ships_list[idx_niao],
        build_materials={"timber": Fraction(40), "cannons": Fraction(4)},
    )
    # 2) 火炮船型造船火炮數量與 cannons 欄位不符
    bad_fu = dataclasses.replace(
        ships_list[idx_fu],
        build_materials={
            "timber": Fraction(100),
            "cloth": Fraction(45),
            "cannons": Fraction(2),
        },
    )
    # 3) 戰艦船型缺乏火炮且無接舷優勢
    bad_seki = dataclasses.replace(
        ships_list[idx_seki],
        ship_role=ShipRole.WARSHIP,
        cannons=0,
        boarding_mult=Fraction(1, 1),
        build_materials={"timber": Fraction(70), "cloth": Fraction(30)},
    )
    # 4) 海盜專屬船型不可設為可建造
    bad_lanc = dataclasses.replace(ships_list[idx_lanc], buildable=True)

    mutated = list(ships_list)
    mutated[idx_niao] = bad_niao
    mutated[idx_fu] = bad_fu
    mutated[idx_seki] = bad_seki
    mutated[idx_lanc] = bad_lanc

    bad_bundle = dataclasses.replace(bundle, ship_types=tuple(mutated))
    issues = validate_world_data(bad_bundle)
    assert any("無炮船型" in msg for msg in issues)
    assert any("火炮船型" in msg for msg in issues)
    assert any("戰艦船型" in msg for msg in issues)
    assert any("海盜專屬船型須設 buildable=false" in msg for msg in issues)


def test_rejects_disconnected_port_and_one_way_dead_end() -> None:
    bundle = _load_bundle()
    # 孤立港口：移除通往 sakai 的航道
    filtered_lanes = tuple(
        lane
        for lane in bundle.world_map.lanes
        if "sakai" not in (lane.from_node_id, lane.to_node_id)
    )
    bad_wm_iso = dataclasses.replace(bundle.world_map, lanes=filtered_lanes)
    issues_iso = validate_world_data(dataclasses.replace(bundle, world_map=bad_wm_iso))
    assert any("海圖連通性失敗" in msg for msg in issues_iso)

    # 單向死胡同：sakai 只進不出
    one_way_lanes = tuple(
        dataclasses.replace(lane, from_node_id="wp_tsushima_strait", to_node_id="sakai", bidirectional=False)
        if "sakai" in (lane.from_node_id, lane.to_node_id)
        else lane
        for lane in bundle.world_map.lanes
    )
    bad_wm_oneway = dataclasses.replace(bundle.world_map, lanes=one_way_lanes)
    issues_oneway = validate_world_data(
        dataclasses.replace(bundle, world_map=bad_wm_oneway)
    )
    assert any("海圖連通性失敗" in msg and "'sakai'" in msg for msg in issues_oneway)


def test_rejects_city_overemployment_and_overpopulation_and_unproduced_good() -> None:
    bundle = _load_bundle()
    cities_list = list(bundle.world_map.cities)
    idx_hk = next(i for i, c in enumerate(cities_list) if c.city_id == "hongkong")
    hk = cities_list[idx_hk]

    # 在職人數超過該階層初始人口 + 總人口超過總床位
    bad_pops = dict(hk.initial_populations)
    bad_pops[ResidentClass.MIDDLE] = 1  # hongkong ws_hongkong_meat_1 需要 10 middle
    bad_pops[ResidentClass.POOR] = 5000  # 超過總床位
    cities_list[idx_hk] = dataclasses.replace(hk, initial_populations=bad_pops)
    bad_wm = dataclasses.replace(bundle.world_map, cities=tuple(cities_list))
    issues = validate_world_data(dataclasses.replace(bundle, world_map=bad_wm))
    assert any("在職人數" in msg and "超過初始人口" in msg for msg in issues)
    assert any("初始總人口" in msg and "超過總床位" in msg for msg in issues)

    # 非標準工坊滿編人數應被拒絕（T1 須為 30）
    bad_ws = (dataclasses.replace(hk.workshops[0], max_workers=40),) + hk.workshops[1:]
    cities_list_ws = list(bundle.world_map.cities)
    cities_list_ws[idx_hk] = dataclasses.replace(hk, workshops=bad_ws)
    bad_wm_ws = dataclasses.replace(bundle.world_map, cities=tuple(cities_list_ws))
    issues_ws = validate_world_data(dataclasses.replace(bundle, world_map=bad_wm_ws))
    assert any("標準工坊滿編須為 30 人" in msg for msg in issues_ws)

    # 移除全海圖所有 silk 工坊 -> 缺少啟用貨物產地
    no_silk_cities = tuple(
        dataclasses.replace(
            c,
            workshops=tuple(ws for ws in c.workshops if ws.recipe_id != "ws_silk"),
        )
        for c in bundle.world_map.cities
    )
    bad_wm2 = dataclasses.replace(bundle.world_map, cities=no_silk_cities)
    issues2 = validate_world_data(dataclasses.replace(bundle, world_map=bad_wm2))
    assert any("缺乏工坊生產" in msg and "silk" in msg for msg in issues2)


# === 三、端對端建世與 F4 多政府／混合歸屬船隊／3 日守恆煙霧測試 ===


def test_build_world_f4_multi_gov_hongkong_tax_free_and_3day_conservation() -> None:
    bundle = _load_bundle()
    built = build_world_from_data(bundle)
    world = built.world
    ledger = built.ledger

    assert len(world.list_city_ids()) == 18
    assert len(built.gov_accounts) == 5

    # 驗證 G26 三層海貿底座：13 支官督民生沙船 ＋ 12 家傳奇宿敵鳥船（25 支母港歸屬船隊）
    fleets = world.fleet_registry.list_fleets()
    assert len(fleets) == 33
    bound_ids = {
        fl_d.fleet_id
        for tr_d in bundle.world_map.traders
        for fl_d in tr_d.fleets
        if fl_d.bound_to_home_port
    }
    home_bound = [fl for fl in fleets if fl.fleet_id in bound_ids]
    free_fleets = [fl for fl in fleets if fl.fleet_id not in bound_ids]
    assert len(home_bound) == 33
    assert len(free_fleets) == 0
    assert all(fl.home_port_id == fl.current_port_id for fl in home_bound)

    # 驗證 Stage 1 統一 2% 基礎稅率下香港（大明市舶圈）與長崎（日本朱印圈）各自入帳所屬政權與市政金庫
    test_buyer = AccountId(AccountType.PLAYER, "tax_probe_player")
    ledger.register_account(test_buyer, Money.from_whole(10000, bundle.rules.money_scale))
    qty = Quantity.from_whole(10, bundle.rules.qty_scale)

    hk_sim = world.get_city("hongkong")
    ng_sim = world.get_city("nagasaki")
    assert hk_sim.gov_account == built.gov_accounts["circle_ming"]
    assert ng_sim.gov_account == built.gov_accounts["circle_japan"]

    hk_receipt = hk_sim.market.buy_from_city(
        round_index=1, buyer_account=test_buyer, good_id="salt", quantity=qty
    )
    assert hk_receipt.quote.tax_amount.raw > 0
    assert (
        ledger.balance_of(built.city_treasury_accounts["hongkong"])
        == hk_receipt.quote.tax_amount
    )
    assert ledger.balance_of(built.gov_accounts["circle_ming"]).raw == 0

    ng_receipt = ng_sim.market.buy_from_city(
        round_index=1, buyer_account=test_buyer, good_id="rice", quantity=qty
    )
    assert ng_receipt.quote.tax_amount.raw > 0
    assert (
        ledger.balance_of(built.city_treasury_accounts["nagasaki"])
        == ng_receipt.quote.tax_amount
    )
    assert ledger.balance_of(built.gov_accounts["circle_japan"]).raw == 0

    # 另當 city_trade_tax_share=0（關閉商引折扣以隔離驗證基礎分稅路由）時，香港與長崎須各自入帳不同通商圈 GOV 國庫
    gov_tax_bundle = dataclasses.replace(
        bundle,
        rules=dataclasses.replace(bundle.rules, city_trade_tax_share=Fraction(0, 1)),
    )
    gov_tax_built = build_world_from_data(
        gov_tax_bundle, polity_governance_enabled_override=False
    )
    gov_buyer = AccountId(AccountType.PLAYER, "gov_tax_probe")
    gov_tax_built.ledger.register_account(
        gov_buyer, Money.from_whole(10000, gov_tax_bundle.rules.money_scale)
    )
    hk_gov_r = gov_tax_built.world.get_city("hongkong").market.buy_from_city(
        round_index=1, buyer_account=gov_buyer, good_id="salt", quantity=qty
    )
    ng_gov_r = gov_tax_built.world.get_city("nagasaki").market.buy_from_city(
        round_index=1, buyer_account=gov_buyer, good_id="rice", quantity=qty
    )
    assert (
        gov_tax_built.ledger.balance_of(gov_tax_built.gov_accounts["circle_ming"])
        == hk_gov_r.quote.tax_amount
    )
    assert (
        gov_tax_built.ledger.balance_of(gov_tax_built.gov_accounts["circle_japan"])
        == ng_gov_r.quote.tax_amount
    )

    # 另驗證引擎完整保留 0% 免稅自由港能力
    tax_free_cities = tuple(
        dataclasses.replace(c, trade_tax_rate=Fraction(0))
        if c.city_id == "hongkong"
        else c
        for c in bundle.world_map.cities
    )
    tax_free_built = build_world_from_data(
        dataclasses.replace(
            bundle,
            world_map=dataclasses.replace(bundle.world_map, cities=tax_free_cities),
        )
    )
    tax_free_buyer = AccountId(AccountType.PLAYER, "tax_free_probe")
    tax_free_built.ledger.register_account(
        tax_free_buyer, Money.from_whole(10000, bundle.rules.money_scale)
    )
    hk_free_receipt = tax_free_built.world.get_city("hongkong").market.buy_from_city(
        round_index=1, buyer_account=tax_free_buyer, good_id="salt", quantity=qty
    )
    assert hk_free_receipt.quote.tax_amount.raw == 0
    assert tax_free_built.ledger.balance_of(tax_free_built.gov_accounts["circle_ming"]).raw == 0

    # 另建乾淨世界實例推進完整 3 天（72 tick），確認每日金錢＋全世界貨物守恆誤差為 0 且水手人數完全不變
    clean_built = build_world_from_data(bundle)
    initial_crews = clean_built.world.fleet_registry.snapshot_ship_crews()
    assert sum(initial_crews.values()) == 414
    for day in range(1, 4):
        report = clean_built.world.advance_day()
        assert report.day_index == day
        assert len(report.tick_reports) == 24
        assert report.settlement.money_conservation.imbalance.raw == 0
        goods_records = report.settlement.global_goods_conservation.records
        assert len(goods_records) == 20
        assert all(rec.imbalance.raw == 0 for rec in goods_records)
        assert clean_built.ledger.verify_conservation(full_replay=True).imbalance.raw == 0
    cur_crews = clean_built.world.fleet_registry.snapshot_ship_crews()
    tv_mgr = clean_built.world.tavern_manager
    nc_sys = clean_built.world.naval_combat
    expected_total = (
        sum(initial_crews.values())
        + (tv_mgr.total_crew_recruited if tv_mgr is not None else 0)
        + (nc_sys.total_crew_captured_joined if nc_sys is not None else 0)
        - (nc_sys.total_crew_combat_lost if nc_sys is not None else 0)
    )
    assert sum(cur_crews.values()) == expected_total
    for fl in clean_built.world.fleet_registry.list_fleets():
        for sh in fl.ships:
            cap = sh.ship_type.max_crew if sh.ship_type.max_crew > 0 else sh.ship_type.standard_crew
            assert 0 <= sh.effective_crew_count <= cap


def test_sailor_wage_linkage_and_invalid_crew_bounds_rejected() -> None:
    bundle = _load_bundle()
    # 調高單人水手日薪或最低商貿編制水手人數，須直接反映於 Fleet.crew_wage_per_day
    doubled_rules = dataclasses.replace(bundle.rules, sailor_wage_per_day=Fraction(3, 2))
    ships_list = list(bundle.ship_types)
    idx_niao = next(i for i, s in enumerate(ships_list) if s.ship_type_id == "niaochuan")
    ships_list[idx_niao] = dataclasses.replace(
        ships_list[idx_niao], min_crew=14, standard_crew=14, max_crew=18
    )
    tuned_bundle = dataclasses.replace(
        bundle, rules=doubled_rules, ship_types=tuple(ships_list)
    )
    built = build_world_from_data(tuned_bundle)
    niao_fleet = next(
        fl
        for fl in built.world.fleet_registry.list_fleets()
        if fl.ships[0].ship_type.ship_type_id == "niaochuan"
    )
    assert niao_fleet.total_crew == 14
    assert niao_fleet.crew_wage_per_day == Fraction(14 * 3, 2)

    def _with_replaced(entry: Any) -> WorldDataBundle:
        return dataclasses.replace(
            bundle,
            ship_types=tuple(
                entry if i == idx_niao else s for i, s in enumerate(bundle.ship_types)
            ),
        )

    # 非法水手編制應被 validate_world_data 精準攔截
    bad_min = dataclasses.replace(bundle.ship_types[idx_niao], min_crew=0)
    assert any(
        "min_crew 須 >= 1" in msg
        for msg in validate_world_data(_with_replaced(bad_min))
    )
    bad_std = dataclasses.replace(
        bundle.ship_types[idx_niao], min_crew=15, standard_crew=12, max_crew=20
    )
    assert any(
        "不可低於 min_crew" in msg
        for msg in validate_world_data(_with_replaced(bad_std))
    )
    bad_max = dataclasses.replace(
        bundle.ship_types[idx_niao], min_crew=10, standard_crew=18, max_crew=16
    )
    assert any(
        "不可低於 standard_crew" in msg
        for msg in validate_world_data(_with_replaced(bad_max))
    )
    bad_wage = dataclasses.replace(bundle.rules, sailor_wage_per_day=Fraction(-1, 1))
    assert any(
        "sailor_wage_per_day 須 >= 0" in msg
        for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_wage))
    )


def test_l3a4_reposition_rules_loaded_and_validated() -> None:
    bundle = _load_bundle()
    assert bundle.rules.trader_allow_reposition_piggyback_cargo is True
    assert bundle.rules.trader_empty_reposition_vs_local_min_ratio == Fraction(135, 100)
    assert bundle.rules.trader_reposition_origin_reservation_ratio == Fraction(85, 100)

    bad_min_ratio = dataclasses.replace(
        bundle.rules, trader_empty_reposition_vs_local_min_ratio=Fraction(99, 100)
    )
    assert any(
        "rules.trader_empty_reposition_vs_local_min_ratio 須 >= 1" in msg
        for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_min_ratio))
    )

    for bad_res_ratio in (Fraction(-1, 10), Fraction(11, 10)):
        bad_res = dataclasses.replace(
            bundle.rules, trader_reposition_origin_reservation_ratio=bad_res_ratio
        )
        assert any(
            "rules.trader_reposition_origin_reservation_ratio 須介於 [0, 1]" in msg
            for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_res))
        )


def test_l3a5_rules_margin_ningbo_and_workshop_rebalance() -> None:
    bundle = _load_bundle()
    rules = bundle.rules
    assert rules.city_trade_tax_share == Fraction(1, 1)
    assert rules.local_production_reference_weight == Fraction(1, 2)
    assert rules.min_processing_base_margin_ratio == Fraction(2, 10)

    goods_map = bundle.goods_by_id()
    recipes_map = bundle.recipes_by_id()
    recipes_by_out = bundle.recipes_by_output_good()
    cities = bundle.cities_by_id()

    # 寧波方案 A：6 項特產（去掉米、同時補上布與酒），移轉杭州/廣州布坊配平並加回會安稻作、拔除釜山鹽坊保留鹽特產、補月港磚窯
    ningbo = cities["ningbo"]
    assert set(ningbo.specialty_goods) == {
        "tea",
        "raw_silk",
        "cloth",
        "liquor",
        "silk",
        "porcelain",
        "lacquerware",
    }
    assert len(ningbo.specialty_goods) == 7
    assert "rice" not in ningbo.specialty_goods
    ningbo_out_counts: dict[str, int] = {}
    for ws in ningbo.workshops:
        out_gid = recipes_map[ws.recipe_id].output_good_id
        ningbo_out_counts[out_gid] = ningbo_out_counts.get(out_gid, 0) + 1
    assert ningbo_out_counts.get("rice", 0) == 0
    assert ningbo_out_counts.get("cloth", 0) == 5
    assert "ws_ningbo_cloth_1" in {ws.workshop_id for ws in ningbo.workshops}

    dz_cloth = [
        ws
        for ws in cities["dengzhou"].workshops
        if recipes_map[ws.recipe_id].output_good_id == "cloth"
    ]
    assert len(dz_cloth) == 5

    hoian_rice = [
        ws
        for ws in cities["hoian"].workshops
        if recipes_map[ws.recipe_id].output_good_id == "rice"
    ]
    assert len(hoian_rice) == 12

    busan = cities["busan"]
    assert "salt" in busan.specialty_goods
    assert not any(
        recipes_map[ws.recipe_id].output_good_id == "salt" for ws in busan.workshops
    )

    yuegang_ids = {ws.workshop_id for ws in cities["yuegang"].workshops}
    assert "ws_yuegang_bricks_1" in yuegang_ids

    yz = cities["yazhou"]
    assert "rice" in yz.specialty_goods
    assert any(recipes_map[ws.recipe_id].output_good_id == "rice" for ws in yz.workshops)

    world_ws_counts: dict[str, int] = {}
    for city in bundle.world_map.cities:
        for ws in city.workshops:
            out_gid = recipes_map[ws.recipe_id].output_good_id
            world_ws_counts[out_gid] = world_ws_counts.get(out_gid, 0) + 1
    assert world_ws_counts["rice"] == 64  # G33：10,598 人全鏈配平
    assert world_ws_counts["salt"] == 29
    assert world_ws_counts["bricks"] == 15
    assert world_ws_counts["cloth"] == 15
    assert world_ws_counts["weapons"] == 2
    assert world_ws_counts["cannons"] == 2

    # G26B：全數 20 種商品劃一 1 件 = 1 格，磚瓦基準價調整為 18
    assert len(bundle.goods) == 20
    for g in bundle.goods:
        assert g.cargo_space == Fraction(1, 1), f"{g.good_id}: cargo_space={g.cargo_space}"
    assert goods_map["bricks"].cargo_space == Fraction(1, 1)
    assert goods_map["bricks"].base_price == Fraction(18, 1)
    assert recipes_by_out["bricks"].output_per_worker_per_day == Fraction(26, 100)

    # 1-A 全體 10 項加工品按原料基準價＋工資須至少保有 20% 毛利
    proc_costs = compute_base_price_processing_costs(bundle)
    processing_goods = [
        r.output_good_id for r in bundle.recipes if r.inputs_per_worker_per_day
    ]
    assert len(processing_goods) == 10
    for gid in processing_goods:
        g = goods_map[gid]
        required = proc_costs[gid] * (Fraction(1) + rules.min_processing_base_margin_ratio)
        assert g.base_price >= required, f"{gid}: base={g.base_price} < {required}"

    # 2-A 與開局庫存對齊驗證：G36B 去泡沫開局庫存下，18 種民生物資之工坊產出城第 0 天處於 BAND_2（13 天）；
    # 軍火（weapons/cannons）保留舊開局庫存（weapons 因產出調升至 0.23 使天數為 34.78d -> BAND_3，cannons 為 38.10d -> BAND_4）。
    built = build_world_from_data(bundle)
    g19_throttled_goods = {"weapons", "cannons"}
    for city in bundle.world_map.cities:
        market = built.world.get_city(city.city_id).market
        for ws in city.workshops:
            out_gid = recipes_map[ws.recipe_id].output_good_id
            if out_gid in g19_throttled_goods:
                assert market.current_band(out_gid) in (
                    PriceBand.BAND_3_SURPLUS,
                    PriceBand.BAND_4_GLUT,
                ), (
                    f"{city.city_id}.{out_gid} 開局預期 BAND_3/BAND_4，實際 {market.current_band(out_gid)}"
                )
            else:
                assert market.current_band(out_gid) in (
                    PriceBand.BAND_2_EQUILIBRIUM,
                    PriceBand.BAND_3_SURPLUS,
                ), f"{city.city_id}.{out_gid} 開局預期 BAND_2/BAND_3，實際 {market.current_band(out_gid)}"

    # 負向驗證 1：壓低加工品基準價低於原料基準價成本×(1+min_margin) 須被 1-A 攔截
    low_cloth_goods = tuple(
        dataclasses.replace(g, base_price=proc_costs["cloth"])
        if g.good_id == "cloth"
        else g
        for g in bundle.goods
    )
    assert any(
        "加工毛利不足" in msg and "'cloth'" in msg
        for msg in validate_world_data(
            dataclasses.replace(bundle, goods=low_cloth_goods)
        )
    )

    # 負向驗證 2：city_trade_tax_share 越界（全域與單城）須被攔截
    for bad_share in (Fraction(-1, 10), Fraction(11, 10)):
        bad_rules_share = dataclasses.replace(rules, city_trade_tax_share=bad_share)
        assert any(
            "rules.city_trade_tax_share 須介於 [0, 1]" in msg
            for msg in validate_world_data(
                dataclasses.replace(bundle, rules=bad_rules_share)
            )
        )
        bad_cities = tuple(
            dataclasses.replace(c, city_trade_tax_share=bad_share)
            if c.city_id == "hongkong"
            else c
            for c in bundle.world_map.cities
        )
        assert any(
            "city_trade_tax_share 須介於 [0, 1]" in msg
            for msg in validate_world_data(
                dataclasses.replace(
                    bundle,
                    world_map=dataclasses.replace(bundle.world_map, cities=bad_cities),
                )
            )
        )

    # 負向驗證 3：local_production_reference_weight 與 min_processing_base_margin_ratio 不可為負
    bad_ref_w = dataclasses.replace(
        rules, local_production_reference_weight=Fraction(-1, 10)
    )
    assert any(
        "rules.local_production_reference_weight 須 >= 0" in msg
        for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_ref_w))
    )
    bad_margin_r = dataclasses.replace(
        rules, min_processing_base_margin_ratio=Fraction(-1, 10)
    )
    assert any(
        "rules.min_processing_base_margin_ratio 須 >= 0" in msg
        for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_margin_r))
    )


def test_l3b_city_expansion_rules_world_build_and_negative_checks() -> None:
    """L3B city_expansion 規則載入、共用種子錯開、建城三圈額度與材料貨物負向防呆驗證。"""
    bundle = _load_bundle()
    ce = bundle.rules.city_expansion
    assert ce.enabled is True
    assert ce.separate_city_treasury_enabled is True
    assert ce.housing_construction_cash_cost_ratio_of_materials == Fraction(102, 10)
    assert bundle.rules.land_rent is not None
    assert bundle.rules.land_rent.enabled is True
    assert bundle.rules.land_rent.housing_daily_by_zone == {
        "inner_core": Fraction(16, 5),
        "city_outer": Fraction(9, 5),
        "suburb": Fraction(1, 1),
    }
    assert bundle.rules.rents_by_class == {
        ResidentClass.POOR: Fraction(10, 100),
        ResidentClass.MIDDLE: Fraction(12, 100),
        ResidentClass.ELITE: Fraction(14, 100),
        ResidentClass.RICH: Fraction(16, 100),
    }
    assert ce.decision_interval_days == 7
    assert ce.city_wallet_gate_enabled is True
    assert ce.initial_city_cash == Fraction(250000, 1)
    assert ce.city_wallet_safety_reserve == Fraction(100000, 1)
    assert ce.housing_standard_beds == 40
    assert ce.housing_zone_scores["inner_core"] == 100
    assert ce.housing_zone_scores["city_outer"] == 60
    assert ce.housing_zone_scores["suburb"] == 40
    assert ce.housing_min_actual_occupancy_ratio == Fraction(75, 100)
    assert ce.housing_lookahead_days == 7
    assert ce.housing_max_new_per_review == 35
    assert ce.workshop_post_start_grace_days == 56
    assert ce.workshop_severe_post_start_grace_days == 14
    assert ce.severe_loss_margin_threshold == Fraction(-30, 100)
    assert ce.severe_loss_days_trigger == 10
    assert ce.mothball_extreme_glut_stock_days == Fraction(90, 1)
    assert ce.workshop_reopen_cooldown_days == 21
    assert ce.workshop_t1_emergency_reopen_cooldown_days == 7
    assert ce.reopen_local_max_stock_days == Fraction(15, 1)
    assert ce.reopen_export_max_stock_days == Fraction(22, 1)
    assert ce.workshop_capacity_band_step == Fraction(1, 5)
    assert ce.workshop_expansion_cooldown_days == 14
    assert ce.workshop_hot_expansion_cooldown_days == 7
    assert ce.hot_shortage_price_ratio_of_base == Fraction(115, 100)
    assert ce.startup_zero_to_one_warmup_days == 35
    assert ce.intel_max_age_days == 30
    assert ce.external_producer_glut_port_ratio == Fraction(50, 100)
    assert ce.external_priority_bonus_weight == Fraction(15, 100)
    assert bundle.rules.inactive_city_workshop_production_weight == Fraction(25, 100)
    assert bundle.rules.active_city_workshop_min_reference_ratio == Fraction(50, 100)
    assert bundle.rules.mothballed_poor_floor_weight == Fraction(25, 100)

    # 檢驗 BuiltWorld 共用種子錯開且 18 城均勻分配至一週各天：
    # 預設四帳開啟時 CITY=0、CITY_TREASURY=0、CITY_LORD=250,000 元；關閉旗標時維持 CITY=250,000 元
    built_default = build_world_from_data(bundle)
    assert built_default.city_expansion_config.enabled is True
    assert built_default.city_expansion_config.city_wallet_safety_reserve == Fraction(100000, 1)
    assert len(built_default.city_lord_accounts) == len(built_default.city_accounts)
    assert len(built_default.city_treasury_accounts) == len(built_default.city_accounts)
    zero_money = Money.from_whole(0, bundle.rules.money_scale)
    init_city_k = Money.from_whole(250000, bundle.rules.money_scale)
    for c_acct in built_default.city_accounts.values():
        assert built_default.ledger.balance_of(c_acct) == zero_money
    for ct_acct in built_default.city_treasury_accounts.values():
        assert built_default.ledger.balance_of(ct_acct) == zero_money
    for cl_acct in built_default.city_lord_accounts.values():
        assert built_default.ledger.balance_of(cl_acct) == init_city_k

    built_legacy = build_world_from_data(bundle, separate_city_treasury_override=False)
    assert built_legacy.city_lord_accounts == {}
    assert built_legacy.city_treasury_accounts == {}
    for c_acct in built_legacy.city_accounts.values():
        assert built_legacy.ledger.balance_of(c_acct) == init_city_k
    assert (
        built_default.city_expansion_engine.stagger_seed
        == built_default.trader_ai_config.initial_stagger_seed
        == bundle.rules.trader_initial_stagger_seed
    )
    phases_default = built_default.city_expansion_engine.city_phases()
    assert len(phases_default) == 18
    assert set(phases_default.values()) == set(range(ce.decision_interval_days))

    # seed_override 同步更換散商與城市擴建錯開種子；enabled_override 可單獨關閉擴建
    built_seed101 = build_world_from_data(
        bundle, seed_override=101, city_expansion_enabled_override=False
    )
    assert built_seed101.city_expansion_config.enabled is False
    assert built_seed101.trader_ai_config.initial_stagger_seed == 101
    assert built_seed101.city_expansion_engine.stagger_seed == 101
    phases_101 = built_seed101.city_expansion_engine.city_phases()
    assert phases_101 != phases_default

    # 負向檢驗：施工材料含未知貨物、未啟用預留貨物或無效參數須被攔截
    bad_unknown_mat = dataclasses.replace(
        ce, housing_build_materials={"timber": Fraction(8, 1), "nonexistent": Fraction(1, 1)}
    )
    bad_rules_unknown = dataclasses.replace(bundle.rules, city_expansion=bad_unknown_mat)
    assert any(
        "未知貨物 'nonexistent'" in msg
        for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_rules_unknown))
    )

    bad_inactive_mat = dataclasses.replace(
        ce,
        workshop_build_materials_by_tier={
            **ce.workshop_build_materials_by_tier,
            2: {"weapons": Fraction(2, 1)},
        },
    )
    inactive_goods_bundle = tuple(
        dataclasses.replace(g, active_in_simulation=False) if g.good_id == "weapons" else g
        for g in bundle.goods
    )
    bad_rules_inactive = dataclasses.replace(bundle.rules, city_expansion=bad_inactive_mat)
    assert any(
        "不可使用未啟用貨物 'weapons'" in msg
        for msg in validate_world_data(
            dataclasses.replace(bundle, goods=inactive_goods_bundle, rules=bad_rules_inactive)
        )
    )

    bad_scores = dataclasses.replace(
        ce, housing_zone_scores={"inner_core": 50, "city_outer": 60, "suburb": 40}
    )
    bad_rules_scores = dataclasses.replace(bundle.rules, city_expansion=bad_scores)
    assert any(
        "housing_zone_scores" in msg
        for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_rules_scores))
    )

    bad_housing_cap = dataclasses.replace(ce, housing_max_new_per_review=-1)
    assert any(
        "housing_max_new_per_review" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(bundle.rules, city_expansion=bad_housing_cap)
            )
        )
    )

    bad_severe_days = dataclasses.replace(ce, severe_loss_days_trigger=99)
    assert any(
        "severe_loss_days_trigger" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(bundle.rules, city_expansion=bad_severe_days)
            )
        )
    )
    bad_band_step = dataclasses.replace(ce, workshop_capacity_band_step=Fraction(0, 1))
    assert any(
        "workshop_capacity_band_step" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(bundle.rules, city_expansion=bad_band_step)
            )
        )
    )
    bad_intel_age = dataclasses.replace(ce, intel_max_age_days=-1)
    assert any(
        "intel_max_age_days" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(bundle.rules, city_expansion=bad_intel_age)
            )
        )
    )
    bad_moth_w = dataclasses.replace(bundle.rules, mothballed_poor_floor_weight=Fraction(12, 10))
    assert any(
        "mothballed_poor_floor_weight" in msg
        for msg in validate_world_data(dataclasses.replace(bundle, rules=bad_moth_w))
    )


def test_l3b_v4_rules_loaded_and_projection_ratio_negative_check() -> None:
    """驗證 L3B v4–v7 統一 30 人標準廠、失業降級回歸、L4B.2 Mode B 實盤無透支＋三層分層開局本金與到港淨耗預估參數及負向邊界。"""
    bundle = _load_bundle()
    rules = bundle.rules
    assert dict(rules.standard_workshop_max_workers_by_tier) == {1: 30, 2: 30, 3: 30}
    assert rules.daily_unemployed_demote_ratio == Fraction(10, 100)
    assert rules.trader_allow_negative_buy is False
    assert rules.trader_voyage_consumption_projection_ratio == Fraction(1, 1)

    total_init_cash = Fraction(0, 1)
    for tr in bundle.world_map.traders:
        if tr.actor_tier == "official_staple":
            expected_off_cash = Fraction(90000, 1)
            assert tr.initial_cash == expected_off_cash
        else:
            assert tr.initial_cash == Fraction(20000, 1)
        total_init_cash += tr.initial_cash
    assert total_init_cash == Fraction(2130000, 1)

    built = build_world_from_data(bundle)
    assert (
        built.trader_ai_config.voyage_consumption_projection_ratio
        == rules.trader_voyage_consumption_projection_ratio
    )
    assert built.ledger.trader_allow_negative_buy is False
    built_diag_cash = build_world_from_data(
        bundle, trader_allow_negative_buy_override=True
    )
    assert built_diag_cash.ledger.trader_allow_negative_buy is True

    # 負向檢驗：trader_voyage_consumption_projection_ratio 越界 [0, 1] 須被攔截
    for bad_ratio in (Fraction(-1, 10), Fraction(11, 10)):
        bad_rules = dataclasses.replace(
            rules, trader_voyage_consumption_projection_ratio=bad_ratio
        )
        assert any(
            "trader_voyage_consumption_projection_ratio" in msg
            for msg in validate_world_data(
                dataclasses.replace(bundle, rules=bad_rules)
            )
        )


def test_l3b_v6_fleet_expansion_and_dynamic_buy_order_rules() -> None:
    """驗證 L3B v6/v7 動態加掛同型船、動態市價跟隨急單與城市開局城庫／安全預備金參數載入與負向防呆。"""
    bundle = _load_bundle()
    rules = bundle.rules
    ce = rules.city_expansion
    fe = rules.trader_fleet_expansion

    assert ce.buy_order_market_premium_multiplier == Fraction(105, 100)
    assert ce.initial_city_cash == Fraction(250000, 1)
    assert ce.city_wallet_safety_reserve == Fraction(100000, 1)
    assert fe is not None
    assert fe.enabled is True
    assert fe.review_interval_days == 60
    assert fe.min_recent_trade_load_ratio == Fraction(82, 100)
    assert fe.max_ships_per_fleet == 12
    assert fe.max_new_ships_per_trader_per_review == 1
    assert fe.min_trips_since_last_expansion == 6
    assert fe.cash_reserve_after_purchase == Fraction(24000, 1)
    assert fe.working_capital_per_existing_ship == Fraction(2500, 1)
    assert fe.require_retained_earnings_only is True
    assert fe.require_positive_recent_operating_profit is True
    assert dict(fe.ship_purchase_cost_by_type) == {}
    assert all(st.effective_reference_price > 0 for st in bundle.ship_types)

    built = build_world_from_data(bundle)
    assert built.city_expansion_config.buy_order_market_premium_multiplier == Fraction(
        105, 100
    )
    assert built.trader_ai_config.fleet_expansion is not None
    assert built.trader_ai_config.fleet_expansion.enabled is True
    assert built.trader_ai_config.fleet_expansion.review_interval_days == 60
    assert built.trader_ai_config.fleet_expansion.min_recent_trade_load_ratio == Fraction(
        82, 100
    )
    assert built.trader_ai_config.fleet_expansion.max_ships_per_fleet == 12
    assert built.trader_ai_config.fleet_expansion.max_new_ships_per_trader_per_review == 1
    assert built.trader_ai_config.fleet_expansion.min_trips_since_last_expansion == 6
    assert built.trader_ai_config.fleet_expansion.cash_reserve_after_purchase == Fraction(
        24000, 1
    )
    assert built.trader_ai_config.fleet_expansion.working_capital_per_existing_ship == Fraction(
        2500, 1
    )
    assert built.trader_ai_config.fleet_expansion.require_retained_earnings_only is True
    assert (
        built.trader_ai_config.fleet_expansion.require_positive_recent_operating_profit
        is True
    )

    # 負向檢驗 1：buy_order_market_premium_multiplier / initial_city_cash / city_wallet_safety_reserve < 0 須被攔截
    bad_ce = dataclasses.replace(ce, buy_order_market_premium_multiplier=Fraction(-1, 10))
    assert any(
        "buy_order_market_premium_multiplier" in msg
        for msg in validate_world_data(
            dataclasses.replace(bundle, rules=dataclasses.replace(rules, city_expansion=bad_ce))
        )
    )
    bad_init_cash = dataclasses.replace(ce, initial_city_cash=Fraction(-1, 1))
    assert any(
        "initial_city_cash" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, city_expansion=bad_init_cash)
            )
        )
    )
    bad_safety_res = dataclasses.replace(ce, city_wallet_safety_reserve=Fraction(-1, 1))
    assert any(
        "city_wallet_safety_reserve" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, city_expansion=bad_safety_res)
            )
        )
    )

    # 負向檢驗 2：未知船型價目、非法滿載率、非法單隊船數上限、負預備金與四道護欄參數皆須攔截
    bad_fe_unknown = dataclasses.replace(
        fe,
        ship_purchase_cost_by_type={
            **dict(fe.ship_purchase_cost_by_type),
            "unknown_boat": Fraction(1000, 1),
        },
    )
    assert any(
        "未知船型" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, trader_fleet_expansion=bad_fe_unknown)
            )
        )
    )
    bad_fe_ratio = dataclasses.replace(fe, min_recent_trade_load_ratio=Fraction(0, 1))
    assert any(
        "min_recent_trade_load_ratio" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, trader_fleet_expansion=bad_fe_ratio)
            )
        )
    )
    bad_fe_max = dataclasses.replace(fe, max_ships_per_fleet=0)
    assert any(
        "max_ships_per_fleet" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, trader_fleet_expansion=bad_fe_max)
            )
        )
    )
    bad_fe_res = dataclasses.replace(fe, cash_reserve_after_purchase=Fraction(-1, 1))
    assert any(
        "cash_reserve_after_purchase" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, trader_fleet_expansion=bad_fe_res)
            )
        )
    )
    bad_fe_cap = dataclasses.replace(fe, max_new_ships_per_trader_per_review=0)
    assert any(
        "max_new_ships_per_trader_per_review" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, trader_fleet_expansion=bad_fe_cap)
            )
        )
    )
    bad_fe_trips = dataclasses.replace(fe, min_trips_since_last_expansion=0)
    assert any(
        "min_trips_since_last_expansion" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, trader_fleet_expansion=bad_fe_trips)
            )
        )
    )
    bad_fe_wc = dataclasses.replace(fe, working_capital_per_existing_ship=Fraction(-1, 1))
    assert any(
        "working_capital_per_existing_ship" in msg
        for msg in validate_world_data(
            dataclasses.replace(
                bundle, rules=dataclasses.replace(rules, trader_fleet_expansion=bad_fe_wc)
            )
        )
    )


def test_l4a_v11_zero_floats_archetypes_and_metadata_completeness() -> None:
    """驗證所有 data/*.json 無浮點數、22 商流派完整、且 broker_intel/trader_advisor 全參數具 metadata。"""
    import json
    from pathlib import Path
    from typing import Any
    from silver_sim.trader_advisor import MerchantArchetype

    def _find_floats(obj: Any, path: str = "") -> list[str]:
        hits: list[str] = []
        if isinstance(obj, float):
            hits.append(f"{path}={obj}")
        elif isinstance(obj, dict):
            for k, v in obj.items():
                hits.extend(_find_floats(v, f"{path}.{k}" if path else str(k)))
        elif isinstance(obj, list):
            for idx, v in enumerate(obj):
                hits.extend(_find_floats(v, f"{path}[{idx}]"))
        return hits

    data_dir = Path("data")
    for json_path in sorted(data_dir.glob("*.json")):
        parsed = json.loads(json_path.read_text(encoding="utf-8"))
        assert _find_floats(parsed) == [], f"{json_path} contains floats"

    raw_map = json.loads((data_dir / "world_map.json").read_text(encoding="utf-8"))
    traders_raw = raw_map["traders"]
    assert len(traders_raw) == 33
    arch_counts: dict[str, int] = {}
    allowed_arch = {a.value for a in MerchantArchetype}
    for entry in traders_raw:
        assert "archetype" in entry
        arch_val = entry["archetype"]
        assert isinstance(arch_val, str) and arch_val in allowed_arch
        arch_counts[arch_val] = arch_counts.get(arch_val, 0) + 1
    assert arch_counts == {
        "regional_staple": 24,
        "trunk_merchant": 6,
        "venture_arbitrageur": 3,
    }

    raw_rules = json.loads((data_dir / "economy_rules.json").read_text(encoding="utf-8"))
    meta = raw_rules["parameter_metadata"]
    for key in raw_rules["broker_intel"]:
        mkey = f"broker_intel.{key}"
        assert mkey in meta, f"missing metadata for {mkey}"
        for req_field in ("purpose", "unit", "status", "source"):
            assert req_field in meta[mkey] and isinstance(meta[mkey][req_field], str)
    for key in raw_rules["trader_advisor"]:
        mkey = f"trader_advisor.{key}"
        assert mkey in meta, f"missing metadata for {mkey}"
        for req_field in ("purpose", "unit", "status", "source"):
            assert req_field in meta[mkey] and isinstance(meta[mkey][req_field], str)
    for key in raw_rules["trader_ai"]["fleet_expansion"]:
        mkey = f"trader_ai.fleet_expansion.{key}"
        assert mkey in meta, f"missing metadata for {mkey}"
        for req_field in ("purpose", "unit", "status", "source"):
            assert (
                req_field in meta[mkey]
                and isinstance(meta[mkey][req_field], str)
                and meta[mkey][req_field].strip() != ""
            )


def test_l4a_v11_validation_rejects_invalid_advisor_chalkboard_and_archetype() -> None:
    """驗證 validate_world_data 會攔截非法的粉筆註記、商會顧問閾值與商人流派。"""
    from pathlib import Path
    from typing import Any, cast
    from silver_sim.trader_advisor import MerchantArchetype
    from silver_sim.world_data import load_world_data

    bundle = load_world_data(Path("data"))
    rules = bundle.rules
    assert rules.broker_intel is not None
    assert rules.trader_advisor is not None
    bi = rules.broker_intel
    ta = rules.trader_advisor

    # 1) broker_intel 粉筆註記邊界檢查
    bad_weight = dataclasses.replace(bi, local_departure_projection_weight=Fraction(5, 4))
    assert any(
        "local_departure_projection_weight" in msg
        for msg in validate_world_data(
            dataclasses.replace(bundle, rules=dataclasses.replace(rules, broker_intel=bad_weight))
        )
    )
    bad_horizon = dataclasses.replace(bi, local_departure_horizon_days=0)
    assert any(
        "local_departure_horizon_days" in msg
        for msg in validate_world_data(
            dataclasses.replace(bundle, rules=dataclasses.replace(rules, broker_intel=bad_horizon))
        )
    )

    # 2) trader_advisor 關鍵閾值檢查
    assert ta.home_staple_deficit_stock_days == Fraction(5, 1)
    assert ta.home_staple_recovery_stock_days == Fraction(10, 1)
    assert ta.home_staple_self_rescue_bonus == Fraction(1, 1)
    invalid_advisor_cases = (
        ("review_interval_days", dataclasses.replace(ta, review_interval_days=0)),
        (
            "mandate_switch_hysteresis_ratio",
            dataclasses.replace(ta, mandate_switch_hysteresis_ratio=Fraction(9, 10)),
        ),
        (
            "home_staple_deficit_stock_days",
            dataclasses.replace(ta, home_staple_deficit_stock_days=Fraction(-1, 1)),
        ),
        (
            "home_staple_recovery_stock_days",
            dataclasses.replace(ta, home_staple_recovery_stock_days=Fraction(-1, 1)),
        ),
        (
            "home_staple_recovery_stock_days",
            dataclasses.replace(ta, home_staple_recovery_stock_days=Fraction(3, 1)),
        ),
        (
            "home_staple_self_rescue_bonus",
            dataclasses.replace(ta, home_staple_self_rescue_bonus=Fraction(9, 10)),
        ),
        ("liner_fleet_ratio", dataclasses.replace(ta, liner_fleet_ratio=Fraction(11, 10))),
        (
            "triangle_min_complementary_legs",
            dataclasses.replace(ta, triangle_min_complementary_legs=0),
        ),
        (
            "max_focus_goods_per_mandate",
            dataclasses.replace(ta, max_focus_goods_per_mandate=0),
        ),
        (
            "burn_initial_discount_ratio",
            dataclasses.replace(ta, burn_initial_discount_ratio=Fraction(3, 2)),
        ),
        (
            "algebraic_dest_depth_days",
            dataclasses.replace(ta, algebraic_dest_depth_days=Fraction(0, 1)),
        ),
        (
            "distance_exponent_by_archetype",
            dataclasses.replace(
                ta,
                distance_exponent_by_archetype={
                    MerchantArchetype.REGIONAL_STAPLE: Fraction(0, 1),
                    MerchantArchetype.TRUNK_MERCHANT: Fraction(1, 1),
                    MerchantArchetype.VENTURE_ARBITRAGEUR: Fraction(9, 10),
                },
            ),
        ),
    )
    for field_kw, bad_ta in invalid_advisor_cases:
        errs = validate_world_data(
            dataclasses.replace(bundle, rules=dataclasses.replace(rules, trader_advisor=bad_ta))
        )
        assert any(field_kw in msg for msg in errs), f"{field_kw} not flagged: {errs}"

    # 3) 非法商人流派檢查
    bad_traders = (
        dataclasses.replace(bundle.world_map.traders[0], archetype=cast(Any, "invalid_arch")),
        *bundle.world_map.traders[1:],
    )
    bad_map = dataclasses.replace(bundle.world_map, traders=bad_traders)
    errs_arch = validate_world_data(dataclasses.replace(bundle, world_map=bad_map))
    assert any("非法流派" in msg for msg in errs_arch)


def test_l4b_hull_wear_repair_data_integrity_and_validation() -> None:
    """驗證 L4B 資料檔參數（ships.json / world_map.json / economy_rules.json）、metadata 完整與靜態檢查。"""
    from silver_sim.hull_repair import HullRepairConfig

    bundle = load_world_data(DATA_DIR)
    cfg_rules = bundle.rules.hull_wear_repair
    assert isinstance(cfg_rules, HullWearRepairRulesData)
    cfg = cfg_rules.to_hull_repair_config(hours_per_day=bundle.rules.ticks_per_day)
    assert isinstance(cfg, HullRepairConfig)
    assert cfg.enabled is True
    assert cfg.hull_scale == 100
    assert cfg.natural_wear_floor_ratio == Fraction(1, 10)
    assert cfg.red_zone_mandatory_ratio == Fraction(1, 5)
    assert cfg.yellow_zone_upper_ratio == Fraction(3, 5)
    assert cfg.routine_repair_threshold_ratio == Fraction(7, 10)
    assert cfg.emergency_repair_target_ratio == Fraction(2, 5)
    assert cfg.default_dockyard_revenue_share == Fraction(1, 1)
    assert (
        cfg.default_city_revenue_share
        + cfg.default_gov_revenue_share
        + cfg.default_mars_revenue_share
        + cfg.default_dockyard_revenue_share
    ) == Fraction(1, 1)

    # 嚴禁 JSON 浮點數＋每個 hull_wear_repair 鍵都必須具備完整 parameter_metadata
    def _reject_float(raw: str) -> Any:
        raise ValueError(f"JSON float forbidden: {raw}")

    raw_rules = json.loads(
        (DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"),
        parse_float=_reject_float,
    )
    hwr_raw = raw_rules["hull_wear_repair"]
    meta = raw_rules["parameter_metadata"]
    assert "hull_wear_repair" in meta
    for key in hwr_raw:
        mkey = f"hull_wear_repair.{key}"
        assert mkey in meta, f"Missing parameter_metadata for {mkey}"
        for req_field in ("purpose", "unit", "source"):
            assert meta[mkey].get(req_field), f"Empty {req_field} in metadata.{mkey}"

    # 動態檢查所有船型與所有港口船塢欄位皆正確解析（不寫死船型名稱）
    assert len(bundle.ship_types) >= 1
    for st in bundle.ship_types:
        assert st.max_hull > 0
        assert st.base_wear_rate_per_sailing_day > 0
        assert st.rough_sea_wear_factor > 0
        assert st.base_price > 0
    for city in bundle.world_map.cities:
        if city.shipyard is not None:
            assert city.shipyard.owner_entity_id
            if city.shipyard.price_multiplier is not None:
                assert city.shipyard.price_multiplier > 0
            if city.shipyard.speed_multiplier is not None:
                assert city.shipyard.speed_multiplier > 0
    for lane in bundle.world_map.lanes:
        assert lane.sea_condition_wear_mult > 0

    # 獨立船塢錢包預設期初為 0，且各城 shipyards 的 owner_account 與分流比例皆已裝配
    built = build_world_from_data(bundle)
    assert built.dockyard_accounts
    for acct in built.dockyard_accounts.values():
        assert built.ledger.balance_of(acct).raw == 0
    assert built.hull_repair_manager is not None
    assert built.world.hull_repair_manager is built.hull_repair_manager
    for city in bundle.world_map.cities:
        sy = built.hull_repair_manager.get_shipyard(city.city_id)
        assert sy.owner_account.account_type is AccountType.DOCKYARD
        assert sy.price_multiplier > 0
        assert sy.speed_multiplier > 0

    # 非法 L4B 設定檢查（區間順序錯誤／分成總和不等於 1）
    with pytest.raises(ValueError):
        HullRepairConfig(
            natural_wear_floor_ratio=Fraction(3, 10),
            red_zone_mandatory_ratio=Fraction(1, 5),
        )
    with pytest.raises(ValueError):
        HullRepairConfig(
            default_dockyard_revenue_share=Fraction(1, 2),
            default_city_revenue_share=Fraction(1, 4),
        )
    with pytest.raises(ValueError):
        HullRepairConfig(
            red_zone_mandatory_ratio=Fraction(3, 5),
            yellow_zone_upper_ratio=Fraction(3, 5),
        )
    errs_bad_city_dock = validate_world_data(
        dataclasses.replace(
            bundle,
            world_map=dataclasses.replace(
                bundle.world_map,
                cities=(
                    dataclasses.replace(
                        bundle.world_map.cities[0],
                        shipyard=CityShipyardData(price_multiplier=Fraction(0, 1)),
                    ),
                    *bundle.world_map.cities[1:],
                ),
            ),
        )
    )
    assert errs_bad_city_dock


def test_l4b2_harbor_depth_and_lighterage_rules_and_metadata() -> None:
    """驗證 L4B.2 16 城 8 深 8 淺水深名單、駁船規則參數與 parameter_metadata 完整性。"""
    from silver_sim.harbor_lighterage import HarborDepth

    bundle = _load_bundle()
    deep_cities = {
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.DEEP
    }
    shallow_cities = {
        c.city_id for c in bundle.world_map.cities if c.harbor_depth is HarborDepth.SHALLOW
    }
    assert deep_cities == {
        "aceh",
        "batavia",
        "busan",
        "dengzhou",
        "hongkong",
        "makassar",
        "manila",
        "melaka",
        "nagasaki",
        "yazhou",
    }
    assert shallow_cities == {
        "ningbo",
        "yuegang",
        "anping",
        "sakai",
        "naha",
        "hoian",
        "ayutthaya",
        "brunei",
    }
    hl = bundle.rules.harbor_lighterage
    assert hl is not None
    assert hl.enabled is True
    assert hl.extra_stay_ticks == 8
    assert hl.fee_per_deep_cargo_capacity == Fraction(1, 4)
    assert hl.default_lighterage_revenue_share == Fraction(1, 1)

    rules_json = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    meta = rules_json["parameter_metadata"]
    assert "harbor_lighterage" in meta or "harbor_lighterage.fee_per_deep_cargo_capacity" in meta


def test_l4c_shipbuilding_rules_tiers_build_days_and_validation() -> None:
    """驗證 L4C 造船規則參數、8深8淺三級船廠預設、build_days 完整性與靜態防呆檢核。"""
    from silver_sim.harbor_lighterage import HarborDepth
    from silver_sim.shipbuilding import ShipyardTier
    from silver_sim.world_data import ShipyardTierRulesData

    bundle = _load_bundle()
    assert validate_world_data(bundle) == ()
    sb = bundle.rules.shipbuilding
    assert sb is not None
    assert sb.enabled is True
    assert sb.default_shallow_shipyard_tier is ShipyardTier.SMALL
    assert sb.default_deep_shipyard_tier is ShipyardTier.MEDIUM
    assert sb.shipyard_tiers[ShipyardTier.SMALL] == ShipyardTierRulesData(
        max_active_orders=2, slipways=1
    )
    assert sb.shipyard_tiers[ShipyardTier.MEDIUM] == ShipyardTierRulesData(
        max_active_orders=3, slipways=2
    )
    assert sb.shipyard_tiers[ShipyardTier.LARGE] == ShipyardTierRulesData(
        max_active_orders=5, slipways=3
    )

    frontier_small_deep_ports = {"yazhou", "makassar"}
    for c in bundle.world_map.cities:
        if c.harbor_depth is HarborDepth.DEEP and c.city_id not in frontier_small_deep_ports:
            assert c.shipyard_tier is ShipyardTier.MEDIUM
        else:
            assert c.shipyard_tier is ShipyardTier.SMALL
        assert len(c.shipyard_regions) >= 1

    for st in bundle.ship_types:
        if st.buildable:
            assert st.build_days >= 1
        else:
            assert st.build_days == 0

    rules_json = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    meta = rules_json["parameter_metadata"]
    assert "shipbuilding.shipyard_tiers" in meta or "shipbuilding" in meta
    assert "shipbuilding.pickup_overdue_redirect_days" in meta
    assert "shipbuilding.buy_order_escalation_grace_days" in meta
    assert "shipbuilding.buy_order_escalation_step_days" in meta
    assert "shipbuilding.buy_order_escalation_step_increment" in meta
    assert "shipbuilding.buy_order_max_price_multiplier" in meta
    assert sb.buy_order_escalation_grace_days >= 0
    assert sb.buy_order_escalation_step_days >= 1
    assert sb.buy_order_escalation_step_increment >= 0
    assert sb.buy_order_max_price_multiplier >= sb.buy_order_price_multiplier

    # 非法 build_days 檢核（可建造船 build_days <= 0 / 不可建造船 build_days != 0）
    buildable_idx = next(i for i, st in enumerate(bundle.ship_types) if st.buildable)
    bad_ships = list(bundle.ship_types)
    bad_ships[buildable_idx] = dataclasses.replace(bad_ships[buildable_idx], build_days=0)
    errs_bad_bd = validate_world_data(dataclasses.replace(bundle, ship_types=tuple(bad_ships)))
    assert any("build_days" in e for e in errs_bad_bd)

    non_buildable_idx = next(i for i, st in enumerate(bundle.ship_types) if not st.buildable)
    bad_ships2 = list(bundle.ship_types)
    bad_ships2[non_buildable_idx] = dataclasses.replace(
        bad_ships2[non_buildable_idx], build_days=5
    )
    errs_bad_nbd = validate_world_data(dataclasses.replace(bundle, ship_types=tuple(bad_ships2)))
    assert any("build_days" in e for e in errs_bad_nbd)

    # 非法 shipyard_regions（空白）與船塢分成總和 != 1
    bad_cities = list(bundle.world_map.cities)
    bad_cities[0] = dataclasses.replace(bad_cities[0], shipyard_regions=("  ",))
    errs_bad_reg = validate_world_data(
        dataclasses.replace(
            bundle, world_map=dataclasses.replace(bundle.world_map, cities=tuple(bad_cities))
        )
    )
    assert any("shipyard_regions" in e for e in errs_bad_reg)

    bad_cities2 = list(bundle.world_map.cities)
    bad_cities2[0] = dataclasses.replace(
        bad_cities2[0],
        shipyard=CityShipyardData(city_revenue_share=Fraction(1, 2)),
    )
    errs_bad_share = validate_world_data(
        dataclasses.replace(
            bundle, world_map=dataclasses.replace(bundle.world_map, cities=tuple(bad_cities2))
        )
    )
    assert any("總和為 1" in e for e in errs_bad_share)

    # 非法 slipways / max_active_orders 與急單階梯追價參數結構檢查
    from silver_sim.shipbuilding import ShipyardTierSpec

    bad_sb = dataclasses.replace(
        sb,
        shipyard_tiers={
            **sb.shipyard_tiers,
            ShipyardTier.SMALL: ShipyardTierRulesData(max_active_orders=1, slipways=2),
        },
    )
    errs_bad_tier = validate_world_data(
        dataclasses.replace(bundle, rules=dataclasses.replace(bundle.rules, shipbuilding=bad_sb))
    )
    assert any("max_active_orders" in e for e in errs_bad_tier)
    with pytest.raises(ValueError):
        ShipyardTierSpec(tier=ShipyardTier.SMALL, max_active_orders=1, slipways=2)

    bad_sb_esc = dataclasses.replace(
        sb,
        buy_order_escalation_grace_days=-1,
        buy_order_escalation_step_days=0,
        buy_order_escalation_step_increment=Fraction(-1, 10),
        buy_order_max_price_multiplier=sb.buy_order_price_multiplier - Fraction(1, 10),
    )
    errs_bad_esc = validate_world_data(
        dataclasses.replace(
            bundle, rules=dataclasses.replace(bundle.rules, shipbuilding=bad_sb_esc)
        )
    )
    assert any("buy_order_escalation_grace_days" in e for e in errs_bad_esc)
    assert any("buy_order_escalation_step_days" in e for e in errs_bad_esc)
    assert any("buy_order_escalation_step_increment" in e for e in errs_bad_esc)
    assert any("buy_order_max_price_multiplier" in e for e in errs_bad_esc)


def test_g19_5x_opening_economy_and_half_sailor_wage() -> None:
    """鎖定 G19 5x 開局經濟總數、戰略工坊節流、1x 商隊不變、max_ships_per_fleet=12 與水手工資減半。"""
    bundle = _load_bundle()
    assert len(bundle.world_map.cities) == 18

    pop_by_class: dict[ResidentClass, int] = {
        ResidentClass.POOR: 0,
        ResidentClass.MIDDLE: 0,
        ResidentClass.ELITE: 0,
        ResidentClass.RICH: 0,
    }
    hk_pop: dict[ResidentClass, int] | None = None
    total_beds = 0
    total_housing_buildings = 0
    core_housing_buildings = 0
    outer_housing_buildings = 0
    hk_housing_counts = (0, 0)
    total_workshops = 0
    special_counts: dict[str, int] = {}
    seen_ws_ids: set[str] = set()

    for city in bundle.world_map.cities:
        for cls_key, count in city.initial_populations.items():
            pop_by_class[cls_key] += count
        total_housing_buildings += len(city.housing_buildings)
        c_core = sum(1 for h in city.housing_buildings if h.location_score == 100)
        c_outer = sum(1 for h in city.housing_buildings if h.location_score == 60)
        core_housing_buildings += c_core
        outer_housing_buildings += c_outer
        if city.city_id == "hongkong":
            hk_pop = dict(city.initial_populations)
            hk_housing_counts = (c_core, c_outer)
        total_beds += sum(h.beds for h in city.housing_buildings)
        for ws in city.workshops:
            total_workshops += 1
            assert ws.workshop_id not in seen_ws_ids
            seen_ws_ids.add(ws.workshop_id)
            if ws.recipe_id in ("ws_weapons", "ws_cannons", "ws_tung_oil"):
                special_counts[ws.recipe_id] = special_counts.get(ws.recipe_id, 0) + 1

    assert sum(pop_by_class.values()) == 10598  # G30B：大員減配 18 座工坊，分散 7 座（淨減 11×22=242 貧民）
    assert pop_by_class == {
        ResidentClass.POOR: 7798,
        ResidentClass.MIDDLE: 1920,
        ResidentClass.ELITE: 530,
        ResidentClass.RICH: 350,
    }
    assert hk_pop == {
        ResidentClass.POOR: 233,
        ResidentClass.MIDDLE: 250,
        ResidentClass.ELITE: 63,
        ResidentClass.RICH: 24,
    }
    assert total_housing_buildings == 449
    assert core_housing_buildings == 271
    assert outer_housing_buildings == 178
    assert hk_housing_counts == (11, 7)
    assert total_beds == 17960
    assert total_workshops == 324  # G33：10,598 人全鏈配平
    assert special_counts == {"ws_weapons": 2, "ws_cannons": 2, "ws_tung_oil": 3}

    ships_by_id = {st.ship_type_id: st for st in bundle.ship_types}
    n_traders = len(bundle.world_map.traders)
    n_fleets = sum(len(tr.fleets) for tr in bundle.world_map.traders)
    n_ships = sum(len(fl.ships) for tr in bundle.world_map.traders for fl in tr.fleets)
    total_cap = sum(
        ships_by_id[sh.ship_type_id].cargo_capacity
        for tr in bundle.world_map.traders
        for fl in tr.fleets
        for sh in fl.ships
    )
    total_crew = sum(
        ships_by_id[sh.ship_type_id].min_crew
        for tr in bundle.world_map.traders
        for fl in tr.fleets
        for sh in fl.ships
    )
    assert n_traders == 33
    assert n_fleets == 33
    assert n_ships == 33
    assert total_cap == Fraction(6240, 1)
    assert total_crew == 414

    raw_rules = json.loads((DATA_DIR / "economy_rules.json").read_text(encoding="utf-8"))
    assert raw_rules["shipping"]["sailor_wage_per_day"] == "1"
    assert bundle.rules.sailor_wage_per_day == Fraction(1, 1)
    assert raw_rules["city_expansion"]["initial_city_cash"] == "250000"
    assert raw_rules["city_expansion"]["city_wallet_safety_reserve"] == "100000"
    assert raw_rules["city_expansion"]["housing_max_new_per_review"] == 35
    assert raw_rules["trader_ai"]["fleet_expansion"]["max_ships_per_fleet"] == 12
    assert raw_rules["naval_combat"]["max_ships_per_fleet"] == 12


