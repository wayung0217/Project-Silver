"""Godot 移植專項 M5 批次一黃金檔產生器：city_expansion.gd（D1 動態擴建與 20% 檔位調控）。

以凍結 Python 核心 silver_sim.city_expansion 為 Oracle，產出 godot/tests/golden/m5_city_expansion.json：
- phase_injection_16_cities：真實 16 城 seed=42 相位派定與注入比對
- l4d_g2_land_rent_margin_boundary：L4D 護欄 G2 扣入方案 A 定額地租後保守毛利通過／攔截與損益對齊
- dual_track_step_down：雙軌降檔（T2 嚴重失血直落 0%、T1 免疫嚴重軌、56 天保護＋TRUE_GLUT 緩降 20%、缺船不降）
- free_step_up_cooldown_and_ping_pong：免費升檔三段冷卻（T1 0% 紅燈 7 天 vs T2 等 28 天／備料／毛利）＋ ping_pong 計數
- housing_five_gates_three_rings_and_wallet_gate：住宅五關卡、三圈選址、14.0 現金倍率與城主 20,000 安全線擋建
- b1_advisor_workshop_expansion_and_wallet_gate：B-1 跨港情報、優先分排序、0→1 暖機與假設試算、勞力前瞻與 20,000 擋建
- closed_loop_four_account_35d：真實 data/*.json fuzhou 35 天四帳閉環（單城＋擴建＋會計四大紅線 0 raw）
"""

from __future__ import annotations

import argparse
from dataclasses import replace
from fractions import Fraction
import json
from pathlib import Path
import sys
from typing import Any, cast

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from scripts.godot_golden_m4c_simulation import (
    _export_exact_summary_min,
    _serialize_bucket_exact,
    _serialize_config,
    _serialize_profiles,
    _total_goods_by_good,
)
from silver_sim.accounting import AccountingEngine, PnLBucket
from silver_sim.city_expansion import (
    CityExpansionConfig,
    CityExpansionEngine,
    WorkshopRecipeBlueprint,
)
from silver_sim.construction import ConstructionRulesConfig, HousingZoneQuota, HousingZoneRing
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import FleetRegistry
from silver_sim.ledger import MARS_POOL_ACCOUNT, AccountId, AccountType, Ledger
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.pricing import DailyConsumptionSnapshot, FiveBandPriceModel, GoodPriceProfile
from silver_sim.settlement import ResidentClass
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    PreStep9CitySnapshot,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.trader_ai import CityMarketIntel, MarketIntelProvider
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world_data import build_world_from_data, load_world_data

DATA_DIR = REPO_ROOT / "data"
OUTPUT_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m5_city_expansion.json"

SCHEMA_VERSION = 1
SOURCE_TAG = "l4d-accepted"
QTY_SCALE = 1000
MONEY_SCALE = 100
DEFAULT_TICKS_PER_DAY = 24


def _bf(v: Fraction) -> list[str]:
    return [str(v.numerator), str(v.denominator)]


def _acct_pair(a: AccountId) -> list[str]:
    return [a.account_type.value, a.entity_id]


def _profile(base: int, elasticity: Fraction = Fraction(1, 2)) -> GoodPriceProfile:
    return GoodPriceProfile(
        base_price=Fraction(base, 1),
        price_floor=Fraction(base, 5),
        price_ceiling=Fraction(base * 5, 2),
        elasticity=elasticity,
        band0_width_days=Fraction(3, 1),
        band1_width_days=Fraction(7, 1),
        band2_base_width_days=Fraction(10, 1),
        specialty_band2_multiplier=Fraction(2, 1),
        band2_half_swing_ratio=Fraction(5, 100),
        band1_swing_ratio=Fraction(25, 100),
    )


def _serialize_ce_config(cfg: CityExpansionConfig) -> dict[str, Any]:
    return {
        "enabled": cfg.enabled,
        "decision_interval_days": cfg.decision_interval_days,
        "city_wallet_gate_enabled": cfg.city_wallet_gate_enabled,
        "city_wallet_safety_reserve": _bf(cfg.city_wallet_safety_reserve),
        "housing_standard_beds": cfg.housing_standard_beds,
        "housing_zone_scores": dict(sorted(cfg.housing_zone_scores.items())),
        "housing_zone_vacant_ratios": {
            k: _bf(v) for k, v in sorted(cfg.housing_zone_vacant_ratios.items())
        },
        "housing_occupancy_trigger_ratio": _bf(cfg.housing_occupancy_trigger_ratio),
        "housing_min_actual_occupancy_ratio": _bf(cfg.housing_min_actual_occupancy_ratio),
        "housing_lookahead_days": cfg.housing_lookahead_days,
        "housing_max_new_per_review": cfg.housing_max_new_per_review,
        "city_safety_reserve_days": _bf(cfg.city_safety_reserve_days),
        "player_safety_reserve_days": _bf(cfg.player_safety_reserve_days),
        "buy_order_price_multiplier": _bf(cfg.buy_order_price_multiplier),
        "buy_order_market_premium_multiplier": _bf(cfg.buy_order_market_premium_multiplier),
        "housing_buy_order_priority_rank": cfg.housing_buy_order_priority_rank,
        "workshop_buy_order_priority_rank": cfg.workshop_buy_order_priority_rank,
        "housing_build_days": cfg.housing_build_days,
        "workshop_build_days": cfg.workshop_build_days,
        "construction_cash_cost_ratio_of_materials": _bf(cfg.construction_cash_cost_ratio_of_materials),
        "housing_construction_cash_cost_ratio_of_materials": (
            _bf(cfg.housing_construction_cash_cost_ratio_of_materials)
            if cfg.housing_construction_cash_cost_ratio_of_materials is not None
            else None
        ),
        "workshop_construction_cash_cost_ratio_of_materials_by_tier": (
            {
                str(t): _bf(r)
                for t, r in sorted(
                    cfg.workshop_construction_cash_cost_ratio_of_materials_by_tier.items()
                )
            }
            if cfg.workshop_construction_cash_cost_ratio_of_materials_by_tier
            is not None
            else None
        ),
        "housing_build_materials": {
            k: _bf(v) for k, v in sorted(cfg.housing_build_materials.items())
        },
        "workshop_build_materials_by_tier": {
            str(t): {k: _bf(v) for k, v in sorted(mats.items())}
            for t, mats in sorted(cfg.workshop_build_materials_by_tier.items())
        },
        "workshop_capacity_band_step": _bf(cfg.workshop_capacity_band_step),
        "workshop_expansion_cooldown_days": cfg.workshop_expansion_cooldown_days,
        "workshop_hot_expansion_cooldown_days": cfg.workshop_hot_expansion_cooldown_days,
        "existing_workshop_min_occupancy_ratio": _bf(cfg.existing_workshop_min_occupancy_ratio),
        "signal_window_days": cfg.signal_window_days,
        "high_price_ratio_of_base": _bf(cfg.high_price_ratio_of_base),
        "hot_shortage_price_ratio_of_base": _bf(cfg.hot_shortage_price_ratio_of_base),
        "local_shortage_band_day_ratio": _bf(cfg.local_shortage_band_day_ratio),
        "local_tight_stock_days": _bf(cfg.local_tight_stock_days),
        "export_local_max_stock_days": _bf(cfg.export_local_max_stock_days),
        "startup_zero_to_one_warmup_days": cfg.startup_zero_to_one_warmup_days,
        "intel_max_age_days": cfg.intel_max_age_days,
        "external_shortage_port_ratio": _bf(cfg.external_shortage_port_ratio),
        "external_producer_glut_port_ratio": _bf(cfg.external_producer_glut_port_ratio),
        "external_priority_bonus_weight": _bf(cfg.external_priority_bonus_weight),
        "min_expansion_margin_ratio": _bf(cfg.min_expansion_margin_ratio),
        "upgrade_base_lookahead_days": cfg.upgrade_base_lookahead_days,
        "upgrade_base_min_people": cfg.upgrade_base_min_people,
        "workshop_post_start_grace_days": cfg.workshop_post_start_grace_days,
        "workshop_severe_post_start_grace_days": cfg.workshop_severe_post_start_grace_days,
        "workshop_mothball_cooldown_days": cfg.workshop_mothball_cooldown_days,
        "loss_window_days": cfg.loss_window_days,
        "loss_days_trigger": cfg.loss_days_trigger,
        "severe_loss_margin_threshold": _bf(cfg.severe_loss_margin_threshold),
        "severe_loss_days_trigger": cfg.severe_loss_days_trigger,
        "mothball_extreme_glut_stock_days": _bf(cfg.mothball_extreme_glut_stock_days),
        "workshop_reopen_cooldown_days": cfg.workshop_reopen_cooldown_days,
        "workshop_t1_emergency_reopen_cooldown_days": cfg.workshop_t1_emergency_reopen_cooldown_days,
        "reopen_min_input_buffer_days": _bf(cfg.reopen_min_input_buffer_days),
        "reopen_local_max_stock_days": _bf(cfg.reopen_local_max_stock_days),
        "reopen_export_max_stock_days": _bf(cfg.reopen_export_max_stock_days),
        "ping_pong_window_days": cfg.ping_pong_window_days,
        "min_external_consumer_ports": cfg.min_external_consumer_ports,
        "min_external_producer_ports": cfg.min_external_producer_ports,
        "land_rent_enabled": cfg.land_rent_enabled,
        "workshop_land_rent_by_tier": {
            str(t): _bf(v) for t, v in sorted(cfg.workshop_land_rent_by_tier.items())
        },
        "lord_allow_higher_tier_workshops": cfg.lord_allow_higher_tier_workshops,
        "lord_fallback_housing_occupancy_ratio": (
            _bf(cfg.lord_fallback_housing_occupancy_ratio)
            if cfg.lord_fallback_housing_occupancy_ratio is not None
            else None
        ),
        "excess_market_direct_buy_enabled": cfg.excess_market_direct_buy_enabled,
        "excess_market_direct_buy_max_base_ratio": _bf(cfg.excess_market_direct_buy_max_base_ratio),
        "band4_glut_throttle_enabled": cfg.band4_glut_throttle_enabled,
        "band4_glut_throttle_trigger_stock_days": cfg.band4_glut_throttle_trigger_stock_days,
        "band4_glut_throttle_recover_stock_days": cfg.band4_glut_throttle_recover_stock_days,
        "band4_glut_throttle_zero_consume_daily_output_mult": cfg.band4_glut_throttle_zero_consume_daily_output_mult,
        "band4_glut_throttle_output_rate_bps": cfg.band4_glut_throttle_output_rate_bps,
        "band4_glut_exempt_goods": list(cfg.band4_glut_exempt_goods),
        "price_floor_stop_bleed_enabled": cfg.price_floor_stop_bleed_enabled,
        "price_floor_stop_bleed_ratio_of_base": _bf(cfg.price_floor_stop_bleed_ratio_of_base),
        "price_floor_stop_bleed_days_trigger": cfg.price_floor_stop_bleed_days_trigger,
        "price_floor_stop_bleed_min_stock_days": _bf(cfg.price_floor_stop_bleed_min_stock_days),
        "price_floor_stop_bleed_grace_days": cfg.price_floor_stop_bleed_grace_days,
        "price_floor_stop_bleed_cooldown_days": cfg.price_floor_stop_bleed_cooldown_days,
        "price_floor_reopen_min_price_ratio_of_base": _bf(cfg.price_floor_reopen_min_price_ratio_of_base),
    }


def _serialize_construction_rules(cr: ConstructionRulesConfig) -> dict[str, Any]:
    return {
        "city_safety_reserve_days": _bf(cr.city_safety_reserve_days),
        "buy_order_price_multiplier": _bf(cr.buy_order_price_multiplier),
        "player_safety_reserve_days": _bf(cr.player_safety_reserve_days),
        "city_wallet_gate_enabled": cr.city_wallet_gate_enabled,
        "city_wallet_safety_reserve": _bf(cr.city_wallet_safety_reserve),
        "housing_buy_order_priority_rank": cr.housing_buy_order_priority_rank,
        "workshop_buy_order_priority_rank": cr.workshop_buy_order_priority_rank,
        "buy_order_market_premium_multiplier": _bf(cr.buy_order_market_premium_multiplier),
    }


def _serialize_blueprints(bps: dict[str, WorkshopRecipeBlueprint]) -> dict[str, Any]:
    return {
        gid: {
            "output_good_id": bp.output_good_id,
            "tier": bp.tier,
            "worker_class": bp.worker_class.value,
            "max_workers": bp.max_workers,
            "full_output_qty_raw": bp.full_output_qty.raw,
            "full_input_demands": [[ig, iq.raw] for ig, iq in bp.full_input_demands],
            "recipe_id": bp.recipe_id,
        }
        for gid, bp in sorted(bps.items())
    }


def _serialize_telemetry(engine: CityExpansionEngine) -> dict[str, Any]:
    tel = engine.telemetry_snapshot()
    return {
        "enabled": tel.enabled,
        "decision_interval_days": tel.decision_interval_days,
        "stagger_seed": tel.stagger_seed,
        "housing_started_total": tel.housing_started_total,
        "housing_completed_total": tel.housing_completed_total,
        "housing_started_by_ring": dict(sorted(tel.housing_started_by_ring.items())),
        "housing_completed_by_ring": dict(sorted(tel.housing_completed_by_ring.items())),
        "workshop_started_total": tel.workshop_started_total,
        "workshop_completed_total": tel.workshop_completed_total,
        "workshop_started_by_tier": {str(k): v for k, v in sorted(tel.workshop_started_by_tier.items())},
        "workshop_completed_by_tier": {str(k): v for k, v in sorted(tel.workshop_completed_by_tier.items())},
        "workshop_started_by_good": dict(sorted(tel.workshop_started_by_good.items())),
        "workshop_mothballed_total": tel.workshop_mothballed_total,
        "workshop_reopened_total": tel.workshop_reopened_total,
        "workshop_stopped_zero_total": tel.workshop_stopped_zero_total,
        "ping_pong_events": tel.ping_pong_events,
        "construction_cash_cost_raw": tel.construction_cash_cost_raw,
        "by_city": {
            cid: {
                "city_id": cs.city_id,
                "review_phase_day": cs.review_phase_day,
                "housing_started_total": cs.housing_started_total,
                "housing_completed_total": cs.housing_completed_total,
                "housing_started_by_ring": dict(sorted(cs.housing_started_by_ring.items())),
                "housing_completed_by_ring": dict(sorted(cs.housing_completed_by_ring.items())),
                "workshop_started_total": cs.workshop_started_total,
                "workshop_completed_total": cs.workshop_completed_total,
                "workshop_started_by_tier": {str(k): v for k, v in sorted(cs.workshop_started_by_tier.items())},
                "workshop_completed_by_tier": {str(k): v for k, v in sorted(cs.workshop_completed_by_tier.items())},
                "workshop_started_by_good": dict(sorted(cs.workshop_started_by_good.items())),
                "workshop_mothballed_total": cs.workshop_mothballed_total,
                "workshop_reopened_total": cs.workshop_reopened_total,
                "workshop_stopped_zero_total": cs.workshop_stopped_zero_total,
                "workshop_mothballed_by_good": dict(sorted(cs.workshop_mothballed_by_good.items())),
                "workshop_reopened_by_good": dict(sorted(cs.workshop_reopened_by_good.items())),
                "ping_pong_events": cs.ping_pong_events,
                "construction_cash_cost_raw": cs.construction_cash_cost_raw,
                "housing_wallet_gate_skips": cs.housing_wallet_gate_skips,
                "workshop_wallet_gate_skips": cs.workshop_wallet_gate_skips,
            }
            for cid, cs in sorted(tel.by_city.items())
        },
    }


def _serialize_events(engine: CityExpansionEngine) -> list[dict[str, Any]]:
    return [
        {
            "day_index": ev.day_index,
            "city_id": ev.city_id,
            "kind": ev.kind,
            "target_id": ev.target_id,
            "good_id": ev.good_id,
            "tier": ev.tier,
            "zone_ring": ev.zone_ring,
            "cash_cost_raw": ev.cash_cost_raw,
            "is_ping_pong": ev.is_ping_pong,
            "capacity_ratio": _bf(ev.capacity_ratio) if ev.capacity_ratio is not None else None,
        }
        for ev in engine.events
    ]


def _make_intel(
    *,
    city_id: str,
    observed_tick: int,
    price_model: FiveBandPriceModel,
    stocks_raw: dict[str, int],
    daily_cons: dict[str, Fraction],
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
        true_daily_consumption=DailyConsumptionSnapshot.from_mapping(daily_cons),
        local_daily_production=None,
        total_population=None,
        active_workshop_counts_by_good=None,
        is_unknown_fallback=False,
    )


def _serialize_intel_spec(it: CityMarketIntel) -> dict[str, Any]:
    return {
        "city_id": it.city_id,
        "qty_scale": it.qty_scale,
        "money_scale": it.money_scale,
        "trade_tax_rate": _bf(it.trade_tax_rate),
        "observed_tick": it.observed_tick,
        "specialty_goods": sorted(it.specialty_goods),
        "stocks_by_good": {g: q.raw for g, q in sorted(it.stocks_by_good.items())},
        "daily_consumption": {
            g: _bf(it.consumption_of(g)) for g in sorted(it.stocks_by_good.keys())
        },
        "true_daily_consumption": {
            g: _bf(it.true_consumption_of(g)) for g in sorted(it.stocks_by_good.keys())
        },
    }


class _DynamicScriptedIntelProvider(MarketIntelProvider):
    """依天數提供外部快照映射的確定性情報提供者。"""

    def __init__(self, schedule_by_day: dict[int, dict[str, CityMarketIntel]]) -> None:
        self._schedule = schedule_by_day
        self._current_day = 1

    def set_day(self, day: int) -> None:
        self._current_day = day

    def get_city_intel(
        self,
        world: Any,
        city_id: str,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> CityMarketIntel:
        return self.get_all_city_intel(
            world, observer_port_id=observer_port_id, current_tick=current_tick
        )[city_id]

    def get_all_city_intel(
        self,
        world: Any,
        *,
        observer_port_id: str,
        current_tick: int,
    ) -> dict[str, CityMarketIntel]:
        del world, observer_port_id, current_tick
        best_day = max(d for d in self._schedule if d <= self._current_day)
        return dict(self._schedule[best_day])


class _StepWorldStub:
    def __init__(self, city: SingleCitySimulation, ticks_per_day: int = DEFAULT_TICKS_PER_DAY) -> None:
        self._city = city
        self.current_tick = 0
        self.config = type("_Cfg", (), {"ticks_per_day": ticks_per_day})()

    def list_city_ids(self) -> list[str]:
        return [self._city.city_id]

    def get_city(self, city_id: str) -> SingleCitySimulation:
        assert city_id == self._city.city_id
        return self._city


def _base_ce_cfg(
    *,
    land_rent_enabled: bool = False,
    workshop_land_rent_by_tier: dict[int, Fraction] | None = None,
    city_wallet_gate_enabled: bool = False,
    city_wallet_safety_reserve: Fraction = Fraction(0, 1),
    housing_construction_cash_cost_ratio_of_materials: Fraction | None = None,
    housing_max_new_per_review: int = 1,
    housing_min_actual_occupancy_ratio: Fraction = Fraction(75, 100),
    startup_zero_to_one_warmup_days: int = 0,
    workshop_post_start_grace_days: int = 28,
    workshop_severe_post_start_grace_days: int = 14,
    workshop_mothball_cooldown_days: int = 21,
    workshop_reopen_cooldown_days: int = 28,
    workshop_t1_emergency_reopen_cooldown_days: int = 7,
    loss_window_days: int = 14,
    loss_days_trigger: int = 10,
    severe_loss_days_trigger: int = 10,
    ping_pong_window_days: int = 60,
    min_external_consumer_ports: int = 1,
    min_external_producer_ports: int = 1,
) -> CityExpansionConfig:
    return CityExpansionConfig(
        enabled=True,
        decision_interval_days=7,
        city_wallet_gate_enabled=city_wallet_gate_enabled,
        city_wallet_safety_reserve=city_wallet_safety_reserve,
        housing_standard_beds=40,
        housing_zone_scores={"inner_core": 100, "city_outer": 60, "suburb": 40},
        housing_zone_vacant_ratios={"inner_core": Fraction(1, 1), "city_outer": Fraction(2, 1)},
        housing_occupancy_trigger_ratio=Fraction(85, 100),
        housing_min_actual_occupancy_ratio=housing_min_actual_occupancy_ratio,
        housing_lookahead_days=7,
        housing_max_new_per_review=housing_max_new_per_review,
        city_safety_reserve_days=Fraction(5, 1),
        player_safety_reserve_days=Fraction(0, 1),
        buy_order_price_multiplier=Fraction(115, 100),
        buy_order_market_premium_multiplier=Fraction(15, 100),
        housing_buy_order_priority_rank=0,
        workshop_buy_order_priority_rank=1,
        housing_build_days=10,
        workshop_build_days=14,
        construction_cash_cost_ratio_of_materials=Fraction(2, 1),
        housing_construction_cash_cost_ratio_of_materials=housing_construction_cash_cost_ratio_of_materials,
        housing_build_materials={"timber": Fraction(8, 1), "bricks": Fraction(6, 1)},
        workshop_build_materials_by_tier={
            1: {"timber": Fraction(12, 1), "bricks": Fraction(8, 1)},
            2: {"timber": Fraction(14, 1), "bricks": Fraction(10, 1), "tools": Fraction(4, 1)},
            3: {"timber": Fraction(16, 1), "bricks": Fraction(12, 1), "tools": Fraction(6, 1)},
        },
        workshop_capacity_band_step=Fraction(1, 5),
        workshop_expansion_cooldown_days=28,
        workshop_hot_expansion_cooldown_days=14,
        existing_workshop_min_occupancy_ratio=Fraction(80, 100),
        signal_window_days=14,
        high_price_ratio_of_base=Fraction(105, 100),
        hot_shortage_price_ratio_of_base=Fraction(115, 100),
        local_shortage_band_day_ratio=Fraction(50, 100),
        local_tight_stock_days=Fraction(15, 1),
        export_local_max_stock_days=Fraction(22, 1),
        startup_zero_to_one_warmup_days=startup_zero_to_one_warmup_days,
        intel_max_age_days=30,
        external_shortage_port_ratio=Fraction(25, 100),
        external_producer_glut_port_ratio=Fraction(50, 100),
        external_priority_bonus_weight=Fraction(15, 100),
        min_expansion_margin_ratio=Fraction(15, 100),
        upgrade_base_lookahead_days=30,
        upgrade_base_min_people=2,
        workshop_post_start_grace_days=workshop_post_start_grace_days,
        workshop_severe_post_start_grace_days=workshop_severe_post_start_grace_days,
        workshop_mothball_cooldown_days=workshop_mothball_cooldown_days,
        loss_window_days=loss_window_days,
        loss_days_trigger=loss_days_trigger,
        severe_loss_margin_threshold=Fraction(-30, 100),
        severe_loss_days_trigger=severe_loss_days_trigger,
        mothball_extreme_glut_stock_days=Fraction(90, 1),
        workshop_reopen_cooldown_days=workshop_reopen_cooldown_days,
        workshop_t1_emergency_reopen_cooldown_days=workshop_t1_emergency_reopen_cooldown_days,
        reopen_min_input_buffer_days=Fraction(2, 1),
        reopen_local_max_stock_days=Fraction(15, 1),
        reopen_export_max_stock_days=Fraction(22, 1),
        ping_pong_window_days=ping_pong_window_days,
        min_external_consumer_ports=min_external_consumer_ports,
        min_external_producer_ports=min_external_producer_ports,
        land_rent_enabled=land_rent_enabled,
        workshop_land_rent_by_tier=workshop_land_rent_by_tier or {},
    )


def _sim_cfg(
    *,
    per_capita: dict[str, Fraction],
    land_rent_enabled: bool = False,
    housing_land_rent: dict[str, Fraction] | None = None,
    workshop_land_rent: dict[int, Fraction] | None = None,
    poor_rent: Fraction = Fraction(1, 2),
) -> CitySimulationConfig:
    return CitySimulationConfig(
        money_scale=MONEY_SCALE,
        qty_scale=QTY_SCALE,
        trade_tax_rate=Fraction(2, 100),
        inactive_city_workshop_weight=Fraction(25, 100),
        local_production_reference_weight=Fraction(50, 100),
        inactive_city_workshop_production_weight=Fraction(25, 100),
        active_city_workshop_min_reference_ratio=Fraction(50, 100),
        per_capita_consumption={cls: dict(per_capita) for cls in ResidentClass},
        necessity_shortage_penalties={
            cls: ({"rice": Fraction(15, 1)} if "rice" in per_capita else {})
            for cls in ResidentClass
        },
        consumer_good_bonuses={},
        wages_by_class={
            ResidentClass.POOR: Fraction(1, 1),
            ResidentClass.MIDDLE: Fraction(2, 1),
            ResidentClass.ELITE: Fraction(4, 1),
        },
        rents_by_class={
            ResidentClass.POOR: poor_rent,
            ResidentClass.MIDDLE: poor_rent * 2,
            ResidentClass.ELITE: poor_rent * 4,
            ResidentClass.RICH: poor_rent * 8,
        },
        satisfaction_config=SatisfactionConfig(
            sat_max=Fraction(100, 1),
            base_cap=Fraction(100, 1),
            migration_threshold=Fraction(60, 1),
            rise_step=Fraction(2, 1),
            fall_step=Fraction(2, 1),
            shortage_min_speed_ratio=Fraction(1, 4),
        ),
        population_flow_config=PopulationFlowConfig(
            sat_max=Fraction(100, 1),
            migration_threshold=Fraction(60, 1),
            leave_threshold=Fraction(30, 1),
            rich_demote_threshold=Fraction(20, 1),
            daily_upgrade_rate_cap=Fraction(5, 100),
            daily_unemployed_demote_ratio=Fraction(1, 10),
            migration_speed_per_point=Fraction(1, 2),
            unemployed_poor_migration_threshold=20,
            leave_speed_per_point=Fraction(1, 2),
            rich_demote_speed_per_point=Fraction(1, 2),
            poor_floor_vacancy_ratio=Fraction(2, 10),
            mothballed_poor_floor_weight=Fraction(0, 1),
        ),
        city_trade_tax_share=Fraction(1, 1) if land_rent_enabled else Fraction(0, 1),
        land_rent_enabled=land_rent_enabled,
        housing_land_rent_by_zone=housing_land_rent or {},
        workshop_land_rent_by_tier=workshop_land_rent or {},
        housing_zone_scores={"inner_core": 100, "city_outer": 60, "suburb": 40},
        housing_standard_beds=40,
    )


def _setup_single_city(
    *,
    city_id: str,
    goods_profiles: dict[str, GoodPriceProfile],
    tracked_goods: tuple[str, ...],
    specialty_goods: tuple[str, ...],
    sim_cfg: CitySimulationConfig,
    ce_cfg: CityExpansionConfig,
    pops: dict[ResidentClass, int],
    sats: dict[ResidentClass, Fraction],
    housing_specs: list[tuple[str, int, int]],
    workshop_specs: list[dict[str, Any]],
    initial_stocks_whole: dict[str, int],
    lord_cash_whole: int,
    four_account: bool = True,
    quota_caps: tuple[int, int, int, int, int] = (200, 200, 80, 0, 0),
) -> tuple[Ledger, WarehouseRegistry, SingleCitySimulation]:
    led = Ledger(money_scale=MONEY_SCALE)
    city_acct = AccountId(AccountType.CITY, city_id)
    gov_acct = AccountId(AccountType.GOV, "ming")
    lord_acct = AccountId(AccountType.CITY_LORD, city_id) if four_account else city_acct
    tr_acct = AccountId(AccountType.CITY_TREASURY, city_id) if four_account else city_acct

    led.register_account(gov_acct, Money.from_whole(0, MONEY_SCALE))
    if four_account:
        led.register_account(city_acct, Money.from_whole(0, MONEY_SCALE))
        led.register_account(lord_acct, Money.from_whole(lord_cash_whole, MONEY_SCALE))
        led.register_account(tr_acct, Money.from_whole(0, MONEY_SCALE))
    else:
        led.register_account(city_acct, Money.from_whole(lord_cash_whole, MONEY_SCALE))

    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_id = WarehouseId(WarehouseOwnerType.CITY, city_id, city_id)
    city_wh = wh_reg.create_warehouse(wh_id)
    for gid in tracked_goods:
        q_w = initial_stocks_whole.get(gid, 0)
        if q_w > 0:
            city_wh.initialize_cold_start(
                gid,
                Quantity.from_whole(q_w, QTY_SCALE),
                Money.from_fraction(
                    goods_profiles[gid].base_price,
                    MONEY_SCALE,
                    rounding=MoneyRounding.CITY_PAYS,
                ),
            )

    pm = FiveBandPriceModel(profiles=goods_profiles)
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=quota_caps[0],
        city_outer_bed_capacity=quota_caps[1],
        initial_inner_used_beds=quota_caps[2],
        initial_outer_used_beds=quota_caps[3],
        initial_suburb_used_beds=quota_caps[4],
    )
    cr = ConstructionRulesConfig(
        city_safety_reserve_days=ce_cfg.city_safety_reserve_days,
        buy_order_price_multiplier=ce_cfg.buy_order_price_multiplier,
        player_safety_reserve_days=ce_cfg.player_safety_reserve_days,
        city_wallet_gate_enabled=ce_cfg.city_wallet_gate_enabled,
        city_wallet_safety_reserve=ce_cfg.city_wallet_safety_reserve,
        housing_buy_order_priority_rank=ce_cfg.housing_buy_order_priority_rank,
        workshop_buy_order_priority_rank=ce_cfg.workshop_buy_order_priority_rank,
        buy_order_market_premium_multiplier=ce_cfg.buy_order_market_premium_multiplier,
    )
    hbs = [
        HousingBuildingSpec(
            building_id=bid, owner_account=lord_acct, beds=beds, location_score=loc
        )
        for bid, beds, loc in housing_specs
    ]
    ws_objs = [
        WorkshopState(
            workshop_id=ws["workshop_id"],
            owner_account=lord_acct,
            warehouse_id=wh_id,
            worker_class=ResidentClass(ws["worker_class"]),
            active_workers=ws["active_workers"],
            max_workers=ws["max_workers"],
            is_mothballed=ws.get("is_mothballed", False),
            output_good_id=ws["output_good_id"],
            full_output_qty=Quantity._from_trusted_raw(ws["full_output_qty_raw"], QTY_SCALE),
            full_input_demands=tuple(
                (ig, Quantity._from_trusted_raw(iq, QTY_SCALE))
                for ig, iq in ws.get("full_input_demands", [])
            ),
            completed_day=ws.get("completed_day", 0),
            last_mothballed_day=ws.get("last_mothballed_day"),
            last_reopened_day=ws.get("last_reopened_day"),
            capacity_ratio=ws.get("capacity_ratio", Fraction(1, 1)),
            last_throttled_day=ws.get("last_throttled_day"),
            recipe_id=ws.get("recipe_id", ws["output_good_id"]),
            tier=ws.get("tier", 1),
        )
        for ws in workshop_specs
    ]
    sim = SingleCitySimulation(
        city_id=city_id,
        config=sim_cfg,
        price_model=pm,
        tracked_goods=tracked_goods,
        specialty_goods=frozenset(specialty_goods),
        initial_populations=pops,
        initial_satisfactions=sats,
        housing_buildings=tuple(hbs),
        workshops=tuple(ws_objs),
        ledger=led,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        housing_zone_quota=quota,
        construction_rules=cr,
        city_lord_account=lord_acct,
        municipal_treasury_account=tr_acct,
    )
    return led, wh_reg, sim


def _serialize_city_setup(
    *,
    city_id: str,
    sim: SingleCitySimulation,
    goods_profiles: dict[str, GoodPriceProfile],
    tracked_goods: tuple[str, ...],
    initial_stocks_whole: dict[str, int],
    lord_cash_whole: int,
    four_account: bool,
    quota_caps: tuple[int, int, int, int, int],
    housing_specs: list[tuple[str, int, int]],
    workshop_specs: list[dict[str, Any]],
) -> dict[str, Any]:
    cr_rules = sim.construction_rules
    assert cr_rules is not None
    return {
        "city_id": city_id,
        "tracked_goods": list(tracked_goods),
        "specialty_goods": sorted(sim.market.specialty_goods),
        "profiles": _serialize_profiles(cast(FiveBandPriceModel, sim.price_model), tracked_goods),
        "sim_config": _serialize_config(sim),
        "construction_rules": _serialize_construction_rules(cr_rules),
        "quota_caps": list(quota_caps),
        "populations": {cls.value: cnt for cls, cnt in sim.populations.items()},
        "satisfactions": {cls.value: _bf(val) for cls, val in sim.satisfactions.items()},
        "housing_buildings": [
            {"building_id": bid, "beds": beds, "location_score": loc}
            for bid, beds, loc in housing_specs
        ],
        "workshops": [
            {
                "workshop_id": ws["workshop_id"],
                "worker_class": ws["worker_class"],
                "active_workers": ws["active_workers"],
                "max_workers": ws["max_workers"],
                "is_mothballed": ws.get("is_mothballed", False),
                "output_good_id": ws["output_good_id"],
                "full_output_qty_raw": ws["full_output_qty_raw"],
                "full_input_demands": ws.get("full_input_demands", []),
                "completed_day": ws.get("completed_day", 0),
                "last_mothballed_day": ws.get("last_mothballed_day"),
                "last_reopened_day": ws.get("last_reopened_day"),
                "capacity_ratio": _bf(ws.get("capacity_ratio", Fraction(1, 1))),
                "last_throttled_day": ws.get("last_throttled_day"),
                "recipe_id": ws.get("recipe_id", ws["output_good_id"]),
                "tier": ws.get("tier", 1),
            }
            for ws in workshop_specs
        ],
        "initial_stocks": {
            gid: Quantity.from_whole(initial_stocks_whole[gid], QTY_SCALE).raw
            for gid in sorted(initial_stocks_whole)
            if initial_stocks_whole[gid] > 0
        },
        "initial_stock_unit_prices": {
            gid: _bf(goods_profiles[gid].base_price)
            for gid in sorted(initial_stocks_whole)
            if initial_stocks_whole[gid] > 0
        },
        "lord_cash_raw": Money.from_whole(lord_cash_whole, MONEY_SCALE).raw,
        "four_account": four_account,
    }


def _run_case_step9_days(
    *,
    sim: SingleCitySimulation,
    engine: CityExpansionEngine,
    provider: _DynamicScriptedIntelProvider,
    days: int,
    injected_phase: int = 0,
    acct_engine: AccountingEngine | None = None,
    led: Ledger | None = None,
    wh_reg: WarehouseRegistry | None = None,
    fleet_reg: FleetRegistry | None = None,
) -> dict[str, Any]:
    engine._phases_initialized = True
    engine._city_phases[sim.city_id] = injected_phase
    engine._get_city_stats(sim.city_id).review_phase_day = injected_phase
    world_stub = _StepWorldStub(sim)

    initial_goods = (
        _total_goods_by_good([wh_reg.get_warehouse(wid) for wid in wh_reg.list_warehouse_ids()], list(fleet_reg.list_fleets()))
        if wh_reg is not None and fleet_reg is not None
        else {}
    )
    cumulative_consumed: dict[str, int] = {}
    daily_snapshots: list[dict[str, Any]] = []

    for day in range(1, days + 1):
        provider.set_day(day)
        world_stub.current_tick = day * DEFAULT_TICKS_PER_DAY
        pre = sim.advance_day_steps_1_to_8()
        engine.on_daily_settlement_step9(
            cast(Any, world_stub),
            day_index=day,
            pre_step9_by_city={sim.city_id: pre},
        )
        rep = sim.finalize_day_step_10(pre)
        for rec in rep.settlement.inventory_conservation:
            gid = rec.good_id
            delta = rec.new_output.raw - rec.resident_used.raw - rec.workshop_inputs.raw - rec.construction_used.raw
            cumulative_consumed[gid] = cumulative_consumed.get(gid, 0) + delta
        for gid, c_raw in sim.consume_pending_construction_consumed().items():
            cumulative_consumed[gid] = cumulative_consumed.get(gid, 0) - c_raw
        if acct_engine is not None:
            acct_engine.record_city_daily_settlement(
                city_id=sim.city_id,
                city_account=sim.city_account,
                settlement=rep.settlement,
                locked_market_prices=rep.locked_prices,
            )
        if day in (1, 7, 14, 21, 28, days):
            daily_snapshots.append({
                "day": day,
                "total_pop": sim.total_population,
                "total_beds": sim.total_beds,
                "housing_count": len(sim.housing_buildings),
                "workshop_count": len(sim.workshops),
                "workshops_ratios": {
                    ws.workshop_id: _bf(ws.effective_capacity_ratio)
                    for ws in sim.workshops
                },
            })

    out: dict[str, Any] = {
        "final_day_snapshots": daily_snapshots,
        "telemetry": _serialize_telemetry(engine),
        "events": _serialize_events(engine),
        "skip_reasons": engine.workshop_expansion_skip_reasons_snapshot(),
        "final_populations": {cls.value: cnt for cls, cnt in sim.populations.items()},
        "final_total_beds": sim.total_beds,
        "final_workshops": [
            {
                "workshop_id": ws.workshop_id,
                "output_good_id": ws.output_good_id,
                "active_workers": ws.active_workers,
                "max_workers": ws.max_workers,
                "effective_max_workers": ws.effective_max_workers,
                "is_mothballed": ws.is_mothballed,
                "capacity_ratio": _bf(ws.effective_capacity_ratio),
            }
            for ws in sim.workshops
        ],
    }
    if led is not None:
        out["balances"] = {
            "city": led.balance_of(sim.city_account).raw,
            "city_lord": led.balance_of(sim.city_lord_account).raw,
            "city_treasury": led.balance_of(sim.municipal_treasury_account).raw,
            "gov": led.balance_of(sim.gov_account).raw,
            "mars_pool": led.balance_of(MARS_POOL_ACCOUNT).raw,
        }
        out["money_conservation_diff_raw"] = led.verify_conservation().imbalance.raw
    if wh_reg is not None and fleet_reg is not None:
        final_goods = _total_goods_by_good([wh_reg.get_warehouse(wid) for wid in wh_reg.list_warehouse_ids()], list(fleet_reg.list_fleets()))
        max_goods_diff = max(
            abs((final_goods.get(gid, 0) - initial_goods.get(gid, 0)) - cumulative_consumed.get(gid, 0))
            for gid in set(final_goods) | set(initial_goods) | set(cumulative_consumed)
        )
        out["goods_conservation_max_diff_raw"] = max_goods_diff
    if acct_engine is not None and led is not None and wh_reg is not None and fleet_reg is not None:
        out["city_lord_workshop_pnl"] = _serialize_bucket_exact(
            acct_engine._city_lord_workshop_buckets.get(sim.city_lord_account, PnLBucket())
        )
        out["city_lord_housing_pnl"] = _serialize_bucket_exact(
            acct_engine._city_lord_housing_buckets.get(sim.city_lord_account, PnLBucket())
        )
        reconcile_rec = _export_exact_summary_min(
            acct_engine, led, sim, [wh_reg.get_warehouse(wid) for wid in wh_reg.list_warehouse_ids()], fleet_reg
        )
        out["reconcile"] = reconcile_rec
        assert out["money_conservation_diff_raw"] == 0, out
        assert out["goods_conservation_max_diff_raw"] == 0, out
        assert reconcile_rec["accounting_cash_reconcile_max_diff_raw"] == 0, reconcile_rec
        assert reconcile_rec["city_lord_division_reconcile_max_diff_raw"] == 0, reconcile_rec
    return out


# ================================================================ 7 大場景建構

def _case_phase_injection() -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR, validate=True)
    city_ids = [c.city_id for c in bundle.world_map.cities]
    ce_cfg = bundle.rules.city_expansion.to_city_expansion_config()
    eng = CityExpansionEngine(
        config=ce_cfg,
        base_prices={g.good_id: g.base_price for g in bundle.goods},
        recipes_by_output={},
        good_tiers={g.good_id: g.tier for g in bundle.goods},
        stagger_seed=bundle.rules.trader_initial_stagger_seed,
    )
    phases = eng.initialize_phases(city_ids)
    return {
        "ce_config": _serialize_ce_config(ce_cfg),
        "city_ids": sorted(city_ids),
        "stagger_seed": bundle.rules.trader_initial_stagger_seed,
        "injected_phases": phases,
    }


def _case_l4d_g2_land_rent_boundary() -> dict[str, Any]:
    profiles = {
        "rice": _profile(10),
        "timber": _profile(12),
        "bricks": _profile(14),
        "tools": _profile(40),
    }
    tracked = ("rice", "timber", "bricks", "tools")
    base_prices = {g: p.base_price for g, p in profiles.items()}
    ws_specs = [{
        "workshop_id": "ws_timber_1",
        "worker_class": ResidentClass.POOR.value,
        "active_workers": 20,
        "max_workers": 20,
        "output_good_id": "timber",
        "full_output_qty_raw": 10 * QTY_SCALE,
        "tier": 1,
    }]
    ce_off = _base_ce_cfg(land_rent_enabled=False, workshop_land_rent_by_tier={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)})
    ce_on = _base_ce_cfg(land_rent_enabled=True, workshop_land_rent_by_tier={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)})
    sim_cfg = _sim_cfg(
        per_capita={"rice": Fraction(1, 2)},
        land_rent_enabled=True,
        housing_land_rent={"inner_core": Fraction(7, 2), "city_outer": Fraction(3, 2), "suburb": Fraction(1)},
        workshop_land_rent={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)},
    )
    _, _, sim = _setup_single_city(
        city_id="g2_port",
        goods_profiles=profiles,
        tracked_goods=tracked,
        specialty_goods=("timber",),
        sim_cfg=sim_cfg,
        ce_cfg=ce_on,
        pops={ResidentClass.POOR: 40, ResidentClass.MIDDLE: 0, ResidentClass.ELITE: 0, ResidentClass.RICH: 0},
        sats={cls: Fraction(70) for cls in ResidentClass},
        housing_specs=[("h1", 80, 100)],
        workshop_specs=ws_specs,
        initial_stocks_whole={"rice": 200, "timber": 100, "bricks": 100, "tools": 100},
        lord_cash_whole=50_000,
    )
    eng_off = CityExpansionEngine(
        config=ce_off, base_prices=base_prices, recipes_by_output={}, good_tiers={g: 1 for g in tracked}, stagger_seed=42
    )
    eng_on = CityExpansionEngine(
        config=ce_on, base_prices=base_prices, recipes_by_output={}, good_tiers={g: 1 for g in tracked}, stagger_seed=42
    )
    # 邊界賣價：工資=20，含 15% 毛利需 23.0 -> 設為 2.40 元/件（總營收 24 > 23，但扣 8 元地租後成本=28，24 < 28*1.15=32.2）
    marginal_px = Fraction(240, 100)
    profitable_px = Fraction(330, 100)
    return {
        "ce_config_off": _serialize_ce_config(ce_off),
        "ce_config_on": _serialize_ce_config(ce_on),
        "city_setup": _serialize_city_setup(
            city_id="g2_port",
            sim=sim,
            goods_profiles=profiles,
            tracked_goods=tracked,
            initial_stocks_whole={"rice": 200, "timber": 100, "bricks": 100, "tools": 100},
            lord_cash_whole=50_000,
            four_account=True,
            quota_caps=(200, 200, 80, 0, 0),
            housing_specs=[("h1", 80, 100)],
            workshop_specs=ws_specs,
        ),
        "base_prices": {g: _bf(v) for g, v in sorted(base_prices.items())},
        "marginal_price": _bf(marginal_px),
        "profitable_price": _bf(profitable_px),
        "expected": {
            "off_marginal": eng_off._passes_conservative_margin(
                city=sim,
                worker_class=ResidentClass.POOR,
                max_workers=20,
                full_output_qty=Quantity.from_whole(10, QTY_SCALE),
                full_input_demands=(),
                expected_sell_price=marginal_px,
                tier=1,
            ),
            "on_marginal": eng_on._passes_conservative_margin(
                city=sim,
                worker_class=ResidentClass.POOR,
                max_workers=20,
                full_output_qty=Quantity.from_whole(10, QTY_SCALE),
                full_input_demands=(),
                expected_sell_price=marginal_px,
                tier=1,
            ),
            "on_profitable": eng_on._passes_conservative_margin(
                city=sim,
                worker_class=ResidentClass.POOR,
                max_workers=20,
                full_output_qty=Quantity.from_whole(10, QTY_SCALE),
                full_input_demands=(),
                expected_sell_price=profitable_px,
                tier=1,
            ),
        },
    }


def _case_dual_track_step_down() -> dict[str, Any]:
    profiles = {
        "rice": _profile(10),
        "timber": _profile(12),
        "bricks": _profile(14),
        "ore": _profile(100),
        "iron_ware": _profile(20),  # 故意設低基準價使 T2 鐵器嚴重倒掛
        "tools": _profile(40),
    }
    tracked = tuple(profiles.keys())
    base_prices = {g: p.base_price for g, p in profiles.items()}
    ws_specs = [
        {
            "workshop_id": "ws_timber_glut",
            "worker_class": ResidentClass.POOR.value,
            "active_workers": 20,
            "max_workers": 20,
            "output_good_id": "timber",
            "full_output_qty_raw": 1 * QTY_SCALE,  # 低產出 -> 日營收遠低於工資＋地租，形成溫和虧損
            "tier": 1,
        },
        {
            "workshop_id": "ws_iron_severe",
            "worker_class": ResidentClass.MIDDLE.value,
            "active_workers": 10,
            "max_workers": 10,
            "output_good_id": "iron_ware",
            "full_output_qty_raw": 2 * QTY_SCALE,
            "full_input_demands": [["ore", 2 * QTY_SCALE]],  # 原料成本 200 + 工資 20 = 220 vs 產值 40 -> 嚴重失血
            "tier": 2,
        },
    ]
    ce_cfg = _base_ce_cfg(
        land_rent_enabled=True,
        workshop_land_rent_by_tier={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)},
        workshop_post_start_grace_days=10,
        workshop_severe_post_start_grace_days=5,
        workshop_mothball_cooldown_days=7,
        loss_window_days=14,
        loss_days_trigger=4,
        severe_loss_days_trigger=5,
    )
    sim_cfg = _sim_cfg(
        per_capita={"rice": Fraction(1, 2)},
        land_rent_enabled=True,
        housing_land_rent={"inner_core": Fraction(1), "city_outer": Fraction(1), "suburb": Fraction(1)},
        workshop_land_rent={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)},
    )
    init_stocks = {"rice": 5000, "timber": 5000, "bricks": 500, "ore": 500, "iron_ware": 500, "tools": 200}
    led, wh_reg, sim = _setup_single_city(
        city_id="glut_port",
        goods_profiles=profiles,
        tracked_goods=tracked,
        specialty_goods=("timber", "iron_ware"),
        sim_cfg=sim_cfg,
        ce_cfg=ce_cfg,
        pops={ResidentClass.POOR: 60, ResidentClass.MIDDLE: 20, ResidentClass.ELITE: 0, ResidentClass.RICH: 0},
        sats={cls: Fraction(70) for cls in ResidentClass},
        housing_specs=[("h1", 120, 100)],
        workshop_specs=ws_specs,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=50_000,
    )
    pm_ext = FiveBandPriceModel(profiles=profiles)
    # Day 1–14: 外港也呈現過剩（TRUE_GLUT），促使第 15 天觸發 T1 降檔 1 -> 4/5，並早在第 8 天觸發 T2 直落 0%
    ext_glut = {
        "ext_a": _make_intel(
            city_id="ext_a",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: 1000 * QTY_SCALE for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties={"timber", "iron_ware"},
        ),
    }
    # Day 18 起轉為外港缺貨（SHIPPING_BOTTLENECK），驗證第 22 天週檢不再繼續降檔 timber！
    ext_shortage = {
        "ext_a": _make_intel(
            city_id="ext_a",
            observed_tick=21 * DEFAULT_TICKS_PER_DAY,
            price_model=pm_ext,
            stocks_raw={g: 5 * QTY_SCALE for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(),
        ),
    }
    sched = {1: ext_glut, 18: ext_shortage}
    provider = _DynamicScriptedIntelProvider(sched)
    good_tiers = {"rice": 1, "timber": 1, "bricks": 1, "ore": 1, "iron_ware": 2, "tools": 2}
    eng = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers=good_tiers,
        stagger_seed=42,
        intel_provider=provider,
    )
    city_setup_out = _serialize_city_setup(
        city_id="glut_port",
        sim=sim,
        goods_profiles=profiles,
        tracked_goods=tracked,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=50_000,
        four_account=True,
        quota_caps=(200, 200, 120, 0, 0),
        housing_specs=[("h1", 120, 100)],
        workshop_specs=ws_specs,
    )
    res = _run_case_step9_days(
        sim=sim,
        engine=eng,
        provider=provider,
        days=22,
        injected_phase=0,  # 週檢日為 Day 1, 8, 15, 22
        led=led,
        wh_reg=wh_reg,
        fleet_reg=FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE),
    )
    return {
        "ce_config": _serialize_ce_config(ce_cfg),
        "city_setup": city_setup_out,
        "base_prices": {g: _bf(v) for g, v in sorted(base_prices.items())},
        "good_tiers": good_tiers,
        "recipes_by_output": {},
        "intel_schedule": {
            str(d): {cid: _serialize_intel_spec(it) for cid, it in sorted(m.items())}
            for d, m in sorted(sched.items())
        },
        "days": 22,
        "injected_phase": 0,
        "expected": res,
    }


def _case_step_up_cooldown_and_ping_pong() -> dict[str, Any]:
    profiles = {
        "rice": _profile(10),
        "timber": _profile(20),
        "bricks": _profile(20),
        "ore": _profile(10),
        "iron_ware": _profile(50),
        "tools": _profile(40),
    }
    tracked = tuple(profiles.keys())
    base_prices = {g: p.base_price for g, p in profiles.items()}
    ws_specs = [
        {
            "workshop_id": "ws_timber_0",
            "worker_class": ResidentClass.POOR.value,
            "active_workers": 0,
            "max_workers": 20,
            "is_mothballed": True,
            "output_good_id": "timber",
            "full_output_qty_raw": 12 * QTY_SCALE,
            "last_mothballed_day": 0,
            "capacity_ratio": Fraction(0, 1),
            "tier": 1,
        },
        {
            "workshop_id": "ws_iron_0",
            "worker_class": ResidentClass.MIDDLE.value,
            "active_workers": 0,
            "max_workers": 10,
            "is_mothballed": True,
            "output_good_id": "iron_ware",
            "full_output_qty_raw": 5 * QTY_SCALE,
            "full_input_demands": [["ore", 2 * QTY_SCALE]],
            "last_mothballed_day": 0,
            "capacity_ratio": Fraction(0, 1),
            "tier": 2,
        },
        {
            "workshop_id": "ws_bricks_60",
            "worker_class": ResidentClass.POOR.value,
            "active_workers": 12,
            "max_workers": 20,
            "is_mothballed": False,
            "output_good_id": "bricks",
            "full_output_qty_raw": 10 * QTY_SCALE,
            "last_throttled_day": 0,
            "capacity_ratio": Fraction(3, 5),
            "tier": 1,
        },
    ]
    ce_cfg = _base_ce_cfg(
        land_rent_enabled=True,
        workshop_land_rent_by_tier={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)},
        workshop_reopen_cooldown_days=21,
        workshop_t1_emergency_reopen_cooldown_days=7,
        workshop_mothball_cooldown_days=7,
        workshop_post_start_grace_days=0,
        loss_window_days=14,
        loss_days_trigger=14,
        ping_pong_window_days=60,
    )
    # 提高每日消耗使 timber 與 bricks 一開始缺貨亮 BAND_0_CRITICAL（stock/cons < 3 天）
    sim_cfg = _sim_cfg(
        per_capita={"rice": Fraction(1, 2), "timber": Fraction(2), "bricks": Fraction(2), "iron_ware": Fraction(1)},
        land_rent_enabled=True,
        housing_land_rent={"inner_core": Fraction(1), "city_outer": Fraction(1), "suburb": Fraction(1)},
        workshop_land_rent={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)},
    )
    init_stocks = {"rice": 5000, "timber": 5, "bricks": 5, "ore": 200, "iron_ware": 5, "tools": 200}
    led, wh_reg, sim = _setup_single_city(
        city_id="reopen_port",
        goods_profiles=profiles,
        tracked_goods=tracked,
        specialty_goods=("timber", "bricks", "iron_ware"),
        sim_cfg=sim_cfg,
        ce_cfg=ce_cfg,
        pops={ResidentClass.POOR: 60, ResidentClass.MIDDLE: 20, ResidentClass.ELITE: 0, ResidentClass.RICH: 0},
        sats={cls: Fraction(70) for cls in ResidentClass},
        housing_specs=[("h1", 100, 100)],
        workshop_specs=ws_specs,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=50_000,
    )
    pm_ext = FiveBandPriceModel(profiles=profiles)
    sched = {
        1: {
            "ext_a": _make_intel(
                city_id="ext_a",
                observed_tick=1,
                price_model=pm_ext,
                stocks_raw={g: 10 * QTY_SCALE for g in tracked},
                daily_cons={g: Fraction(10) for g in tracked},
                specialties=set(),
            ),
        },
    }
    provider = _DynamicScriptedIntelProvider(sched)
    good_tiers = {"rice": 1, "timber": 1, "bricks": 1, "ore": 1, "iron_ware": 2, "tools": 2}
    eng = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers=good_tiers,
        stagger_seed=42,
        intel_provider=provider,
    )
    city_setup_out = _serialize_city_setup(
        city_id="reopen_port",
        sim=sim,
        goods_profiles=profiles,
        tracked_goods=tracked,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=50_000,
        four_account=True,
        quota_caps=(200, 200, 100, 0, 0),
        housing_specs=[("h1", 100, 100)],
        workshop_specs=ws_specs,
    )
    # 跑 23 天（週檢 Day 1, 8, 15, 22）：
    # Day 1 冷卻未滿 (1-0<7)；Day 8 T1 timber (0% 紅燈)＋bricks (60% 紅燈)皆 7 天緊急升檔；T2 iron_ware 0% 須等滿 21 天於 Day 22 重啟！
    res = _run_case_step9_days(
        sim=sim,
        engine=eng,
        provider=provider,
        days=23,
        injected_phase=0,
        led=led,
        wh_reg=wh_reg,
        fleet_reg=FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE),
    )
    return {
        "ce_config": _serialize_ce_config(ce_cfg),
        "city_setup": city_setup_out,
        "base_prices": {g: _bf(v) for g, v in sorted(base_prices.items())},
        "good_tiers": good_tiers,
        "recipes_by_output": {},
        "intel_schedule": {
            str(d): {cid: _serialize_intel_spec(it) for cid, it in sorted(m.items())}
            for d, m in sorted(sched.items())
        },
        "days": 23,
        "injected_phase": 0,
        "expected": res,
    }


def _case_housing_five_gates_and_wallet_gate() -> dict[str, Any]:
    profiles = {"rice": _profile(10), "timber": _profile(12), "bricks": _profile(14), "tools": _profile(40)}
    tracked = ("rice", "timber", "bricks", "tools")
    base_prices = {g: p.base_price for g, p in profiles.items()}
    ws_specs = [{
        "workshop_id": "ws_poor_vac",
        "worker_class": ResidentClass.POOR.value,
        "active_workers": 40,
        "max_workers": 120,
        "output_good_id": "timber",
        "full_output_qty_raw": 20 * QTY_SCALE,
        "tier": 1,
    }]
    # P2-A 14.0 住宅現金倍率（標準 8木+6磚 造價 2460，現金成本 2296）＋ 城主 20,000 安全線
    # 初始資金 24,800 -> 第 1 棟耗資 2296 後剩 22,504（足夠過 20,000），第 2 棟（餘額 22,504 < 2,296 + 20,000 = 22,296？設初始資金 24,500 -> 第 1 棟後剩 22,204 < 22,296 擋第 2 棟！）
    ce_cfg = _base_ce_cfg(
        city_wallet_gate_enabled=True,
        city_wallet_safety_reserve=Fraction(20_000, 1),
        housing_construction_cash_cost_ratio_of_materials=Fraction(14, 1),
        housing_max_new_per_review=3,
        housing_min_actual_occupancy_ratio=Fraction(75, 100),
    )
    sim_cfg = _sim_cfg(per_capita={"rice": Fraction(1, 2)})
    init_stocks = {"rice": 5000, "timber": 500, "bricks": 500, "tools": 100}
    led, wh_reg, sim = _setup_single_city(
        city_id="house_port",
        goods_profiles=profiles,
        tracked_goods=tracked,
        specialty_goods=("timber",),
        sim_cfg=sim_cfg,
        ce_cfg=ce_cfg,
        pops={ResidentClass.POOR: 80, ResidentClass.MIDDLE: 0, ResidentClass.ELITE: 0, ResidentClass.RICH: 0},
        sats={cls: Fraction(80) for cls in ResidentClass},
        housing_specs=[("h_core", 80, 100)],
        workshop_specs=ws_specs,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=24_500,
        quota_caps=(80, 120, 80, 0, 0),  # 內城已滿 80/80 -> 第一棟直接落外城 (city_outer)！
    )
    pm_ext = FiveBandPriceModel(profiles=profiles)
    sched = {
        1: {
            "ext_a": _make_intel(
                city_id="ext_a",
                observed_tick=1,
                price_model=pm_ext,
                stocks_raw={g: 100 * QTY_SCALE for g in tracked},
                daily_cons={g: Fraction(10) for g in tracked},
                specialties=set(),
            ),
        },
    }
    provider = _DynamicScriptedIntelProvider(sched)
    eng = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output={},
        good_tiers={g: 1 for g in tracked},
        stagger_seed=42,
        intel_provider=provider,
    )
    city_setup_out = _serialize_city_setup(
        city_id="house_port",
        sim=sim,
        goods_profiles=profiles,
        tracked_goods=tracked,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=24_500,
        four_account=True,
        quota_caps=(80, 120, 80, 0, 0),
        housing_specs=[("h_core", 80, 100)],
        workshop_specs=ws_specs,
    )
    res = _run_case_step9_days(
        sim=sim,
        engine=eng,
        provider=provider,
        days=15,
        injected_phase=0,
        led=led,
        wh_reg=wh_reg,
        fleet_reg=FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE),
    )
    return {
        "ce_config": _serialize_ce_config(ce_cfg),
        "city_setup": city_setup_out,
        "base_prices": {g: _bf(v) for g, v in sorted(base_prices.items())},
        "good_tiers": {g: 1 for g in tracked},
        "recipes_by_output": {},
        "intel_schedule": {
            str(d): {cid: _serialize_intel_spec(it) for cid, it in sorted(m.items())}
            for d, m in sorted(sched.items())
        },
        "days": 15,
        "injected_phase": 0,
        "expected": res,
    }


def _case_b1_workshop_expansion_and_wallet_gate() -> dict[str, Any]:
    profiles = {
        "rice": _profile(10),
        "timber": _profile(12),
        "bricks": _profile(14),
        "tools": _profile(40),
        "silk": _profile(120),
        "tea": _profile(80),
    }
    tracked = tuple(profiles.keys())
    base_prices = {g: p.base_price for g, p in profiles.items()}
    blueprints = {
        "tea": WorkshopRecipeBlueprint(
            output_good_id="tea",
            tier=1,
            worker_class=ResidentClass.POOR,
            max_workers=20,
            full_output_qty=Quantity.from_whole(10, QTY_SCALE),
            full_input_demands=(),
        ),
        "silk": WorkshopRecipeBlueprint(
            output_good_id="silk",
            tier=2,
            worker_class=ResidentClass.MIDDLE,
            max_workers=10,
            full_output_qty=Quantity.from_whole(5, QTY_SCALE),
            full_input_demands=(("timber", Quantity.from_whole(1, QTY_SCALE)),),
        ),
    }
    ws_specs = [{
        "workshop_id": "ws_rice_1",
        "worker_class": ResidentClass.POOR.value,
        "active_workers": 20,
        "max_workers": 20,
        "output_good_id": "rice",
        "full_output_qty_raw": 40 * QTY_SCALE,
        "tier": 1,
    }]
    ce_cfg = _base_ce_cfg(
        city_wallet_gate_enabled=True,
        city_wallet_safety_reserve=Fraction(20_000, 1),
        land_rent_enabled=True,
        workshop_land_rent_by_tier={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)},
        startup_zero_to_one_warmup_days=5,
        min_external_consumer_ports=2,
    )
    sim_cfg = _sim_cfg(
        per_capita={"rice": Fraction(1, 2), "tea": Fraction(1, 4)},
        land_rent_enabled=True,
        housing_land_rent={"inner_core": Fraction(1), "city_outer": Fraction(1), "suburb": Fraction(1)},
        workshop_land_rent={1: Fraction(8), 2: Fraction(12), 3: Fraction(16)},
    )
    # 初始資金 21,000 -> T1 tea 現金費 (12*12+8*14)*2 = 512 元，21,000 >= 20,512 可立項 1 座；
    # 之後剩 20,488，第 2 候選 silk T2 現金費 (14*12+10*14+4*40)*2 = 936 元，20,488 < 20,936 -> 觸發 city_wallet_gate！
    init_stocks = {"rice": 5000, "timber": 500, "bricks": 500, "tools": 200, "tea": 0, "silk": 0}
    led, wh_reg, sim = _setup_single_city(
        city_id="b1_port",
        goods_profiles=profiles,
        tracked_goods=tracked,
        specialty_goods=("tea", "silk"),
        sim_cfg=sim_cfg,
        ce_cfg=ce_cfg,
        pops={ResidentClass.POOR: 60, ResidentClass.MIDDLE: 20, ResidentClass.ELITE: 0, ResidentClass.RICH: 0},
        sats={cls: Fraction(100) for cls in ResidentClass},
        housing_specs=[("h1", 120, 100)],
        workshop_specs=ws_specs,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=21_000,
    )
    pm_ext = FiveBandPriceModel(profiles=profiles)
    ext_map = {
        "ext_1": _make_intel(
            city_id="ext_1",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: (0 if g in ("tea", "silk") else 500 * QTY_SCALE) for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(),
        ),
        "ext_2": _make_intel(
            city_id="ext_2",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: (0 if g in ("tea", "silk") else 500 * QTY_SCALE) for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(),
        ),
    }
    sched = {1: ext_map}
    provider = _DynamicScriptedIntelProvider(sched)
    good_tiers = {"rice": 1, "timber": 1, "bricks": 1, "tools": 2, "silk": 2, "tea": 1}
    eng = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output=blueprints,
        good_tiers=good_tiers,
        stagger_seed=42,
        intel_provider=provider,
    )
    city_setup_out = _serialize_city_setup(
        city_id="b1_port",
        sim=sim,
        goods_profiles=profiles,
        tracked_goods=tracked,
        initial_stocks_whole=init_stocks,
        lord_cash_whole=21_000,
        four_account=True,
        quota_caps=(200, 200, 120, 0, 0),
        housing_specs=[("h1", 120, 100)],
        workshop_specs=ws_specs,
    )
    res = _run_case_step9_days(
        sim=sim,
        engine=eng,
        provider=provider,
        days=10,
        injected_phase=0,  # Day 1 受 startup_warmup 擋下，Day 8 通過並驗證優先序與 20,000 擋建
        led=led,
        wh_reg=wh_reg,
        fleet_reg=FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE),
    )
    return {
        "ce_config": _serialize_ce_config(ce_cfg),
        "city_setup": city_setup_out,
        "base_prices": {g: _bf(v) for g, v in sorted(base_prices.items())},
        "good_tiers": good_tiers,
        "recipes_by_output": _serialize_blueprints(blueprints),
        "intel_schedule": {
            str(d): {cid: _serialize_intel_spec(it) for cid, it in sorted(m.items())}
            for d, m in sorted(sched.items())
        },
        "days": 10,
        "injected_phase": 0,
        "expected": res,
    }


def _case_closed_loop_four_account_35d() -> dict[str, Any]:
    bundle = load_world_data(DATA_DIR, validate=True)
    built = build_world_from_data(bundle, seed_override=42)
    fuzhou_data = bundle.cities_by_id()["hongkong"]
    ref_sim = built.world.get_city("hongkong")
    ce_cfg = built.city_expansion_config
    base_prices = {g.good_id: g.base_price for g in bundle.goods}
    recipes_by_out = {
        gid: bp
        for gid, bp in built.city_expansion_engine._recipes_by_output.items()
    }
    good_tiers = {g.good_id: g.tier for g in bundle.goods}

    # 建立獨立單城 fuzhou 環境，搭配真實四帳分離＋方案 A 地租＋獨立會計引擎跑 35 天
    led = Ledger(money_scale=ref_sim.config.money_scale)
    city_acct = AccountId(AccountType.CITY, "hongkong")
    lord_acct = AccountId(AccountType.CITY_LORD, "hongkong")
    tr_acct = AccountId(AccountType.CITY_TREASURY, "hongkong")
    gov_acct = AccountId(AccountType.GOV, fuzhou_data.gov_id)
    city_init_cash = (
        bundle.rules.city_expansion.initial_city_cash
        if fuzhou_data.initial_cash is None
        else fuzhou_data.initial_cash
    )
    init_lord_money = Money.from_fraction(
        city_init_cash,
        MONEY_SCALE,
        rounding=MoneyRounding.CITY_PAYS,
    )
    led.register_account(city_acct, Money.from_whole(0, MONEY_SCALE))
    led.register_account(lord_acct, init_lord_money)
    led.register_account(tr_acct, Money.from_whole(0, MONEY_SCALE))
    led.register_account(gov_acct, Money.from_whole(0, MONEY_SCALE))

    wh_reg = WarehouseRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    wh_id = WarehouseId(WarehouseOwnerType.CITY, "hongkong", "hongkong")
    city_wh = wh_reg.create_warehouse(wh_id)
    for gid in ref_sim.tracked_goods:
        q_raw = ref_sim.city_warehouse.quantity_of(gid).raw
        if q_raw > 0:
            city_wh.initialize_cold_start(
                gid,
                Quantity._from_trusted_raw(q_raw, QTY_SCALE),
                Money.from_fraction(
                    base_prices[gid],
                    MONEY_SCALE,
                    rounding=MoneyRounding.CITY_PAYS,
                ),
            )

    ref_quota = ref_sim.housing_zone_quota
    ref_cr = ref_sim.construction_rules
    assert ref_quota is not None and ref_cr is not None
    quota = HousingZoneQuota(
        inner_core_score=100,
        city_outer_score=60,
        suburb_score=40,
        inner_core_bed_capacity=ref_quota.inner_core_bed_capacity,
        city_outer_bed_capacity=ref_quota.city_outer_bed_capacity,
        initial_inner_used_beds=ref_quota.used_beds(HousingZoneRing.INNER_CORE),
        initial_outer_used_beds=ref_quota.used_beds(HousingZoneRing.CITY_OUTER),
        initial_suburb_used_beds=ref_quota.used_beds(HousingZoneRing.SUBURB),
    )
    hbs = [
        HousingBuildingSpec(
            building_id=hb.building_id,
            owner_account=lord_acct,
            beds=hb.beds,
            location_score=hb.location_score,
            zone_ring=hb.zone_ring,
        )
        for hb in ref_sim.housing_buildings
    ]
    ws_objs = [
        WorkshopState(
            workshop_id=ws.workshop_id,
            owner_account=lord_acct,
            warehouse_id=wh_id,
            worker_class=ws.worker_class,
            active_workers=ws.active_workers,
            max_workers=ws.max_workers,
            is_mothballed=ws.is_mothballed,
            output_good_id=ws.output_good_id,
            full_output_qty=ws.full_output_qty,
            full_input_demands=ws.full_input_demands,
            completed_day=ws.completed_day,
            recipe_id=ws.recipe_id,
            tier=ws.tier,
        )
        for ws in ref_sim.workshops
    ]
    sim = SingleCitySimulation(
        city_id="hongkong",
        config=ref_sim.config,
        price_model=ref_sim.price_model,
        tracked_goods=ref_sim.tracked_goods,
        specialty_goods=ref_sim.market.specialty_goods,
        initial_populations=dict(ref_sim.populations),
        initial_satisfactions=dict(ref_sim.satisfactions),
        housing_buildings=tuple(hbs),
        workshops=tuple(ws_objs),
        ledger=led,
        warehouse_registry=wh_reg,
        city_account=city_acct,
        gov_account=gov_acct,
        city_warehouse=city_wh,
        housing_zone_quota=quota,
        construction_rules=ref_cr,
        city_lord_account=lord_acct,
        municipal_treasury_account=tr_acct,
    )
    fleet_reg = FleetRegistry(qty_scale=QTY_SCALE, money_scale=MONEY_SCALE)
    acct_eng = AccountingEngine(money_scale=MONEY_SCALE, qty_scale=QTY_SCALE)
    sim.set_accounting_engine(acct_eng)
    acct_eng.capture_initial_baselines(
        cast(Any, type("_W", (), {
            "ledger": led,
            "list_city_ids": lambda self: ["hongkong"],
            "get_city": lambda self, cid: sim,
            "all_warehouses": lambda self: [wh_reg.get_warehouse(wid) for wid in wh_reg.list_warehouse_ids()],
            "fleet_registry": fleet_reg,
        })())
    )

    pm_ext = cast(FiveBandPriceModel, ref_sim.price_model)
    tracked = ref_sim.tracked_goods
    ext_map = {
        "ext_cons_1": _make_intel(
            city_id="ext_cons_1",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: 1 * QTY_SCALE for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(),
        ),
        "ext_cons_2": _make_intel(
            city_id="ext_cons_2",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: 1 * QTY_SCALE for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(),
        ),
        "ext_cons_3": _make_intel(
            city_id="ext_cons_3",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: 1 * QTY_SCALE for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(),
        ),
        "ext_prod_1": _make_intel(
            city_id="ext_prod_1",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: 200 * QTY_SCALE for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(tracked),
        ),
        "ext_prod_2": _make_intel(
            city_id="ext_prod_2",
            observed_tick=1,
            price_model=pm_ext,
            stocks_raw={g: 200 * QTY_SCALE for g in tracked},
            daily_cons={g: Fraction(10) for g in tracked},
            specialties=set(tracked),
        ),
    }
    sched = {1: ext_map}
    provider = _DynamicScriptedIntelProvider(sched)
    eng = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output=recipes_by_out,
        good_tiers=good_tiers,
        stagger_seed=42,
        intel_provider=provider,
    )
    res = _run_case_step9_days(
        sim=sim,
        engine=eng,
        provider=provider,
        days=35,
        injected_phase=0,
        acct_engine=acct_eng,
        led=led,
        wh_reg=wh_reg,
        fleet_reg=fleet_reg,
    )
    return {
        "ce_config": _serialize_ce_config(ce_cfg),
        "city_id": "hongkong",
        "gov_id": fuzhou_data.gov_id,
        "tracked_goods": list(tracked),
        "specialty_goods": sorted(ref_sim.market.specialty_goods),
        "profiles": _serialize_profiles(pm_ext, tracked),
        "sim_config": _serialize_config(ref_sim),
        "construction_rules": _serialize_construction_rules(ref_cr),
        "quota_caps": [
            ref_quota.inner_core_bed_capacity,
            ref_quota.city_outer_bed_capacity,
            ref_quota.used_beds(HousingZoneRing.INNER_CORE),
            ref_quota.used_beds(HousingZoneRing.CITY_OUTER),
            ref_quota.used_beds(HousingZoneRing.SUBURB),
        ],
        "populations": {cls.value: cnt for cls, cnt in ref_sim.populations.items()},
        "satisfactions": {cls.value: _bf(val) for cls, val in ref_sim.satisfactions.items()},
        "housing_buildings": [
            {"building_id": hb.building_id, "beds": hb.beds, "location_score": hb.location_score, "zone_ring": hb.zone_ring}
            for hb in ref_sim.housing_buildings
        ],
        "workshops": [
            {
                "workshop_id": ws.workshop_id,
                "worker_class": ws.worker_class.value,
                "active_workers": ws.active_workers,
                "max_workers": ws.max_workers,
                "is_mothballed": ws.is_mothballed,
                "output_good_id": ws.output_good_id,
                "full_output_qty_raw": ws.full_output_qty.raw,
                "full_input_demands": [[ig, iq.raw] for ig, iq in ws.full_input_demands],
                "completed_day": ws.completed_day,
                "capacity_ratio": _bf(ws.effective_capacity_ratio),
                "recipe_id": ws.recipe_id,
                "tier": ws.tier,
            }
            for ws in ref_sim.workshops
        ],
        "initial_stocks": {
            gid: ref_sim.city_warehouse.quantity_of(gid).raw
            for gid in sorted(tracked)
            if ref_sim.city_warehouse.quantity_of(gid).raw > 0
        },
        "initial_stock_unit_prices_raw": {
            gid: Money.from_fraction(base_prices[gid], MONEY_SCALE, rounding=MoneyRounding.CITY_PAYS).raw
            for gid in sorted(tracked)
            if ref_sim.city_warehouse.quantity_of(gid).raw > 0
        },
        "base_prices": {g: _bf(v) for g, v in sorted(base_prices.items())},
        "good_tiers": good_tiers,
        "recipes_by_output": _serialize_blueprints(recipes_by_out),
        "lord_cash_raw": init_lord_money.raw,
        "intel_schedule": {
            str(d): {cid: _serialize_intel_spec(it) for cid, it in sorted(m.items())}
            for d, m in sorted(sched.items())
        },
        "days": 35,
        "injected_phase": 0,
        "expected": res,
    }


def build_golden() -> dict[str, Any]:
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "phase_injection_16_cities": _case_phase_injection(),
        "l4d_g2_land_rent_margin_boundary": _case_l4d_g2_land_rent_boundary(),
        "dual_track_step_down": _case_dual_track_step_down(),
        "free_step_up_cooldown_and_ping_pong": _case_step_up_cooldown_and_ping_pong(),
        "housing_five_gates_three_rings_and_wallet_gate": _case_housing_five_gates_and_wallet_gate(),
        "b1_advisor_workshop_expansion_and_wallet_gate": _case_b1_workshop_expansion_and_wallet_gate(),
        "closed_loop_four_account_35d": _case_closed_loop_four_account_35d(),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", action="store_true")
    args = parser.parse_args()
    g = build_golden()
    if args.summary:
        cl = g["closed_loop_four_account_35d"]["expected"]
        print(
            "35d fuzhou:",
            f"pop={cl['final_populations']}",
            f"beds={cl['final_total_beds']}",
            f"tel_h={cl['telemetry']['housing_started_total']}/{cl['telemetry']['housing_completed_total']}",
            f"tel_w={cl['telemetry']['workshop_started_total']}/{cl['telemetry']['workshop_completed_total']}",
            f"reconcile={cl['reconcile']}",
        )
    else:
        OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT_PATH.write_text(
            json.dumps(g, sort_keys=True, separators=(",", ":"), ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
