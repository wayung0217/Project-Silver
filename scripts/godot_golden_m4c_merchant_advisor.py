"""Godot 移植專項 M4C 批次一黃金檔產生器：高級商人跨城情報過濾與四象限顧問（merchant_advisor.py）。

以 Python 凍結核心 silver_sim.merchant_advisor 為 Oracle，產出 godot/tests/golden/m4c_merchant_advisor.json（緊湊 JSON，零浮點）：
- config_validation：data/economy_rules.json 集中參數建構＋完整非法值拒絕矩陣
- filter_fresh_external_intels：排除本港、未來 tick／逾 max_age_ticks 剃除、重複港取最新、Dictionary 與列表輸入
- small_sample_and_weighted_avg：3 銷地／2 產地小樣本防呆門檻邊界、BigFrac 加權均價、consumption=0 安全歸類
- five_quadrants_and_priority_scores：5 種象限全覆蓋、extreme_glut 壓過缺船判斷、以及優先分 BigFrac 排序
"""

from __future__ import annotations

from fractions import Fraction
import json
from pathlib import Path
from typing import Any

from scripts.godot_golden_m2 import _decimal
from scripts.godot_golden_m4b_planner import _good_profile, bf_pair
from silver_sim.fixed_point import Quantity
from silver_sim.merchant_advisor import (
    ExternalGoodView,
    MerchantAdvisorConfig,
    analyze_external_good_view,
    classify_good_quadrant,
    compute_expansion_priority_score,
    filter_fresh_external_intels,
)
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel, PriceBand
from silver_sim.trader_ai import CityMarketIntel

REPO_ROOT = Path(__file__).resolve().parent.parent
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m4c_merchant_advisor.json"
RULES_JSON_PATH = REPO_ROOT / "data" / "economy_rules.json"

SOURCE_TAG = "l4d-accepted"
SCHEMA_VERSION = 1
MONEY_SCALE = 100
QTY_SCALE = 1000


def _serialize_config_raw(cfg: MerchantAdvisorConfig) -> dict[str, Any]:
    return {
        "high_price_ratio_of_base": bf_pair(cfg.high_price_ratio_of_base),
        "hot_shortage_price_ratio_of_base": bf_pair(cfg.hot_shortage_price_ratio_of_base),
        "local_shortage_band_day_ratio": bf_pair(cfg.local_shortage_band_day_ratio),
        "local_tight_stock_days": bf_pair(cfg.local_tight_stock_days),
        "export_local_max_stock_days": bf_pair(cfg.export_local_max_stock_days),
        "external_shortage_port_ratio": bf_pair(cfg.external_shortage_port_ratio),
        "external_producer_glut_port_ratio": bf_pair(cfg.external_producer_glut_port_ratio),
        "external_priority_bonus_weight": bf_pair(cfg.external_priority_bonus_weight),
        "mothball_extreme_glut_stock_days": bf_pair(cfg.mothball_extreme_glut_stock_days),
        "intel_max_age_days": cfg.intel_max_age_days,
        "min_external_consumer_ports": cfg.min_external_consumer_ports,
        "min_external_producer_ports": cfg.min_external_producer_ports,
    }


def _ext_view_to_json(v: ExternalGoodView) -> dict[str, Any]:
    return {
        "has_consumer_intel": v.has_consumer_intel,
        "consumer_ports": v.consumer_ports,
        "consumer_shortage_ports": v.consumer_shortage_ports,
        "consumer_shortage_ratio": bf_pair(v.consumer_shortage_ratio),
        "consumer_weighted_avg_price": bf_pair(v.consumer_weighted_avg_price),
        "consumer_is_shortage": v.consumer_is_shortage,
        "has_producer_intel": v.has_producer_intel,
        "producer_ports": v.producer_ports,
        "producer_glut_ports": v.producer_glut_ports,
        "producer_glut_ratio": bf_pair(v.producer_glut_ratio),
        "producer_is_glutted": v.producer_is_glutted,
        "producer_all_band0_critical": v.producer_all_band0_critical,
    }


def _make_intel(
    *,
    city_id: str,
    observed_tick: int,
    price_model: FiveBandPriceModel,
    stocks_raw: dict[str, int],
    daily_cons: dict[str, Fraction],
    true_cons: dict[str, Fraction],
    specialties: set[str],
) -> CityMarketIntel:
    return CityMarketIntel(
        city_id=city_id,
        qty_scale=QTY_SCALE,
        money_scale=MONEY_SCALE,
        trade_tax_rate=Fraction(1, 20),
        price_model=price_model,
        daily_consumption=DailyConsumptionSnapshot.from_mapping(daily_cons),
        specialty_goods=frozenset(specialties),
        stocks_by_good={
            gid: Quantity._from_trusted_raw(q, QTY_SCALE) for gid, q in stocks_raw.items()
        },
        observed_tick=observed_tick,
        buy_orders_by_good={},
        true_daily_consumption=DailyConsumptionSnapshot.from_mapping(true_cons),
        local_daily_production=None,
        total_population=None,
        active_workshop_counts_by_good=None,
        is_unknown_fallback=False,
    )


def _intel_spec_json(it: CityMarketIntel) -> dict[str, Any]:
    return {
        "city_id": it.city_id,
        "qty_scale": it.qty_scale,
        "money_scale": it.money_scale,
        "trade_tax_rate": bf_pair(it.trade_tax_rate),
        "observed_tick": it.observed_tick,
        "specialty_goods": sorted(it.specialty_goods),
        "stocks_by_good": {g: q.raw for g, q in sorted(it.stocks_by_good.items())},
        "daily_consumption": {
            g: bf_pair(it.consumption_of(g)) for g in sorted(it.stocks_by_good.keys())
        },
        "true_daily_consumption": {
            g: bf_pair(it.true_consumption_of(g)) for g in sorted(it.stocks_by_good.keys())
        },
    }


def _req_decimal(val: Any) -> Fraction:
    parsed = _decimal(str(val))
    assert parsed is not None
    return parsed


def _load_real_advisor_config() -> MerchantAdvisorConfig:
    rules = json.loads(RULES_JSON_PATH.read_text(encoding="utf-8"))
    ce = rules["city_expansion"]
    return MerchantAdvisorConfig(
        high_price_ratio_of_base=_req_decimal(ce["high_price_ratio_of_base"]),
        hot_shortage_price_ratio_of_base=_req_decimal(ce["hot_shortage_price_ratio_of_base"]),
        local_shortage_band_day_ratio=_req_decimal(ce["local_shortage_band_day_ratio"]),
        local_tight_stock_days=_req_decimal(ce["local_tight_stock_days"]),
        export_local_max_stock_days=_req_decimal(ce["export_local_max_stock_days"]),
        external_shortage_port_ratio=_req_decimal(ce["external_shortage_port_ratio"]),
        external_producer_glut_port_ratio=_req_decimal(ce["external_producer_glut_port_ratio"]),
        external_priority_bonus_weight=_req_decimal(ce["external_priority_bonus_weight"]),
        mothball_extreme_glut_stock_days=_req_decimal(ce["mothball_extreme_glut_stock_days"]),
        intel_max_age_days=int(ce["intel_max_age_days"]),
        min_external_consumer_ports=int(ce["min_external_consumer_ports"]),
        min_external_producer_ports=int(ce["min_external_producer_ports"]),
    )


def build_golden() -> dict[str, Any]:
    real_cfg = _load_real_advisor_config()
    good_profiles = {
        "silk": _good_profile(200),
        "tea": _good_profile(100),
        "porcelain": _good_profile(160),
        "iron_ware": _good_profile(120),
    }
    pm = FiveBandPriceModel(profiles=good_profiles)
    pm_spec_json = {
        gid: {
            "base_price": bf_pair(p.base_price),
            "price_floor": bf_pair(p.price_floor),
            "price_ceiling": bf_pair(p.price_ceiling),
            "elasticity": bf_pair(p.elasticity),
            "band0_width_days": bf_pair(p.band0_width_days),
            "band1_width_days": bf_pair(p.band1_width_days),
            "band2_base_width_days": bf_pair(p.band2_base_width_days),
            "specialty_band2_multiplier": bf_pair(p.specialty_band2_multiplier),
            "band2_half_swing_ratio": bf_pair(p.band2_half_swing_ratio),
            "band1_swing_ratio": bf_pair(p.band1_swing_ratio),
        }
        for gid, p in sorted(good_profiles.items())
    }

    # 1. Config 驗證（合法＋非法矩陣）
    base_raw = _serialize_config_raw(real_cfg)
    invalid_cases: list[dict[str, Any]] = []
    bad_patches: list[tuple[str, dict[str, Any]]] = [
        ("high_price_below_1", {"high_price_ratio_of_base": ["9", "10"]}),
        ("hot_price_below_1", {"hot_shortage_price_ratio_of_base": ["1", "2"]}),
        ("band_day_ratio_zero", {"local_shortage_band_day_ratio": ["0", "1"]}),
        ("band_day_ratio_gt_1", {"local_shortage_band_day_ratio": ["11", "10"]}),
        ("local_tight_neg", {"local_tight_stock_days": ["-1", "1"]}),
        ("ext_short_zero", {"external_shortage_port_ratio": ["0", "1"]}),
        ("ext_glut_gt_1", {"external_producer_glut_port_ratio": ["3", "2"]}),
        ("bonus_neg", {"external_priority_bonus_weight": ["-1", "10"]}),
        ("mothball_neg", {"mothball_extreme_glut_stock_days": ["-1", "1"]}),
        ("max_age_neg", {"intel_max_age_days": -1}),
        ("min_cons_zero", {"min_external_consumer_ports": 0}),
        ("min_prod_zero", {"min_external_producer_ports": 0}),
    ]
    for bad_name, patch in bad_patches:
        bad_raw = dict(base_raw)
        bad_raw.update(patch)
        invalid_cases.append({"name": bad_name, "raw": bad_raw})

    # 2. filter_fresh_external_intels（含本城、未來、超齡、同城多版本）
    # band0 <= 1d, band1 (1..4d), band2 [4..11d], band3 (11..?), band4 glut
    list_inputs = [
        _make_intel(
            city_id="quanzhou",
            observed_tick=100,
            price_model=pm,
            stocks_raw={"silk": 2000, "tea": 2000, "iron_ware": 0},
            daily_cons={"silk": Fraction(2), "tea": Fraction(2), "iron_ware": Fraction(0)},
            true_cons={"silk": Fraction(2), "tea": Fraction(2), "iron_ware": Fraction(0)},
            specialties={"silk"},
        ),
        _make_intel(
            city_id="fuzhou",
            observed_tick=40,
            price_model=pm,
            stocks_raw={"silk": 1000, "tea": 20000, "iron_ware": 5000},
            daily_cons={"silk": Fraction(3), "tea": Fraction(2), "iron_ware": Fraction(0)},
            true_cons={"silk": Fraction(3), "tea": Fraction(2), "iron_ware": Fraction(0)},
            specialties={"tea"},
        ),
        _make_intel(
            city_id="fuzhou",
            observed_tick=95,
            price_model=pm,
            stocks_raw={"silk": 1500, "tea": 50000, "iron_ware": 8000},
            daily_cons={"silk": Fraction(3, 2), "tea": Fraction(2), "iron_ware": Fraction(0)},
            true_cons={"silk": Fraction(3, 2), "tea": Fraction(2), "iron_ware": Fraction(0)},
            specialties={"tea"},
        ),
        _make_intel(
            city_id="ningbo",
            observed_tick=90,
            price_model=pm,
            stocks_raw={"silk": 3000, "tea": 60000, "iron_ware": 1000},
            daily_cons={"silk": Fraction(2), "tea": Fraction(3), "iron_ware": Fraction(0)},
            true_cons={"silk": Fraction(2), "tea": Fraction(3), "iron_ware": Fraction(0)},
            specialties={"silk", "tea"},
        ),
        _make_intel(
            city_id="macau",
            observed_tick=76,
            price_model=pm,
            stocks_raw={"silk": 500, "tea": 500, "iron_ware": 500},
            daily_cons={"silk": Fraction(1), "tea": Fraction(2), "iron_ware": Fraction(1)},
            true_cons={"silk": Fraction(1), "tea": Fraction(2), "iron_ware": Fraction(1)},
            specialties=set(),
        ),
        _make_intel(
            city_id="zhangzhou",
            observed_tick=75,  # age = 25 > 24 -> stale
            price_model=pm,
            stocks_raw={"silk": 100, "tea": 100, "iron_ware": 100},
            daily_cons={"silk": Fraction(1), "tea": Fraction(1), "iron_ware": Fraction(1)},
            true_cons={"silk": Fraction(1), "tea": Fraction(1), "iron_ware": Fraction(1)},
            specialties=set(),
        ),
        _make_intel(
            city_id="naha",
            observed_tick=101,  # future -> ignored
            price_model=pm,
            stocks_raw={"silk": 100, "tea": 100, "iron_ware": 100},
            daily_cons={"silk": Fraction(1), "tea": Fraction(1), "iron_ware": Fraction(1)},
            true_cons={"silk": Fraction(1), "tea": Fraction(1), "iron_ware": Fraction(1)},
            specialties=set(),
        ),
        _make_intel(
            city_id="keelung",
            observed_tick=98,
            price_model=pm,
            stocks_raw={"silk": 4000, "tea": 900, "iron_ware": 2000},
            daily_cons={"silk": Fraction(2), "tea": Fraction(3), "iron_ware": Fraction(2)},
            true_cons={"silk": Fraction(0), "tea": Fraction(3), "iron_ware": Fraction(2)},
            specialties={"silk"},
        ),
    ]
    filtered = filter_fresh_external_intels(
        list_inputs,
        observer_port_id="quanzhou",
        current_tick=100,
        max_age_ticks=24,
    )
    dict_inputs = {
        "a": list_inputs[0],
        "b": list_inputs[2],  # fuzhou 95
        "c": list_inputs[3],  # ningbo 90
        "d": list_inputs[4],  # macau 76
        "e": list_inputs[7],  # keelung 98
    }
    filtered_from_dict = filter_fresh_external_intels(
        dict_inputs,
        observer_port_id="quanzhou",
        current_tick=100,
        max_age_ticks=24,
    )

    # 3. 小樣本門檻邊界（real_cfg: min_consumer=3, min_producer=2）vs 放鬆版（1, 1）
    # filtered 中有：fuzhou(95), keelung(98), macau(76), ningbo(90) -> 共 4 外港
    # silk: true_dem>0 港 = fuzhou(1.5), macau(1), ningbo(2) => 3 銷地港（剛好過 real_cfg>=3！）；keelung true_dem=0 不計銷地。
    # silk: specialty 港 = keelung, ningbo => 2 產地港（剛好過 real_cfg>=2！）。
    # iron_ware: true_dem>0 港 = keelung(2), macau(1) => 2 銷地港（<3 被 real_cfg 小樣本擋，=1 放行），且 keelung/fuzhou/ningbo cons_ref=0 判為 BAND_4_GLUT 安全通過。
    # 再測一組僅保留 fuzhou, keelung, ningbo（silk 只有 2 銷地 <3，1 缺產地? 皆有 2 產地）對比。
    sub_2cons = {
        k: v for k, v in filtered.items() if k in ("fuzhou", "ningbo", "keelung")
    }
    relaxed_cfg = MerchantAdvisorConfig(
        high_price_ratio_of_base=real_cfg.high_price_ratio_of_base,
        hot_shortage_price_ratio_of_base=real_cfg.hot_shortage_price_ratio_of_base,
        local_shortage_band_day_ratio=real_cfg.local_shortage_band_day_ratio,
        local_tight_stock_days=real_cfg.local_tight_stock_days,
        export_local_max_stock_days=real_cfg.export_local_max_stock_days,
        external_shortage_port_ratio=real_cfg.external_shortage_port_ratio,
        external_producer_glut_port_ratio=real_cfg.external_producer_glut_port_ratio,
        external_priority_bonus_weight=real_cfg.external_priority_bonus_weight,
        mothball_extreme_glut_stock_days=real_cfg.mothball_extreme_glut_stock_days,
        intel_max_age_days=real_cfg.intel_max_age_days,
        min_external_consumer_ports=1,
        min_external_producer_ports=1,
    )

    view_cases_spec: list[tuple[str, str, int, MerchantAdvisorConfig, dict[str, CityMarketIntel]]] = [
        ("silk_real_gate_pass_3c_2p", "silk", 200, real_cfg, filtered),
        ("silk_below_consumer_gate_2c", "silk", 200, real_cfg, sub_2cons),
        ("tea_real_gate", "tea", 100, real_cfg, filtered),
        ("iron_ware_gate_blocked_zero_cons", "iron_ware", 120, real_cfg, filtered),
        ("iron_ware_relaxed_gate_open", "iron_ware", 120, relaxed_cfg, filtered),
    ]
    view_cases: list[dict[str, Any]] = []
    views_by_name: dict[str, ExternalGoodView] = {}
    for cname, gid, base_p, cfg_x, intels_x in view_cases_spec:
        ev = analyze_external_good_view(
            gid,
            base_price=Fraction(base_p),
            fresh_external_intels=intels_x,
            config=cfg_x,
        )
        views_by_name[cname] = ev
        view_cases.append({
            "name": cname,
            "good_id": gid,
            "base_price": bf_pair(Fraction(base_p)),
            "use_relaxed_cfg": cfg_x is relaxed_cfg,
            "external_city_ids": sorted(intels_x.keys()),
            "expected": _ext_view_to_json(ev),
        })

    # 4. 五象限判定全覆蓋 ＋ 擴建優先分
    silk_short_view = views_by_name["silk_real_gate_pass_3c_2p"]
    tea_glut_view = views_by_name["tea_real_gate"]
    blocked_view = views_by_name["silk_below_consumer_gate_2c"]

    # 構造單獨一個 "consumer_shortage=True & producer_is_glutted=False" 的外港視角供 TRUE_TIGHT 測試
    tight_ext = {
        "p1": _make_intel(
            city_id="p1", observed_tick=99, price_model=pm,
            stocks_raw={"porcelain": 500}, daily_cons={"porcelain": Fraction(2)},
            true_cons={"porcelain": Fraction(2)}, specialties=set(),
        ),
        "p2": _make_intel(
            city_id="p2", observed_tick=99, price_model=pm,
            stocks_raw={"porcelain": 1000}, daily_cons={"porcelain": Fraction(2)},
            true_cons={"porcelain": Fraction(2)}, specialties={"porcelain"},
        ),
        "p3": _make_intel(
            city_id="p3", observed_tick=99, price_model=pm,
            stocks_raw={"porcelain": 1200}, daily_cons={"porcelain": Fraction(2)},
            true_cons={"porcelain": Fraction(2)}, specialties={"porcelain"},
        ),
    }
    porcelain_hot_view = analyze_external_good_view(
        "porcelain", base_price=Fraction(160), fresh_external_intels=tight_ext, config=real_cfg
    )
    view_cases.append({
        "name": "porcelain_hot_shortage_no_glut",
        "good_id": "porcelain",
        "base_price": bf_pair(Fraction(160)),
        "use_relaxed_cfg": False,
        "external_city_ids": sorted(tight_ext.keys()),
        "expected": _ext_view_to_json(porcelain_hot_view),
    })

    quadrant_inputs: list[tuple[str, str, int, bool, bool, bool, ExternalGoodView]] = [
        ("input_distress_overrides_all", "tea_glut", PriceBand.BAND_4_GLUT.value, True, True, True, porcelain_hot_view),
        ("band4_bottleneck_when_short", "porcelain_hot", PriceBand.BAND_4_GLUT.value, False, False, False, porcelain_hot_view),
        ("band4_true_glut_extreme_override", "porcelain_hot", PriceBand.BAND_4_GLUT.value, True, False, False, porcelain_hot_view),
        ("band4_true_glut_no_ext_short", "tea_glut", PriceBand.BAND_4_GLUT.value, False, False, False, tea_glut_view),
        ("band3_bottleneck_when_short", "silk_short", PriceBand.BAND_3_SURPLUS.value, False, False, False, silk_short_view),
        ("band3_equilibrium_when_extreme", "silk_short", PriceBand.BAND_3_SURPLUS.value, True, False, False, silk_short_view),
        ("local_tight_ok_true_tight", "tea_glut", PriceBand.BAND_2_EQUILIBRIUM.value, False, False, True, tea_glut_view),
        ("ext_short_no_prod_glut_true_tight", "porcelain_hot", PriceBand.BAND_2_EQUILIBRIUM.value, False, False, False, porcelain_hot_view),
        ("ext_short_with_prod_glut_equilibrium", "silk_short", PriceBand.BAND_2_EQUILIBRIUM.value, False, False, False, silk_short_view),
        ("equilibrium_when_gate_blocked", "blocked", PriceBand.BAND_2_EQUILIBRIUM.value, False, False, False, blocked_view),
    ]
    quadrant_cases: list[dict[str, Any]] = []
    band_str_to_int = {
        PriceBand.BAND_0_CRITICAL.value: 0,
        PriceBand.BAND_1_SHORTAGE.value: 1,
        PriceBand.BAND_2_EQUILIBRIUM.value: 2,
        PriceBand.BAND_3_SURPLUS.value: 3,
        PriceBand.BAND_4_GLUT.value: 4,
    }
    ext_source_map = {
        "porcelain_hot": "porcelain_hot_shortage_no_glut",
        "silk_short": "silk_real_gate_pass_3c_2p",
        "tea_glut": "tea_real_gate",
        "blocked": "silk_below_consumer_gate_2c",
    }
    view_lookup = {
        "porcelain_hot": porcelain_hot_view,
        "silk_short": silk_short_view,
        "tea_glut": tea_glut_view,
        "blocked": blocked_view,
    }
    for qname, vkey, band_s, ext_glut, sev_dist, loc_tight, vobj in quadrant_inputs:
        res_q = classify_good_quadrant(
            local_band=PriceBand(band_s),
            extreme_glut=ext_glut,
            severe_distress=sev_dist,
            local_tight_ok=loc_tight,
            ext_view=vobj,
        )
        quadrant_cases.append({
            "name": qname,
            "local_band": band_str_to_int[band_s],
            "extreme_glut": ext_glut,
            "severe_distress": sev_dist,
            "local_tight_ok": loc_tight,
            "view_case": ext_source_map[vkey],
            "expected_quadrant": res_q.value,
        })

    priority_cases: list[dict[str, Any]] = []
    for pname, avg_px, base_px, vkey in [
        ("porcelain_bonus_applied", Fraction(240, 1), Fraction(160, 1), "porcelain_hot"),
        ("silk_suppressed_by_prod_glut", Fraction(300, 1), Fraction(200, 1), "silk_short"),
        ("base_price_zero_fallback_one", Fraction(240, 1), Fraction(0, 1), "porcelain_hot"),
    ]:
        sc = compute_expansion_priority_score(
            avg_local_price=avg_px,
            base_price=base_px,
            ext_view=view_lookup[vkey],
            config=real_cfg,
        )
        priority_cases.append({
            "name": pname,
            "avg_local_price": bf_pair(avg_px),
            "base_price": bf_pair(base_px),
            "view_case": ext_source_map[vkey],
            "expected_score": bf_pair(sc),
        })

    all_intels_pool = [_intel_spec_json(it) for it in list_inputs] + [
        _intel_spec_json(it) for it in tight_ext.values()
    ]
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "price_model": pm_spec_json,
        "real_config": base_raw,
        "relaxed_config": _serialize_config_raw(relaxed_cfg),
        "invalid_configs": invalid_cases,
        "intels_pool_list": [_intel_spec_json(it) for it in list_inputs],
        "extra_tight_intels": [_intel_spec_json(it) for it in tight_ext.values()],
        "dict_input_indices": [0, 2, 3, 4, 7],
        "filter_expected_from_list": sorted(filtered.keys()),
        "filter_expected_from_dict": sorted(filtered_from_dict.keys()),
        "filtered_observed_ticks": {cid: it.observed_tick for cid, it in sorted(filtered.items())},
        "view_cases": view_cases,
        "quadrant_cases": quadrant_cases,
        "priority_cases": priority_cases,
    }


def main() -> int:
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(build_golden(), sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n"
    OUTPUT_PATH.write_bytes(text.encode("utf-8"))
    print(f"已寫出 {OUTPUT_PATH}（{len(text)} 位元組）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
