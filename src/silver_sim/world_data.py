"""跨引擎（Python + Godot/GDScript）通用世界資料檔載入器、靜態防呆驗證器與多城組裝器。

設計目標：
- 所有真實世界海圖、貨物、配方、消耗、船型與規則參數集中存放於 `data/*.json`，
  供 Python 參考模擬核心與未來 Godot（GDScript）直接共用，零魔術數字。
- 禁止 JSON 浮點數（`float`），所有小數一律以精確十進位字串儲存並解析為 `Fraction`。
- 在進入模擬前即執行完整靜態防呆驗證（循環依賴、雞生蛋、B2 防刷錢、船材分級、海圖強連通等）。
"""

from __future__ import annotations

import json
from collections import deque
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from pathlib import Path
from typing import Any

from silver_sim.accounting import DEFAULT_DAYS_PER_YEAR, AccountingEngine
from silver_sim.broker_intel import BrokerIntelConfig, BrokerIntelNetwork
from silver_sim.city_expansion import (
    CityExpansionConfig,
    CityExpansionEngine,
    WorkshopRecipeBlueprint,
)
from silver_sim.construction import (
    ConstructionRulesConfig,
    HousingZoneQuota,
    HousingZoneRing,
)
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.fleet import (
    AI_MERCHANT_SHIP_ROLES,
    DraftClass,
    FleetRegistry,
    Ship,
    ShipRole,
    ShipTypeSpec,
)
from silver_sim.harbor_lighterage import (
    DEFAULT_LIGHTERAGE_ENTITY_ID,
    HarborDepth,
    HarborLighterageConfig,
    HarborLighterageManager,
    PortHarborSpec,
)
from silver_sim.hull_repair import HullRepairConfig, HullRepairManager, PortShipyard
from silver_sim.ledger import MARS_POOL_ACCOUNT, AccountId, AccountType, Ledger
from silver_sim.market_share import (
    MarketShareEngine,
    MarketShareTitlesConfig,
    parse_market_share_titles_config,
)
from silver_sim.pricing import FiveBandPriceModel, GoodPriceProfile
from silver_sim.population import PopulationFlowConfig, SatisfactionConfig
from silver_sim.sea_chart import SeaChart, SeaLane, SeaNode, SeaNodeType
from silver_sim.settlement import EMPLOYABLE_CLASSES, RESIDENT_SUPPLY_PRIORITY, ResidentClass
from silver_sim.shipbuilding import (
    PortShipyardFacility,
    ShipbuildingConfig,
    ShipbuildingManager,
    ShipyardTier,
    ShipyardTierSpec,
)
from silver_sim.simulation import (
    CitySimulationConfig,
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
)
from silver_sim.trader_advisor import (
    MerchantArchetype,
    TraderAdvisorConfig,
)
from silver_sim.trader_ai import (
    FleetExpansionConfig,
    MarketIntelProvider,
    RealtimeMarketIntelProvider,
    TraderAIConfig,
    TrampTraderAI,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType, WarehouseRegistry
from silver_sim.world import MultiCityWorld, WorldSimulationConfig

# 階層與等級對應常數（對應 economy_v8.md §2, §6）
TIER_PRIMARY = 1
TIER_SECONDARY = 2
TIER_TERTIARY = 3
VALID_TIERS: tuple[int, ...] = (TIER_PRIMARY, TIER_SECONDARY, TIER_TERTIARY)

# L4B 船塢預設專戶與時間／定點比例換算預設常數（非業務規則；具體參數優先讀自 data/economy_rules.json）
DEFAULT_DOCKYARD_ENTITY_ID = "world_dockyard"
DEFAULT_HOURS_PER_DAY = 24
DEFAULT_HULL_SCALE = 100

_TIER_TO_WORKER_CLASS: dict[int, ResidentClass] = {
    TIER_PRIMARY: ResidentClass.POOR,
    TIER_SECONDARY: ResidentClass.MIDDLE,
    TIER_TERTIARY: ResidentClass.ELITE,
}

_CLASS_RANK: dict[ResidentClass, int] = {
    cls: idx
    for idx, cls in enumerate(
        (
            ResidentClass.POOR,
            ResidentClass.MIDDLE,
            ResidentClass.ELITE,
            ResidentClass.RICH,
        )
    )
}

CANNON_GOOD_ID = "cannons"


class WorldDataValidationError(ValueError):
    """資料檔載入或靜態防呆驗證失敗。"""

    def __init__(self, issues: tuple[str, ...]) -> None:
        self.issues = issues
        summary = "\n".join(f"- {issue}" for issue in issues)
        super().__init__(f"世界資料檔驗證失敗（共 {len(issues)} 項）：\n{summary}")


def _reject_json_float(literal: str) -> Any:
    raise ValueError(
        f"JSON 禁止使用浮點數字面值 {literal!r}，請改用精確十進位字串（例如 \"{literal}\"）"
    )


def _load_json_object(path: Path) -> dict[str, Any]:
    if not path.is_file():
        raise WorldDataValidationError((f"找不到資料檔：{path}",))
    text = path.read_text(encoding="utf-8")
    try:
        parsed = json.loads(text, parse_float=_reject_json_float)
    except ValueError as exc:
        raise WorldDataValidationError((f"{path.name}: {exc}",)) from exc
    if not isinstance(parsed, dict):
        raise WorldDataValidationError((f"{path.name}: 頂層必須為 JSON 物件",))
    return parsed


def parse_exact_fraction(value: Any, *, field_name: str) -> Fraction:
    """將 JSON 字串或整數轉為精確有理數，嚴禁浮點數與布林值。"""
    if isinstance(value, bool):
        raise ValueError(f"{field_name}: 不可使用布林值代替數值")
    if isinstance(value, float):
        raise ValueError(f"{field_name}: 禁止使用浮點數 {value!r}，請改用精確字串")
    if isinstance(value, int):
        return Fraction(value, 1)
    if isinstance(value, str):
        stripped = value.strip()
        if not stripped:
            raise ValueError(f"{field_name}: 數值字串不可為空")
        try:
            return Fraction(stripped)
        except (ValueError, ZeroDivisionError) as exc:
            raise ValueError(f"{field_name}: 無法解析為精確有理數 ({value!r})") from exc
    raise ValueError(f"{field_name}: 預期字串或整數，實際為 {type(value).__name__}")


def parse_strict_int(value: Any, *, field_name: str) -> int:
    """嚴格解析整數，拒絕布林值與浮點數。"""
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError(
            f"{field_name}: 預期整數，實際為 {type(value).__name__} ({value!r})"
        )
    return value


def parse_strict_bool(value: Any, *, field_name: str) -> bool:
    """嚴格解析布林值。"""
    if not isinstance(value, bool):
        raise ValueError(
            f"{field_name}: 預期布林值，實際為 {type(value).__name__} ({value!r})"
        )
    return value


def _require_str(mapping: Mapping[str, Any], key: str, *, context: str) -> str:
    val = mapping.get(key)
    if not isinstance(val, str) or not val.strip():
        raise ValueError(f"{context}.{key}: 須為非空字串")
    return val


def _require_optional_str(
    mapping: Mapping[str, Any], key: str, *, context: str
) -> str | None:
    val = mapping.get(key)
    if val is None:
        return None
    if not isinstance(val, str):
        raise ValueError(f"{context}.{key}: 須為字串或 null")
    return val


def _require_mapping(
    mapping: Mapping[str, Any], key: str, *, context: str
) -> Mapping[str, Any]:
    val = mapping.get(key)
    if not isinstance(val, Mapping):
        raise ValueError(f"{context}.{key}: 須為 JSON 物件")
    return val


def _require_list(
    mapping: Mapping[str, Any], key: str, *, context: str
) -> list[Any]:
    val = mapping.get(key)
    if not isinstance(val, list):
        raise ValueError(f"{context}.{key}: 須為 JSON 陣列")
    return val


def _parse_resident_class(raw: str, *, context: str) -> ResidentClass:
    try:
        return ResidentClass(raw)
    except ValueError as exc:
        raise ValueError(f"{context}: 未知居民階層 {raw!r}") from exc


def _parse_node_type(raw: str, *, context: str) -> SeaNodeType:
    try:
        return SeaNodeType(raw)
    except ValueError as exc:
        raise ValueError(f"{context}: 未知海圖節點類型 {raw!r}") from exc


@dataclass(frozen=True)
class CityExpansionRulesData:
    """`economy_rules.json` 中 `city_expansion` 區段之結構化規則資料。"""

    enabled: bool
    decision_interval_days: int
    city_wallet_gate_enabled: bool
    housing_standard_beds: int
    housing_zone_scores: Mapping[str, int]
    housing_zone_vacant_ratios: Mapping[str, Fraction]
    housing_occupancy_trigger_ratio: Fraction
    housing_min_actual_occupancy_ratio: Fraction
    housing_lookahead_days: int
    housing_max_new_per_review: int
    city_safety_reserve_days: Fraction
    player_safety_reserve_days: Fraction
    buy_order_price_multiplier: Fraction
    housing_buy_order_priority_rank: int
    workshop_buy_order_priority_rank: int
    housing_build_days: int
    workshop_build_days: int
    construction_cash_cost_ratio_of_materials: Fraction
    housing_build_materials: Mapping[str, Fraction]
    workshop_build_materials_by_tier: Mapping[int, Mapping[str, Fraction]]
    workshop_capacity_band_step: Fraction
    workshop_expansion_cooldown_days: int
    workshop_hot_expansion_cooldown_days: int
    existing_workshop_min_occupancy_ratio: Fraction
    signal_window_days: int
    high_price_ratio_of_base: Fraction
    hot_shortage_price_ratio_of_base: Fraction
    local_shortage_band_day_ratio: Fraction
    local_tight_stock_days: Fraction
    export_local_max_stock_days: Fraction
    startup_zero_to_one_warmup_days: int
    intel_max_age_days: int
    external_shortage_port_ratio: Fraction
    external_producer_glut_port_ratio: Fraction
    external_priority_bonus_weight: Fraction
    min_expansion_margin_ratio: Fraction
    upgrade_base_lookahead_days: int
    upgrade_base_min_people: int
    workshop_post_start_grace_days: int
    workshop_severe_post_start_grace_days: int
    workshop_mothball_cooldown_days: int
    loss_window_days: int
    loss_days_trigger: int
    severe_loss_margin_threshold: Fraction
    severe_loss_days_trigger: int
    mothball_extreme_glut_stock_days: Fraction
    workshop_reopen_cooldown_days: int
    workshop_t1_emergency_reopen_cooldown_days: int
    reopen_min_input_buffer_days: Fraction
    reopen_local_max_stock_days: Fraction
    reopen_export_max_stock_days: Fraction
    ping_pong_window_days: int
    buy_order_market_premium_multiplier: Fraction = Fraction(0)
    initial_city_cash: Fraction = Fraction(0)
    city_wallet_safety_reserve: Fraction = Fraction(0)
    min_external_consumer_ports: int = 1
    min_external_producer_ports: int = 1
    separate_city_treasury_enabled: bool = False
    housing_construction_cash_cost_ratio_of_materials: Fraction | None = None
    workshop_construction_cash_cost_ratio_of_materials_by_tier: (
        Mapping[int, Fraction] | None
    ) = None
    workshop_cash_distress_stop_loss_enabled: bool = True
    workshop_chronic_loss_bypass_glut_days: int = 14
    lord_allow_higher_tier_workshops: bool = True
    lord_fallback_housing_occupancy_ratio: Fraction | None = None
    excess_market_direct_buy_enabled: bool = False
    excess_market_direct_buy_max_base_ratio: Fraction = Fraction(1, 1)
    band4_glut_throttle_enabled: bool = False
    band4_glut_throttle_trigger_stock_days: int = 60
    band4_glut_throttle_recover_stock_days: int = 35
    band4_glut_throttle_zero_consume_daily_output_mult: int = 60
    band4_glut_throttle_output_rate_bps: int = 5000
    band4_glut_exempt_goods: tuple[str, ...] = ()
    price_floor_stop_bleed_enabled: bool = False
    price_floor_stop_bleed_ratio_of_base: Fraction = Fraction(35, 100)
    price_floor_stop_bleed_days_trigger: int = 10
    price_floor_stop_bleed_min_stock_days: Fraction = Fraction(25, 1)
    price_floor_stop_bleed_grace_days: int = 14
    price_floor_stop_bleed_cooldown_days: int = 14
    price_floor_reopen_min_price_ratio_of_base: Fraction = Fraction(55, 100)
    workshop_rebuild_enabled: bool = True
    workshop_rebuild_cash_cost_multiplier: Fraction = Fraction(1, 1)
    workshop_rebuild_cooldown_days: int = 90
    workshop_rebuild_loss_window_days: int = 30
    workshop_rebuild_ai_material_buffer_multiplier: Fraction = Fraction(2, 1)
    max_workshops_per_city: int = 38

    def to_city_expansion_config(
        self,
        *,
        enabled_override: bool | None = None,
        land_rent_enabled: bool = False,
        workshop_land_rent_by_tier: Mapping[int, Fraction] | None = None,
    ) -> CityExpansionConfig:
        opt_kwargs: dict[str, Any] = {}
        ce_fields = getattr(CityExpansionConfig, "__dataclass_fields__", {})
        for k, v in (
            (
                "workshop_construction_cash_cost_ratio_of_materials_by_tier",
                (
                    dict(self.workshop_construction_cash_cost_ratio_of_materials_by_tier)
                    if self.workshop_construction_cash_cost_ratio_of_materials_by_tier
                    is not None
                    else None
                ),
            ),
            ("excess_market_direct_buy_enabled", self.excess_market_direct_buy_enabled),
            (
                "excess_market_direct_buy_max_base_ratio",
                self.excess_market_direct_buy_max_base_ratio,
            ),
            ("band4_glut_throttle_enabled", self.band4_glut_throttle_enabled),
            (
                "band4_glut_throttle_trigger_stock_days",
                self.band4_glut_throttle_trigger_stock_days,
            ),
            (
                "band4_glut_throttle_recover_stock_days",
                self.band4_glut_throttle_recover_stock_days,
            ),
            (
                "band4_glut_throttle_zero_consume_daily_output_mult",
                self.band4_glut_throttle_zero_consume_daily_output_mult,
            ),
            (
                "band4_glut_throttle_output_rate_bps",
                self.band4_glut_throttle_output_rate_bps,
            ),
            ("band4_glut_exempt_goods", self.band4_glut_exempt_goods),
            ("price_floor_stop_bleed_enabled", self.price_floor_stop_bleed_enabled),
            ("price_floor_stop_bleed_ratio_of_base", self.price_floor_stop_bleed_ratio_of_base),
            ("price_floor_stop_bleed_days_trigger", self.price_floor_stop_bleed_days_trigger),
            ("price_floor_stop_bleed_min_stock_days", self.price_floor_stop_bleed_min_stock_days),
            ("price_floor_stop_bleed_grace_days", self.price_floor_stop_bleed_grace_days),
            ("price_floor_stop_bleed_cooldown_days", self.price_floor_stop_bleed_cooldown_days),
            ("price_floor_reopen_min_price_ratio_of_base", self.price_floor_reopen_min_price_ratio_of_base),
            ("workshop_rebuild_enabled", self.workshop_rebuild_enabled),
            (
                "workshop_rebuild_cash_cost_multiplier",
                self.workshop_rebuild_cash_cost_multiplier,
            ),
            ("workshop_rebuild_cooldown_days", self.workshop_rebuild_cooldown_days),
            (
                "workshop_rebuild_loss_window_days",
                self.workshop_rebuild_loss_window_days,
            ),
            (
                "workshop_rebuild_ai_material_buffer_multiplier",
                self.workshop_rebuild_ai_material_buffer_multiplier,
            ),
            ("max_workshops_per_city", self.max_workshops_per_city),
        ):
            if k in ce_fields:
                opt_kwargs[k] = v
        return CityExpansionConfig(
            enabled=self.enabled if enabled_override is None else enabled_override,
            decision_interval_days=self.decision_interval_days,
            city_wallet_gate_enabled=self.city_wallet_gate_enabled,
            city_wallet_safety_reserve=self.city_wallet_safety_reserve,
            housing_standard_beds=self.housing_standard_beds,
            housing_zone_scores=dict(self.housing_zone_scores),
            housing_zone_vacant_ratios=dict(self.housing_zone_vacant_ratios),
            housing_occupancy_trigger_ratio=self.housing_occupancy_trigger_ratio,
            housing_min_actual_occupancy_ratio=self.housing_min_actual_occupancy_ratio,
            housing_lookahead_days=self.housing_lookahead_days,
            housing_max_new_per_review=self.housing_max_new_per_review,
            city_safety_reserve_days=self.city_safety_reserve_days,
            player_safety_reserve_days=self.player_safety_reserve_days,
            buy_order_price_multiplier=self.buy_order_price_multiplier,
            buy_order_market_premium_multiplier=self.buy_order_market_premium_multiplier,
            housing_buy_order_priority_rank=self.housing_buy_order_priority_rank,
            workshop_buy_order_priority_rank=self.workshop_buy_order_priority_rank,
            housing_build_days=self.housing_build_days,
            workshop_build_days=self.workshop_build_days,
            construction_cash_cost_ratio_of_materials=(
                self.construction_cash_cost_ratio_of_materials
            ),
            housing_build_materials=dict(self.housing_build_materials),
            workshop_build_materials_by_tier={
                tier: dict(mats)
                for tier, mats in self.workshop_build_materials_by_tier.items()
            },
            workshop_capacity_band_step=self.workshop_capacity_band_step,
            workshop_expansion_cooldown_days=self.workshop_expansion_cooldown_days,
            workshop_hot_expansion_cooldown_days=self.workshop_hot_expansion_cooldown_days,
            existing_workshop_min_occupancy_ratio=self.existing_workshop_min_occupancy_ratio,
            signal_window_days=self.signal_window_days,
            high_price_ratio_of_base=self.high_price_ratio_of_base,
            hot_shortage_price_ratio_of_base=self.hot_shortage_price_ratio_of_base,
            local_shortage_band_day_ratio=self.local_shortage_band_day_ratio,
            local_tight_stock_days=self.local_tight_stock_days,
            export_local_max_stock_days=self.export_local_max_stock_days,
            startup_zero_to_one_warmup_days=self.startup_zero_to_one_warmup_days,
            intel_max_age_days=self.intel_max_age_days,
            external_shortage_port_ratio=self.external_shortage_port_ratio,
            external_producer_glut_port_ratio=self.external_producer_glut_port_ratio,
            external_priority_bonus_weight=self.external_priority_bonus_weight,
            min_expansion_margin_ratio=self.min_expansion_margin_ratio,
            upgrade_base_lookahead_days=self.upgrade_base_lookahead_days,
            upgrade_base_min_people=self.upgrade_base_min_people,
            workshop_post_start_grace_days=self.workshop_post_start_grace_days,
            workshop_severe_post_start_grace_days=self.workshop_severe_post_start_grace_days,
            workshop_mothball_cooldown_days=self.workshop_mothball_cooldown_days,
            loss_window_days=self.loss_window_days,
            loss_days_trigger=self.loss_days_trigger,
            severe_loss_margin_threshold=self.severe_loss_margin_threshold,
            severe_loss_days_trigger=self.severe_loss_days_trigger,
            mothball_extreme_glut_stock_days=self.mothball_extreme_glut_stock_days,
            workshop_reopen_cooldown_days=self.workshop_reopen_cooldown_days,
            workshop_t1_emergency_reopen_cooldown_days=(
                self.workshop_t1_emergency_reopen_cooldown_days
            ),
            reopen_min_input_buffer_days=self.reopen_min_input_buffer_days,
            reopen_local_max_stock_days=self.reopen_local_max_stock_days,
            reopen_export_max_stock_days=self.reopen_export_max_stock_days,
            ping_pong_window_days=self.ping_pong_window_days,
            min_external_consumer_ports=self.min_external_consumer_ports,
            min_external_producer_ports=self.min_external_producer_ports,
            housing_construction_cash_cost_ratio_of_materials=(
                self.housing_construction_cash_cost_ratio_of_materials
            ),
            land_rent_enabled=land_rent_enabled,
            workshop_land_rent_by_tier=(
                dict(workshop_land_rent_by_tier)
                if workshop_land_rent_by_tier is not None
                else {}
            ),
            workshop_cash_distress_stop_loss_enabled=(
                self.workshop_cash_distress_stop_loss_enabled
            ),
            workshop_chronic_loss_bypass_glut_days=(
                self.workshop_chronic_loss_bypass_glut_days
            ),
            lord_allow_higher_tier_workshops=(
                self.lord_allow_higher_tier_workshops
            ),
            lord_fallback_housing_occupancy_ratio=(
                self.lord_fallback_housing_occupancy_ratio
            ),
            **opt_kwargs,
        )

    def to_construction_rules_config(self) -> ConstructionRulesConfig:
        return ConstructionRulesConfig(
            city_safety_reserve_days=self.city_safety_reserve_days,
            buy_order_price_multiplier=self.buy_order_price_multiplier,
            player_safety_reserve_days=self.player_safety_reserve_days,
            city_wallet_gate_enabled=self.city_wallet_gate_enabled,
            city_wallet_safety_reserve=self.city_wallet_safety_reserve,
            housing_buy_order_priority_rank=self.housing_buy_order_priority_rank,
            workshop_buy_order_priority_rank=self.workshop_buy_order_priority_rank,
            buy_order_market_premium_multiplier=self.buy_order_market_premium_multiplier,
        )


@dataclass(frozen=True)
class FleetExpansionRulesData:
    """散商極簡動態原地加掛同型船資料檔結構（集中於 data/economy_rules.json）。"""

    enabled: bool
    review_interval_days: int
    min_recent_trade_load_ratio: Fraction
    max_ships_per_fleet: int
    cash_reserve_after_purchase: Fraction
    max_new_ships_per_trader_per_review: int = 1
    min_trips_since_last_expansion: int = 1
    working_capital_per_existing_ship: Fraction = Fraction(0)
    require_retained_earnings_only: bool = False
    require_positive_recent_operating_profit: bool = False
    ship_purchase_cost_by_type: Mapping[str, Fraction] = field(default_factory=dict)

    def to_fleet_expansion_config(self) -> FleetExpansionConfig:
        return FleetExpansionConfig(
            enabled=self.enabled,
            review_interval_days=self.review_interval_days,
            min_recent_trade_load_ratio=self.min_recent_trade_load_ratio,
            max_ships_per_fleet=self.max_ships_per_fleet,
            cash_reserve_after_purchase=self.cash_reserve_after_purchase,
            ship_purchase_cost_by_type=dict(self.ship_purchase_cost_by_type),
            max_new_ships_per_trader_per_review=self.max_new_ships_per_trader_per_review,
            min_trips_since_last_expansion=self.min_trips_since_last_expansion,
            working_capital_per_existing_ship=self.working_capital_per_existing_ship,
            require_retained_earnings_only=self.require_retained_earnings_only,
            require_positive_recent_operating_profit=self.require_positive_recent_operating_profit,
        )


@dataclass(frozen=True)
class BrokerIntelRulesData:
    """F2 牙行延遲情報系統資料檔結構（集中於 data/economy_rules.json）。"""

    enabled: bool
    seed_initial_world_snapshots: bool
    reversion_horizon_days: int
    stale_specialty_target_days: Fraction
    stale_non_specialty_target_days: Fraction
    unknown_port_fallback_daily_demand: Fraction
    global_broadcast_buy_orders: bool
    enable_local_departure_chalkboard: bool = False
    local_departure_projection_weight: Fraction = Fraction(3, 4)
    local_departure_horizon_days: int = 7
    macro_stats_short_window_days: int = 30
    macro_stats_long_window_days: int = 360
    macro_stats_stale_age_days: int = 15

    def to_broker_intel_config(self) -> BrokerIntelConfig:
        return BrokerIntelConfig(
            enabled=self.enabled,
            seed_initial_world_snapshots=self.seed_initial_world_snapshots,
            reversion_horizon_days=self.reversion_horizon_days,
            stale_specialty_target_days=self.stale_specialty_target_days,
            stale_non_specialty_target_days=self.stale_non_specialty_target_days,
            unknown_port_fallback_daily_demand=self.unknown_port_fallback_daily_demand,
            global_broadcast_buy_orders=self.global_broadcast_buy_orders,
            enable_local_departure_chalkboard=self.enable_local_departure_chalkboard,
            local_departure_projection_weight=self.local_departure_projection_weight,
            local_departure_horizon_days=self.local_departure_horizon_days,
            macro_stats_short_window_days=self.macro_stats_short_window_days,
            macro_stats_long_window_days=self.macro_stats_long_window_days,
            macro_stats_stale_age_days=self.macro_stats_stale_age_days,
        )


@dataclass(frozen=True)
class HullWearRepairRulesData:
    """L4B 船體自然損耗與船塢維修資料檔結構（集中於 data/economy_rules.json）。"""

    enabled: bool = True
    hull_scale: int = 100
    natural_wear_floor_ratio: Fraction = Fraction(1, 10)
    yellow_zone_upper_ratio: Fraction = Fraction(3, 5)
    yellow_min_speed_ratio: Fraction = Fraction(1, 2)
    red_zone_mandatory_ratio: Fraction = Fraction(1, 5)
    routine_repair_threshold_ratio: Fraction = Fraction(7, 10)
    routine_repair_target_ratio: Fraction = Fraction(1, 1)
    emergency_repair_target_ratio: Fraction = Fraction(2, 5)
    full_repair_cost_ratio_of_ship_price: Fraction = Fraction(1, 5)
    red_zone_repair_hours_per_pct: Fraction = Fraction(6, 1)
    yellow_zone_repair_hours_per_pct: Fraction = Fraction(4, 1)
    green_zone_repair_hours_per_pct: Fraction = Fraction(1, 2)
    default_dockyard_price_multiplier: Fraction = Fraction(1, 1)
    default_dockyard_speed_multiplier: Fraction = Fraction(1, 1)
    default_city_revenue_share: Fraction = Fraction(0, 1)
    default_gov_revenue_share: Fraction = Fraction(0, 1)
    default_mars_revenue_share: Fraction = Fraction(0, 1)
    default_dockyard_revenue_share: Fraction = Fraction(1, 1)
    routine_repair_working_capital_per_fleet_ship: Fraction = Fraction(2500, 1)
    enable_consumable_materials: bool = False
    allow_manual_negative_repair_overdraft: bool = False

    def to_hull_repair_config(
        self,
        *,
        hours_per_day: int = 24,
        enabled_override: bool | None = None,
    ) -> HullRepairConfig:
        return HullRepairConfig(
            enabled=self.enabled if enabled_override is None else enabled_override,
            hull_scale=self.hull_scale,
            hours_per_day=hours_per_day,
            natural_wear_floor_ratio=self.natural_wear_floor_ratio,
            yellow_zone_upper_ratio=self.yellow_zone_upper_ratio,
            yellow_min_speed_ratio=self.yellow_min_speed_ratio,
            red_zone_mandatory_ratio=self.red_zone_mandatory_ratio,
            routine_repair_threshold_ratio=self.routine_repair_threshold_ratio,
            routine_repair_target_ratio=self.routine_repair_target_ratio,
            emergency_repair_target_ratio=self.emergency_repair_target_ratio,
            full_repair_cost_ratio_of_ship_price=self.full_repair_cost_ratio_of_ship_price,
            red_zone_repair_hours_per_pct=self.red_zone_repair_hours_per_pct,
            yellow_zone_repair_hours_per_pct=self.yellow_zone_repair_hours_per_pct,
            green_zone_repair_hours_per_pct=self.green_zone_repair_hours_per_pct,
            default_dockyard_price_multiplier=self.default_dockyard_price_multiplier,
            default_dockyard_speed_multiplier=self.default_dockyard_speed_multiplier,
            default_city_revenue_share=self.default_city_revenue_share,
            default_gov_revenue_share=self.default_gov_revenue_share,
            default_mars_revenue_share=self.default_mars_revenue_share,
            default_dockyard_revenue_share=self.default_dockyard_revenue_share,
            routine_repair_working_capital_per_fleet_ship=(
                self.routine_repair_working_capital_per_fleet_ship
            ),
            enable_consumable_materials=self.enable_consumable_materials,
            allow_manual_negative_repair_overdraft=self.allow_manual_negative_repair_overdraft,
        )


@dataclass(frozen=True)
class HarborLighterageRulesData:
    """L4B.2 淺港駁船轉運規則資料檔結構（集中於 data/economy_rules.json）。"""

    enabled: bool = True
    extra_stay_ticks: int = 8
    fee_per_deep_cargo_capacity: Fraction = Fraction(1, 4)
    default_lighterage_revenue_share: Fraction = Fraction(1, 1)
    default_city_revenue_share: Fraction = Fraction(0, 1)
    default_gov_revenue_share: Fraction = Fraction(0, 1)
    default_mars_revenue_share: Fraction = Fraction(0, 1)

    def to_harbor_lighterage_config(
        self,
        *,
        enabled_override: bool | None = None,
    ) -> HarborLighterageConfig:
        return HarborLighterageConfig(
            enabled=self.enabled if enabled_override is None else enabled_override,
            extra_stay_ticks=self.extra_stay_ticks,
            fee_per_deep_cargo_capacity=self.fee_per_deep_cargo_capacity,
            default_lighterage_revenue_share=self.default_lighterage_revenue_share,
            default_city_revenue_share=self.default_city_revenue_share,
            default_gov_revenue_share=self.default_gov_revenue_share,
            default_mars_revenue_share=self.default_mars_revenue_share,
        )


@dataclass(frozen=True)
class TraderAdvisorRulesData:
    """L2 商會戰略顧問資料檔結構（集中於 data/economy_rules.json）。"""

    enabled: bool
    enable_liner_loops: bool
    enable_archetypes: bool
    enable_burn_memory: bool
    enable_staple_feeder_bonus: bool
    enable_mandate_hysteresis: bool
    enable_liner_circuit_breaker: bool
    review_interval_days: int
    mandate_switch_hysteresis_ratio: Fraction
    emergency_replan_cooldown_days: int
    broken_loop_replan_delay_ticks: int
    broken_consecutive_unprofitable_legs: int
    roamer_exact_shortlist_size: int
    distance_exponent_by_archetype: Mapping[MerchantArchetype, Fraction]
    staple_score_multiplier_by_archetype: Mapping[MerchantArchetype, Fraction]
    trunk_specialty_multiplier_by_archetype: Mapping[MerchantArchetype, Fraction]
    urgent_shortage_multiplier_by_archetype: Mapping[MerchantArchetype, Fraction]
    staple_feeder_low_stock_days: Fraction
    home_staple_deficit_stock_days: Fraction
    home_staple_recovery_stock_days: Fraction
    home_staple_self_rescue_bonus: Fraction
    staple_feeder_bonus_multiplier: Fraction
    max_triangle_loops_per_anchor: int
    triangle_neighbor_pool_size: int
    triangle_min_complementary_legs: int
    max_focus_goods_per_mandate: int
    liner_fleet_ratio: Fraction
    score_scale: int
    burn_memory_horizon_days: int
    burn_realization_threshold: Fraction
    burn_initial_discount_ratio: Fraction
    algebraic_dest_depth_days: Fraction
    prefer_shallow_draft_for_feeder: bool = False

    def to_trader_advisor_config(
        self,
        *,
        ticks_per_day: int,
        port_min_stay_ticks: int,
        min_voyage_ticks: int,
        default_good_cargo_space: Fraction,
        per_good_cargo_spaces: Mapping[str, Fraction],
        staple_good_ids: frozenset[str],
        prefer_shallow_draft_override: bool | None = None,
    ) -> TraderAdvisorConfig:
        return TraderAdvisorConfig(
            enabled=self.enabled,
            enable_liner_loops=self.enable_liner_loops,
            enable_archetypes=self.enable_archetypes,
            enable_burn_memory=self.enable_burn_memory,
            enable_staple_feeder_bonus=self.enable_staple_feeder_bonus,
            enable_mandate_hysteresis=self.enable_mandate_hysteresis,
            enable_liner_circuit_breaker=self.enable_liner_circuit_breaker,
            review_interval_days=self.review_interval_days,
            mandate_switch_hysteresis_ratio=self.mandate_switch_hysteresis_ratio,
            emergency_replan_cooldown_days=self.emergency_replan_cooldown_days,
            broken_loop_replan_delay_ticks=self.broken_loop_replan_delay_ticks,
            broken_consecutive_unprofitable_legs=self.broken_consecutive_unprofitable_legs,
            roamer_exact_shortlist_size=self.roamer_exact_shortlist_size,
            distance_exponent_by_archetype=dict(self.distance_exponent_by_archetype),
            staple_score_multiplier_by_archetype=dict(
                self.staple_score_multiplier_by_archetype
            ),
            trunk_specialty_multiplier_by_archetype=dict(
                self.trunk_specialty_multiplier_by_archetype
            ),
            urgent_shortage_multiplier_by_archetype=dict(
                self.urgent_shortage_multiplier_by_archetype
            ),
            staple_feeder_low_stock_days=self.staple_feeder_low_stock_days,
            home_staple_deficit_stock_days=self.home_staple_deficit_stock_days,
            home_staple_recovery_stock_days=self.home_staple_recovery_stock_days,
            home_staple_self_rescue_bonus=self.home_staple_self_rescue_bonus,
            staple_feeder_bonus_multiplier=self.staple_feeder_bonus_multiplier,
            max_triangle_loops_per_anchor=self.max_triangle_loops_per_anchor,
            triangle_neighbor_pool_size=self.triangle_neighbor_pool_size,
            triangle_min_complementary_legs=self.triangle_min_complementary_legs,
            max_focus_goods_per_mandate=self.max_focus_goods_per_mandate,
            liner_fleet_ratio=self.liner_fleet_ratio,
            score_scale=self.score_scale,
            burn_memory_horizon_days=self.burn_memory_horizon_days,
            burn_realization_threshold=self.burn_realization_threshold,
            burn_initial_discount_ratio=self.burn_initial_discount_ratio,
            algebraic_dest_depth_days=self.algebraic_dest_depth_days,
            ticks_per_day=ticks_per_day,
            port_min_stay_ticks=port_min_stay_ticks,
            min_voyage_ticks=min_voyage_ticks,
            default_good_cargo_space=default_good_cargo_space,
            per_good_cargo_spaces=dict(per_good_cargo_spaces),
            staple_good_ids=staple_good_ids,
            prefer_shallow_draft_for_feeder=(
                self.prefer_shallow_draft_for_feeder
                if prefer_shallow_draft_override is None
                else prefer_shallow_draft_override
            ),
        )


@dataclass(frozen=True)
class ShipyardTierRulesData:
    """單一造船廠等級產能規格（來自 data/economy_rules.json）。"""

    max_active_orders: int
    slipways: int


@dataclass(frozen=True)
class ShipbuildingRulesData:
    """L4C 動態造船、軍械外包過渡與三級造船廠規則資料。"""

    enabled: bool
    enforce_warship_origin_region: bool
    enforce_trade_ship_origin_region: bool
    unactivated_material_cost_multiplier: Fraction
    city_safety_reserve_days: Fraction
    buy_order_price_multiplier: Fraction
    buy_order_market_premium_multiplier: Fraction
    buy_order_escalation_grace_days: int
    buy_order_escalation_step_days: int
    buy_order_escalation_step_increment: Fraction
    buy_order_max_price_multiplier: Fraction
    buy_order_priority_rank: int
    max_concurrent_orders_per_trader: int
    max_concurrent_orders_per_fleet: int
    order_seek_redirect_days: int
    pickup_overdue_redirect_days: int
    long_gather_warning_days: int
    default_shallow_shipyard_tier: ShipyardTier
    default_deep_shipyard_tier: ShipyardTier
    shipyard_tiers: Mapping[ShipyardTier, ShipyardTierRulesData]

    def to_shipbuilding_config(
        self, *, enabled_override: bool | None = None
    ) -> ShipbuildingConfig:
        return ShipbuildingConfig(
            enabled=self.enabled if enabled_override is None else enabled_override,
            enforce_warship_origin_region=self.enforce_warship_origin_region,
            enforce_trade_ship_origin_region=self.enforce_trade_ship_origin_region,
            unactivated_material_cost_multiplier=(
                self.unactivated_material_cost_multiplier
            ),
            city_safety_reserve_days=self.city_safety_reserve_days,
            buy_order_price_multiplier=self.buy_order_price_multiplier,
            buy_order_market_premium_multiplier=(
                self.buy_order_market_premium_multiplier
            ),
            buy_order_escalation_grace_days=self.buy_order_escalation_grace_days,
            buy_order_escalation_step_days=self.buy_order_escalation_step_days,
            buy_order_escalation_step_increment=(
                self.buy_order_escalation_step_increment
            ),
            buy_order_max_price_multiplier=self.buy_order_max_price_multiplier,
            buy_order_priority_rank=self.buy_order_priority_rank,
            max_concurrent_orders_per_trader=self.max_concurrent_orders_per_trader,
            max_concurrent_orders_per_fleet=self.max_concurrent_orders_per_fleet,
            order_seek_redirect_days=self.order_seek_redirect_days,
            pickup_overdue_redirect_days=self.pickup_overdue_redirect_days,
            long_gather_warning_days=self.long_gather_warning_days,
            default_shallow_shipyard_tier=self.default_shallow_shipyard_tier,
            default_deep_shipyard_tier=self.default_deep_shipyard_tier,
            shipyard_tiers={
                tier: ShipyardTierSpec(
                    tier=tier,
                    max_active_orders=tier_data.max_active_orders,
                    slipways=tier_data.slipways,
                )
                for tier, tier_data in self.shipyard_tiers.items()
            },
        )


@dataclass(frozen=True)
class EconomyRulesData:
    """全域經濟、價格、人口與散商 AI 規則資料。"""

    schema_version: str
    money_scale: int
    qty_scale: int
    ticks_per_day: int
    port_min_stay_ticks: int
    min_voyage_ticks: int
    default_trade_tax_rate: Fraction
    city_trade_tax_share: Fraction
    band0_width_days: Fraction
    band1_width_days: Fraction
    band2_base_width_days: Fraction
    specialty_band2_multiplier: Fraction
    band2_half_swing_ratio: Fraction
    band1_swing_ratio: Fraction
    default_floor_ratio_of_base: Fraction
    default_ceiling_ratio_of_base: Fraction
    inactive_city_workshop_demand_weight: Fraction
    local_production_reference_weight: Fraction
    inactive_city_workshop_production_weight: Fraction
    active_city_workshop_min_reference_ratio: Fraction
    min_processing_base_margin_ratio: Fraction
    labor_per_employable_resident: int
    wages_by_class: Mapping[ResidentClass, Fraction]
    rents_by_class: Mapping[ResidentClass, Fraction]
    sat_max: Fraction
    base_cap: Fraction
    migration_threshold: Fraction
    leave_threshold: Fraction
    rich_demote_threshold: Fraction
    rise_step: Fraction
    fall_step: Fraction
    shortage_min_speed_ratio: Fraction
    daily_upgrade_rate_cap: Fraction
    daily_unemployed_demote_ratio: Fraction
    migration_speed_per_point: Fraction
    unemployed_poor_migration_threshold: int
    leave_speed_per_point: Fraction
    rich_demote_speed_per_point: Fraction
    poor_floor_vacancy_ratio: Fraction
    mothballed_poor_floor_weight: Fraction
    rich_inherit_elite_consumer_quorum: bool
    rich_can_leave_city_directly: bool
    trader_allow_negative_buy: bool
    trader_min_dispatch_profit: Fraction
    trader_min_dispatch_roi: Fraction
    trader_idle_recheck_ticks: int
    trader_hop_discount_step: Fraction
    trader_min_discount_floor_ratio: Fraction
    trader_max_cargo_hops: int
    trader_max_cargo_hold_ticks: int
    trader_initial_stagger_max_ticks: int
    trader_initial_stagger_seed: int
    trader_startup_capital_safety_multiplier: Fraction
    trader_startup_capital_min_whole: int
    trader_startup_capital_round_step_whole: int
    trader_include_port_stay_in_score: bool
    trader_compare_empty_reposition_against_local: bool
    trader_in_transit_cargo_discount_ratio: Fraction
    trader_planned_return_reservation_ratio: Fraction
    trader_home_port_return_priority_multiplier: Fraction
    trader_home_port_max_away_hops: int
    trader_allow_reposition_piggyback_cargo: bool
    trader_empty_reposition_vs_local_min_ratio: Fraction
    trader_reposition_origin_reservation_ratio: Fraction
    trader_voyage_consumption_projection_ratio: Fraction
    city_expansion: CityExpansionRulesData
    standard_workshop_max_workers_by_tier: Mapping[int, int]
    default_good_cargo_space: Fraction
    sailor_wage_per_day: Fraction
    trader_fleet_expansion: FleetExpansionRulesData | None = None
    trader_same_owner_reservation_only: bool = False
    trader_enable_freshness_risk_discount: bool = False
    trader_freshness_discount_horizon_days: int = 30
    trader_freshness_min_confidence_ratio: Fraction = Fraction(7, 10)
    trader_enable_top_k_route_dispersion: bool = False
    trader_dispersion_top_k: int = 3
    trader_dispersion_score_min_ratio: Fraction = Fraction(88, 100)
    trader_enable_home_port_preventive_restock: bool = False
    trader_preventive_restock_low_stock_days: Fraction = Fraction(15)
    trader_preventive_restock_priority_multiplier: Fraction = Fraction(3, 2)
    trader_stop_loss_local_small_cargo_ratio: Fraction = Fraction(3, 20)
    trader_stop_loss_relocation_require_gain_above_wages: bool = True
    trader_stop_loss_max_relocation_voyage_ticks: int = 120
    trader_stop_loss_dust_clear_ratio: Fraction = Fraction(0)
    trader_shipbuilding_ordnance_urgent_priority_mult: Fraction = Fraction(1)
    trader_band4_glut_export_priority_mult: Fraction = Fraction(1)
    warehouse_keeper_default_max_stock_cap: int = 0
    steward_normal_message_auto_archive_days: int = 15
    broker_intel: BrokerIntelRulesData | None = None
    trader_advisor: TraderAdvisorRulesData | None = None
    hull_wear_repair: HullWearRepairRulesData | None = None
    harbor_lighterage: HarborLighterageRulesData | None = None
    shipbuilding: ShipbuildingRulesData | None = None
    land_rent: LandRentRulesData | None = None
    maritime_network_raw: Mapping[str, Any] | None = None
    polity_governance_raw: Mapping[str, Any] | None = None
    official_procurement_raw: Mapping[str, Any] | None = None
    port_projects_raw: Mapping[str, Any] | None = None
    tavern_raw: Mapping[str, Any] | None = None
    naval_combat_raw: Mapping[str, Any] | None = None
    pirate_director_raw: Mapping[str, Any] | None = None
    official_staple_service_raw: Mapping[str, Any] | None = None
    rival_tycoon_raw: Mapping[str, Any] | None = None
    property_acquisition_raw: Mapping[str, Any] | None = None
    emergency_relief_raw: Mapping[str, Any] | None = None
    warehouse_keeper_raw: Mapping[str, Any] | None = None
    steward_comms_raw: Mapping[str, Any] | None = None
    market_share_titles: MarketShareTitlesConfig | None = None
    auto_route: AutoRouteRulesData | None = None
    trader_ai_perf: TraderAIPerfRulesData | None = None
    save_retention: SaveRetentionRulesData | None = None
    min_reference_rates_by_good: Mapping[str, Fraction] = field(default_factory=dict)
    zero_port_stay_without_cargo: bool = False
    elite_t2_quorum_promote: int = 3
    elite_t2_quorum_hold: int = 2
    elite_t2_hold_cap: Fraction = Fraction(75)
    rich_t2_quorum_promote: int = 3
    rich_t2_quorum_hold: int = 2
    rich_t3_quorum_promote: int = 2
    rich_t3_quorum_hold: int = 1
    rich_hold_cap: Fraction = Fraction(65)
    quorum_item_penalty: Fraction = Fraction(3)
    upgrade_rate_poor_to_middle: Fraction = Fraction(8, 1000)
    upgrade_rate_middle_to_elite: Fraction = Fraction(4, 1000)
    upgrade_rate_elite_to_rich: Fraction = Fraction(3, 1000)
    max_middle_ratio: Fraction = Fraction(30, 100)
    max_non_poor_ratio: Fraction = Fraction(60, 100)
    max_elite_ratio: Fraction = Fraction(20, 100)
    max_elite_plus_rich_ratio: Fraction = Fraction(30, 100)
    max_rich_ratio: Fraction = Fraction(10, 100)
    rich_promotion_requires_labor_surplus: bool = True


@dataclass(frozen=True)
class TraderAIPerfRulesData:
    """G18 電腦商號 AI 算力降載規則（從 economy_rules.json 載入，純整數零浮點）。"""

    enabled: bool
    idle_replan_cooldown_hours: int
    advisor_replan_interval_days: int
    max_fleet_evals_per_tick: int
    enable_tick_intel_cache: bool
    enable_fast_candidate_pruning: bool


@dataclass(frozen=True)
class SaveRetentionRulesData:
    """G18 存檔瘦身與滾動保留視窗規則（從 economy_rules.json 載入，純整數零浮點）。"""

    ledger_retain_days: int
    city_expansion_max_events: int
    broker_macro_history_max_days: int


@dataclass(frozen=True)
class AutoRouteRulesData:
    """玩家動態自動貿易三態算量與跨站智慧留艙規則（從 economy_rules.json 載入，純整數零浮點）。"""

    smart_hold_buffer_pct: int
    smart_hold_min_stop_share_pct: int
    workshop_keep_safety_days: int
    workshop_unload_target_days: int
    transit_warehouse_default_target_qty: int
    market_demand_horizon_pad_days: int
    market_sell_max_consumption_days: int
    unexplored_port_fallback_demand_qty: int
    smart_hold_max_reserve_pct: int
    sell_hold_for_better_port_min_gain_bps: int
    sell_hold_lookahead_max_stops: int
    buy_min_profit_margin_bps: int

    def to_config_dict(self) -> dict[str, int]:
        return {
            "smart_hold_buffer_pct": self.smart_hold_buffer_pct,
            "smart_hold_min_stop_share_pct": self.smart_hold_min_stop_share_pct,
            "workshop_keep_safety_days": self.workshop_keep_safety_days,
            "workshop_unload_target_days": self.workshop_unload_target_days,
            "transit_warehouse_default_target_qty": self.transit_warehouse_default_target_qty,
            "market_demand_horizon_pad_days": self.market_demand_horizon_pad_days,
            "market_sell_max_consumption_days": self.market_sell_max_consumption_days,
            "unexplored_port_fallback_demand_qty": self.unexplored_port_fallback_demand_qty,
            "smart_hold_max_reserve_pct": self.smart_hold_max_reserve_pct,
            "sell_hold_for_better_port_min_gain_bps": self.sell_hold_for_better_port_min_gain_bps,
            "sell_hold_lookahead_max_stops": self.sell_hold_lookahead_max_stops,
            "buy_min_profit_margin_bps": self.buy_min_profit_margin_bps,
        }


@dataclass(frozen=True)
class LandRentRulesData:
    """方案 A 每日定額地租參數（從 economy_rules.json 載入）。"""

    enabled: bool
    housing_daily_by_zone: Mapping[str, Fraction]
    workshop_daily_by_tier: Mapping[int, Fraction]


@dataclass(frozen=True)
class GoodData:
    """單一貨物規格資料。"""

    good_id: str
    name_zh_tw: str
    tier: int
    category: str
    tags: tuple[str, ...]
    active_in_simulation: bool
    reserved_reason: str | None
    base_price: Fraction
    elasticity: Fraction
    cargo_space: Fraction
    price_floor_override: Fraction | None
    price_ceiling_override: Fraction | None
    status: str

    def resolved_floor(self, default_floor_ratio: Fraction) -> Fraction:
        if self.price_floor_override is not None:
            return self.price_floor_override
        return self.base_price * default_floor_ratio

    def resolved_ceiling(self, default_ceiling_ratio: Fraction) -> Fraction:
        if self.price_ceiling_override is not None:
            return self.price_ceiling_override
        return self.base_price * default_ceiling_ratio


@dataclass(frozen=True)
class RecipeData:
    """單一工坊生產配方資料。"""

    recipe_id: str
    output_good_id: str
    worker_class: ResidentClass
    output_per_worker_per_day: Fraction
    inputs_per_worker_per_day: Mapping[str, Fraction]
    status: str


@dataclass(frozen=True)
class ConsumptionData:
    """四階層每人每日消耗、短缺扣分與消費品加成資料。"""

    per_capita_daily: Mapping[ResidentClass, Mapping[str, Fraction]]
    necessity_shortage_penalties: Mapping[ResidentClass, Mapping[str, Fraction]]
    consumer_good_bonuses: Mapping[ResidentClass, Mapping[str, Fraction]]


@dataclass(frozen=True)
class ShipTypeData:
    """船型規格、兩段水手制、吃水／角色／耐久屬性與造船材料資料。"""

    ship_type_id: str
    name_zh_tw: str
    speed_cells_per_tick: Fraction
    cargo_capacity: Fraction
    min_crew: int
    standard_crew: int
    max_crew: int
    build_materials: Mapping[str, Fraction]
    status: str
    tier: int | None = None
    has_cannons: bool = False
    combat_capable: bool = False
    max_hull: Fraction = Fraction(100, 1)
    base_wear_rate_per_sailing_day: Fraction = Fraction(0, 1)
    rough_sea_wear_factor: Fraction = Fraction(1, 1)
    base_price: Fraction = Fraction(0, 1)
    ship_role: ShipRole = ShipRole.TRADE
    buildable: bool = True
    capturable: bool = False
    draft_class: DraftClass = DraftClass.SHALLOW
    cannons: int = 0
    deterrence_rating: Fraction = Fraction(0, 1)
    boarding_mult: Fraction = Fraction(1, 1)
    anti_boarding: bool = False
    origin_region: str = ""
    repair_cost_multiplier: Fraction = Fraction(1, 1)
    reference_price: Fraction = Fraction(0, 1)
    build_days: int = 0

    @property
    def effective_reference_price(self) -> Fraction:
        return self.reference_price if self.reference_price > 0 else self.base_price

    def to_spec(self, *, sailor_wage_per_day: Fraction) -> ShipTypeSpec:
        return ShipTypeSpec(
            ship_type_id=self.ship_type_id,
            speed_cells_per_tick=self.speed_cells_per_tick,
            cargo_capacity=self.cargo_capacity,
            crew_wage_per_day=Fraction(self.standard_crew, 1) * sailor_wage_per_day,
            min_crew=self.min_crew,
            standard_crew=self.standard_crew,
            max_crew=self.max_crew,
            sailor_wage_per_day=sailor_wage_per_day,
            max_hull=self.max_hull,
            base_wear_rate_per_sailing_day=self.base_wear_rate_per_sailing_day,
            rough_sea_wear_factor=self.rough_sea_wear_factor,
            base_price=self.base_price,
            ship_role=self.ship_role,
            buildable=self.buildable,
            capturable=self.capturable,
            draft_class=self.draft_class,
            cannons=self.cannons,
            deterrence_rating=self.deterrence_rating,
            boarding_mult=self.boarding_mult,
            anti_boarding=self.anti_boarding,
            origin_region=self.origin_region,
            repair_cost_multiplier=self.repair_cost_multiplier,
            reference_price=self.effective_reference_price,
            build_days=self.build_days,
        )


@dataclass(frozen=True)
class GovernmentData:
    """政權／政府帳號資料。"""

    gov_id: str
    name_zh_tw: str
    default_trade_tax_rate: Fraction
    status: str


@dataclass(frozen=True)
class SeaNodeData:
    """海圖節點（城市港口或海上要衝）資料。"""

    node_id: str
    name_zh_tw: str
    node_type: SeaNodeType
    region: str
    map_x: int
    map_y: int


@dataclass(frozen=True)
class SeaLaneData:
    """固定航道邊資料（含海況損耗倍率與雙層微觀航點陣列接口）。"""

    from_node_id: str
    to_node_id: str
    distance_cells: Fraction
    bidirectional: bool
    status: str
    sea_condition_wear_mult: Fraction = Fraction(1, 1)
    lane_id: str = ""
    lane_category: str = "coastal"
    track_points: tuple[tuple[int, int], ...] = ()


@dataclass(frozen=True)
class CityHousingData:
    """城市住宅建築初始配置。"""

    building_id: str
    beds: int
    location_score: int


@dataclass(frozen=True)
class CityWorkshopData:
    """城市工坊初始配置。"""

    workshop_id: str
    recipe_id: str
    active_workers: int
    max_workers: int


@dataclass(frozen=True)
class CityShipyardData:
    """單城選填船塢業主、效率／費率倍率與修船拆帳覆寫設定。"""

    owner_account_type: AccountType = AccountType.DOCKYARD
    owner_entity_id: str = "world_dockyard"
    price_multiplier: Fraction | None = None
    speed_multiplier: Fraction | None = None
    city_revenue_share: Fraction | None = None
    gov_revenue_share: Fraction | None = None
    mars_revenue_share: Fraction | None = None
    dockyard_revenue_share: Fraction | None = None


@dataclass(frozen=True)
class CityLighterageData:
    """單城選填淺港駁船業主與分流拆帳覆寫設定。"""

    owner_account_type: AccountType = AccountType.LIGHTERAGE
    owner_entity_id: str = DEFAULT_LIGHTERAGE_ENTITY_ID
    lighterage_revenue_share: Fraction | None = None
    city_revenue_share: Fraction | None = None
    gov_revenue_share: Fraction | None = None
    mars_revenue_share: Fraction | None = None


@dataclass(frozen=True)
class CityData:
    """單一城市完整資料與開局配置。"""

    city_id: str
    name_zh_tw: str
    gov_id: str
    trade_tax_rate: Fraction
    specialty_goods: tuple[str, ...]
    initial_populations: Mapping[ResidentClass, int]
    housing_buildings: tuple[CityHousingData, ...]
    workshops: tuple[CityWorkshopData, ...]
    initial_stocks: Mapping[str, Fraction]
    status: str
    city_trade_tax_share: Fraction | None = None
    initial_cash: Fraction | None = None
    shipyard: CityShipyardData | None = None
    harbor_depth: HarborDepth = HarborDepth.DEEP
    lighterage: CityLighterageData | None = None
    governor_account: str | None = None
    shipyard_tier: ShipyardTier | None = None
    shipyard_regions: tuple[str, ...] = ()
    trade_circle_id: str = ""
    local_polity_label: str = ""
    governor_title: str = "甲必丹"


@dataclass(frozen=True)
class TraderShipInitData:
    """散商船隊內單艘船隻初始配置。"""

    ship_id: str
    ship_type_id: str


@dataclass(frozen=True)
class TraderFleetInitData:
    """散商初始船隊配置。"""

    fleet_id: str
    home_port_id: str
    ships: tuple[TraderShipInitData, ...]
    bound_to_home_port: bool = True


@dataclass(frozen=True)
class TraderInitData:
    """散商初始帳號與名下船隊配置。"""

    trader_id: str
    initial_cash: Fraction
    fleets: tuple[TraderFleetInitData, ...]
    status: str
    archetype: MerchantArchetype = MerchantArchetype.TRUNK_MERCHANT
    actor_tier: str = "rival_tycoon"
    display_name_zh: str = ""
    doctrine: str = ""
    fixed_route_ports: tuple[str, ...] = ()


@dataclass(frozen=True)
class WorldMapData:
    """完整世界海圖、政權、城市與散商初始配置。"""

    governments: tuple[GovernmentData, ...]
    nodes: tuple[SeaNodeData, ...]
    lanes: tuple[SeaLaneData, ...]
    cities: tuple[CityData, ...]
    traders: tuple[TraderInitData, ...]


@dataclass(frozen=True)
class WorldDataBundle:
    """從 `data/` 載入的完整跨引擎世界資料束。"""

    rules: EconomyRulesData
    goods: tuple[GoodData, ...]
    recipes: tuple[RecipeData, ...]
    consumption: ConsumptionData
    ship_types: tuple[ShipTypeData, ...]
    world_map: WorldMapData

    def goods_by_id(self) -> dict[str, GoodData]:
        return {g.good_id: g for g in self.goods}

    def active_goods(self) -> tuple[GoodData, ...]:
        return tuple(g for g in self.goods if g.active_in_simulation)

    def recipes_by_id(self) -> dict[str, RecipeData]:
        return {r.recipe_id: r for r in self.recipes}

    def recipes_by_output_good(self) -> dict[str, RecipeData]:
        return {r.output_good_id: r for r in self.recipes}

    def ship_types_by_id(self) -> dict[str, ShipTypeData]:
        return {s.ship_type_id: s for s in self.ship_types}

    def governments_by_id(self) -> dict[str, GovernmentData]:
        return {g.gov_id: g for g in self.world_map.governments}

    def cities_by_id(self) -> dict[str, CityData]:
        return {c.city_id: c for c in self.world_map.cities}


@dataclass(frozen=True)
class BuiltWorld:
    """由 `WorldDataBundle` 組裝完成、立即可運行的多城市模擬世界快照。"""

    bundle: WorldDataBundle
    world: MultiCityWorld
    ledger: Ledger
    sea_chart: SeaChart
    price_model: FiveBandPriceModel
    city_configs: Mapping[str, CitySimulationConfig]
    world_config: WorldSimulationConfig
    trader_ai_config: TraderAIConfig
    trader_ai: TrampTraderAI
    ship_types: Mapping[str, ShipTypeSpec]
    gov_accounts: Mapping[str, AccountId]
    city_accounts: Mapping[str, AccountId]
    trader_accounts: Mapping[str, AccountId]
    city_expansion_config: CityExpansionConfig
    city_expansion_engine: CityExpansionEngine
    broker_intel: BrokerIntelNetwork | None = None
    broker_macro_stats: Any = None
    trader_advisor_config: TraderAdvisorConfig | None = None
    dockyard_accounts: Mapping[str, AccountId] = field(default_factory=dict)
    hull_repair_config: HullRepairConfig | None = None
    hull_repair_manager: HullRepairManager | None = None
    lighterage_accounts: Mapping[str, AccountId] = field(default_factory=dict)
    harbor_lighterage_config: HarborLighterageConfig | None = None
    harbor_lighterage_manager: HarborLighterageManager | None = None
    accounting_engine: AccountingEngine | None = None
    shipbuilding_config: ShipbuildingConfig | None = None
    shipbuilding_manager: ShipbuildingManager | None = None
    city_treasury_accounts: Mapping[str, AccountId] = field(default_factory=dict)
    city_lord_accounts: Mapping[str, AccountId] = field(default_factory=dict)
    maritime_network: Any = None
    polity_governance: Any = None
    official_procurement_engine: Any = None
    tavern_manager: Any = None
    naval_combat: Any = None
    pirate_director: Any = None
    rival_tycoon_director: Any = None
    warehouse_keeper: Any = None
    market_share: Any = None
    mirror_player_start: bool = False
    rival_difficulty_preset: str = ""
    rival_trade_fleet_profile: str = ""
    rival_industry_profile: str = ""
    rival_politics_profile: str = ""


def _parse_rules(raw: dict[str, Any]) -> EconomyRulesData:
    schema_version = _require_str(raw, "schema_version", context="economy_rules")
    precision = _require_mapping(raw, "precision", context="economy_rules")
    time_sec = _require_mapping(raw, "time", context="economy_rules")
    tax = _require_mapping(raw, "tax", context="economy_rules")
    pricing = _require_mapping(raw, "pricing", context="economy_rules")
    labor = _require_mapping(raw, "labor_and_housing", context="economy_rules")
    sat = _require_mapping(raw, "satisfaction", context="economy_rules")
    pop_flow = _require_mapping(raw, "population_flow", context="economy_rules")
    trader = _require_mapping(raw, "trader_ai", context="economy_rules")
    shipping = _require_mapping(raw, "shipping", context="economy_rules")
    ws_standards = _require_mapping(raw, "workshop_standards", context="economy_rules")
    raw_ws_max_by_tier = _require_mapping(
        ws_standards,
        "max_workers_by_tier",
        context="economy_rules.workshop_standards",
    )
    ws_max_by_tier: dict[int, int] = {}
    for tier_str, val in raw_ws_max_by_tier.items():
        if not isinstance(tier_str, str) or not tier_str.strip():
            raise ValueError("economy_rules.workshop_standards.max_workers_by_tier key 須為層級字串")
        try:
            tier_num = int(tier_str)
        except ValueError as exc:
            raise ValueError(
                f"economy_rules.workshop_standards.max_workers_by_tier 未知層級 {tier_str!r}"
            ) from exc
        ws_max_by_tier[tier_num] = parse_strict_int(
            val,
            field_name=f"workshop_standards.max_workers_by_tier.{tier_str}",
        )

    raw_wages = _require_mapping(labor, "wages_by_class", context="economy_rules.labor_and_housing")
    wages: dict[ResidentClass, Fraction] = {}
    for cls_str, val in raw_wages.items():
        cls = _parse_resident_class(cls_str, context="economy_rules.labor_and_housing.wages_by_class")
        wages[cls] = parse_exact_fraction(val, field_name=f"wages_by_class.{cls_str}")

    raw_rents = _require_mapping(labor, "rents_by_class", context="economy_rules.labor_and_housing")
    rents: dict[ResidentClass, Fraction] = {}
    for cls_str, val in raw_rents.items():
        cls = _parse_resident_class(cls_str, context="economy_rules.labor_and_housing.rents_by_class")
        rents[cls] = parse_exact_fraction(val, field_name=f"rents_by_class.{cls_str}")

    raw_ce = _require_mapping(raw, "city_expansion", context="economy_rules")
    raw_zone_scores = _require_mapping(
        raw_ce, "housing_zone_scores", context="economy_rules.city_expansion"
    )
    housing_zone_scores: dict[str, int] = {}
    for r_key, val in raw_zone_scores.items():
        if not isinstance(r_key, str) or not r_key.strip():
            raise ValueError("economy_rules.city_expansion.housing_zone_scores key 須為非空字串")
        housing_zone_scores[r_key] = parse_strict_int(
            val, field_name=f"city_expansion.housing_zone_scores.{r_key}"
        )

    raw_zone_ratios = _require_mapping(
        raw_ce, "housing_zone_vacant_ratios", context="economy_rules.city_expansion"
    )
    housing_zone_vacant_ratios: dict[str, Fraction] = {}
    for r_key, val in raw_zone_ratios.items():
        if not isinstance(r_key, str) or not r_key.strip():
            raise ValueError(
                "economy_rules.city_expansion.housing_zone_vacant_ratios key 須為非空字串"
            )
        housing_zone_vacant_ratios[r_key] = parse_exact_fraction(
            val, field_name=f"city_expansion.housing_zone_vacant_ratios.{r_key}"
        )

    raw_h_mats = _require_mapping(
        raw_ce, "housing_build_materials", context="economy_rules.city_expansion"
    )
    housing_build_materials: dict[str, Fraction] = {}
    for gid, val in raw_h_mats.items():
        if not isinstance(gid, str) or not gid.strip():
            raise ValueError(
                "economy_rules.city_expansion.housing_build_materials key 須為非空字串"
            )
        housing_build_materials[gid] = parse_exact_fraction(
            val, field_name=f"city_expansion.housing_build_materials.{gid}"
        )

    raw_ws_mats_by_tier = _require_mapping(
        raw_ce, "workshop_build_materials_by_tier", context="economy_rules.city_expansion"
    )
    workshop_build_materials_by_tier: dict[int, dict[str, Fraction]] = {}
    for tier_str, mats_obj in raw_ws_mats_by_tier.items():
        if not isinstance(tier_str, str) or not tier_str.strip():
            raise ValueError(
                "economy_rules.city_expansion.workshop_build_materials_by_tier key 須為層級字串"
            )
        try:
            tier_num = int(tier_str)
        except ValueError as exc:
            raise ValueError(
                "economy_rules.city_expansion.workshop_build_materials_by_tier "
                f"未知層級 {tier_str!r}"
            ) from exc
        if not isinstance(mats_obj, Mapping):
            raise ValueError(
                f"economy_rules.city_expansion.workshop_build_materials_by_tier.{tier_str}: 須為 JSON 物件"
            )
        t_mats: dict[str, Fraction] = {}
        for gid, val in mats_obj.items():
            if not isinstance(gid, str) or not gid.strip():
                raise ValueError(
                    f"city_expansion.workshop_build_materials_by_tier.{tier_str} key 須為非空字串"
                )
            t_mats[gid] = parse_exact_fraction(
                val,
                field_name=f"city_expansion.workshop_build_materials_by_tier.{tier_str}.{gid}",
            )
        workshop_build_materials_by_tier[tier_num] = t_mats

    workshop_cash_ratio_by_tier: dict[int, Fraction] | None = None
    raw_ws_cash_tiers = raw_ce.get(
        "workshop_construction_cash_cost_ratio_of_materials_by_tier"
    )
    if raw_ws_cash_tiers is not None:
        if not isinstance(raw_ws_cash_tiers, Mapping):
            raise ValueError(
                "economy_rules.city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier: "
                "須為 JSON 物件"
            )
        workshop_cash_ratio_by_tier = {}
        for tier_str, ratio_val in raw_ws_cash_tiers.items():
            if not isinstance(tier_str, str) or not tier_str.strip():
                raise ValueError(
                    "economy_rules.city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier "
                    "key 須為非空字串"
                )
            try:
                tier_num = int(tier_str)
            except ValueError as exc:
                raise ValueError(
                    "economy_rules.city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier "
                    f"未知層級 {tier_str!r}"
                ) from exc
            workshop_cash_ratio_by_tier[tier_num] = parse_exact_fraction(
                ratio_val,
                field_name=(
                    "city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier"
                    f".{tier_str}"
                ),
            )

    ce_rules = CityExpansionRulesData(
        enabled=parse_strict_bool(
            raw_ce.get("enabled"), field_name="city_expansion.enabled"
        ),
        decision_interval_days=parse_strict_int(
            raw_ce.get("decision_interval_days"),
            field_name="city_expansion.decision_interval_days",
        ),
        city_wallet_gate_enabled=parse_strict_bool(
            raw_ce.get("city_wallet_gate_enabled"),
            field_name="city_expansion.city_wallet_gate_enabled",
        ),
        initial_city_cash=parse_exact_fraction(
            raw_ce.get("initial_city_cash", "0"),
            field_name="city_expansion.initial_city_cash",
        ),
        city_wallet_safety_reserve=parse_exact_fraction(
            raw_ce.get("city_wallet_safety_reserve", "0"),
            field_name="city_expansion.city_wallet_safety_reserve",
        ),
        housing_standard_beds=parse_strict_int(
            raw_ce.get("housing_standard_beds"),
            field_name="city_expansion.housing_standard_beds",
        ),
        housing_zone_scores=housing_zone_scores,
        housing_zone_vacant_ratios=housing_zone_vacant_ratios,
        housing_occupancy_trigger_ratio=parse_exact_fraction(
            raw_ce.get("housing_occupancy_trigger_ratio"),
            field_name="city_expansion.housing_occupancy_trigger_ratio",
        ),
        housing_min_actual_occupancy_ratio=parse_exact_fraction(
            raw_ce.get("housing_min_actual_occupancy_ratio", "0"),
            field_name="city_expansion.housing_min_actual_occupancy_ratio",
        ),
        housing_lookahead_days=parse_strict_int(
            raw_ce.get("housing_lookahead_days"),
            field_name="city_expansion.housing_lookahead_days",
        ),
        housing_max_new_per_review=parse_strict_int(
            raw_ce.get("housing_max_new_per_review", 1),
            field_name="city_expansion.housing_max_new_per_review",
        ),
        city_safety_reserve_days=parse_exact_fraction(
            raw_ce.get("city_safety_reserve_days"),
            field_name="city_expansion.city_safety_reserve_days",
        ),
        player_safety_reserve_days=parse_exact_fraction(
            raw_ce.get("player_safety_reserve_days"),
            field_name="city_expansion.player_safety_reserve_days",
        ),
        buy_order_price_multiplier=parse_exact_fraction(
            raw_ce.get("buy_order_price_multiplier"),
            field_name="city_expansion.buy_order_price_multiplier",
        ),
        buy_order_market_premium_multiplier=parse_exact_fraction(
            raw_ce.get("buy_order_market_premium_multiplier", "0"),
            field_name="city_expansion.buy_order_market_premium_multiplier",
        ),
        housing_buy_order_priority_rank=parse_strict_int(
            raw_ce.get("housing_buy_order_priority_rank"),
            field_name="city_expansion.housing_buy_order_priority_rank",
        ),
        workshop_buy_order_priority_rank=parse_strict_int(
            raw_ce.get("workshop_buy_order_priority_rank"),
            field_name="city_expansion.workshop_buy_order_priority_rank",
        ),
        housing_build_days=parse_strict_int(
            raw_ce.get("housing_build_days"),
            field_name="city_expansion.housing_build_days",
        ),
        workshop_build_days=parse_strict_int(
            raw_ce.get("workshop_build_days"),
            field_name="city_expansion.workshop_build_days",
        ),
        construction_cash_cost_ratio_of_materials=parse_exact_fraction(
            raw_ce.get("construction_cash_cost_ratio_of_materials"),
            field_name="city_expansion.construction_cash_cost_ratio_of_materials",
        ),
        housing_build_materials=housing_build_materials,
        workshop_build_materials_by_tier=workshop_build_materials_by_tier,
        workshop_capacity_band_step=parse_exact_fraction(
            raw_ce.get("workshop_capacity_band_step"),
            field_name="city_expansion.workshop_capacity_band_step",
        ),
        workshop_expansion_cooldown_days=parse_strict_int(
            raw_ce.get("workshop_expansion_cooldown_days"),
            field_name="city_expansion.workshop_expansion_cooldown_days",
        ),
        workshop_hot_expansion_cooldown_days=parse_strict_int(
            raw_ce.get("workshop_hot_expansion_cooldown_days"),
            field_name="city_expansion.workshop_hot_expansion_cooldown_days",
        ),
        existing_workshop_min_occupancy_ratio=parse_exact_fraction(
            raw_ce.get("existing_workshop_min_occupancy_ratio"),
            field_name="city_expansion.existing_workshop_min_occupancy_ratio",
        ),
        signal_window_days=parse_strict_int(
            raw_ce.get("signal_window_days"),
            field_name="city_expansion.signal_window_days",
        ),
        high_price_ratio_of_base=parse_exact_fraction(
            raw_ce.get("high_price_ratio_of_base"),
            field_name="city_expansion.high_price_ratio_of_base",
        ),
        hot_shortage_price_ratio_of_base=parse_exact_fraction(
            raw_ce.get("hot_shortage_price_ratio_of_base"),
            field_name="city_expansion.hot_shortage_price_ratio_of_base",
        ),
        local_shortage_band_day_ratio=parse_exact_fraction(
            raw_ce.get("local_shortage_band_day_ratio"),
            field_name="city_expansion.local_shortage_band_day_ratio",
        ),
        local_tight_stock_days=parse_exact_fraction(
            raw_ce.get("local_tight_stock_days"),
            field_name="city_expansion.local_tight_stock_days",
        ),
        export_local_max_stock_days=parse_exact_fraction(
            raw_ce.get("export_local_max_stock_days"),
            field_name="city_expansion.export_local_max_stock_days",
        ),
        startup_zero_to_one_warmup_days=parse_strict_int(
            raw_ce.get("startup_zero_to_one_warmup_days"),
            field_name="city_expansion.startup_zero_to_one_warmup_days",
        ),
        intel_max_age_days=parse_strict_int(
            raw_ce.get("intel_max_age_days"),
            field_name="city_expansion.intel_max_age_days",
        ),
        external_shortage_port_ratio=parse_exact_fraction(
            raw_ce.get("external_shortage_port_ratio"),
            field_name="city_expansion.external_shortage_port_ratio",
        ),
        external_producer_glut_port_ratio=parse_exact_fraction(
            raw_ce.get("external_producer_glut_port_ratio"),
            field_name="city_expansion.external_producer_glut_port_ratio",
        ),
        external_priority_bonus_weight=parse_exact_fraction(
            raw_ce.get("external_priority_bonus_weight"),
            field_name="city_expansion.external_priority_bonus_weight",
        ),
        min_expansion_margin_ratio=parse_exact_fraction(
            raw_ce.get("min_expansion_margin_ratio"),
            field_name="city_expansion.min_expansion_margin_ratio",
        ),
        upgrade_base_lookahead_days=parse_strict_int(
            raw_ce.get("upgrade_base_lookahead_days"),
            field_name="city_expansion.upgrade_base_lookahead_days",
        ),
        upgrade_base_min_people=parse_strict_int(
            raw_ce.get("upgrade_base_min_people"),
            field_name="city_expansion.upgrade_base_min_people",
        ),
        workshop_post_start_grace_days=parse_strict_int(
            raw_ce.get("workshop_post_start_grace_days"),
            field_name="city_expansion.workshop_post_start_grace_days",
        ),
        workshop_severe_post_start_grace_days=parse_strict_int(
            raw_ce.get("workshop_severe_post_start_grace_days", raw_ce.get("workshop_post_start_grace_days")),
            field_name="city_expansion.workshop_severe_post_start_grace_days",
        ),
        workshop_mothball_cooldown_days=parse_strict_int(
            raw_ce.get("workshop_mothball_cooldown_days"),
            field_name="city_expansion.workshop_mothball_cooldown_days",
        ),
        loss_window_days=parse_strict_int(
            raw_ce.get("loss_window_days"),
            field_name="city_expansion.loss_window_days",
        ),
        loss_days_trigger=parse_strict_int(
            raw_ce.get("loss_days_trigger"),
            field_name="city_expansion.loss_days_trigger",
        ),
        severe_loss_margin_threshold=parse_exact_fraction(
            raw_ce.get("severe_loss_margin_threshold"),
            field_name="city_expansion.severe_loss_margin_threshold",
        ),
        severe_loss_days_trigger=parse_strict_int(
            raw_ce.get("severe_loss_days_trigger"),
            field_name="city_expansion.severe_loss_days_trigger",
        ),
        mothball_extreme_glut_stock_days=parse_exact_fraction(
            raw_ce.get("mothball_extreme_glut_stock_days"),
            field_name="city_expansion.mothball_extreme_glut_stock_days",
        ),
        workshop_reopen_cooldown_days=parse_strict_int(
            raw_ce.get("workshop_reopen_cooldown_days"),
            field_name="city_expansion.workshop_reopen_cooldown_days",
        ),
        workshop_t1_emergency_reopen_cooldown_days=parse_strict_int(
            raw_ce.get("workshop_t1_emergency_reopen_cooldown_days"),
            field_name="city_expansion.workshop_t1_emergency_reopen_cooldown_days",
        ),
        reopen_min_input_buffer_days=parse_exact_fraction(
            raw_ce.get("reopen_min_input_buffer_days"),
            field_name="city_expansion.reopen_min_input_buffer_days",
        ),
        reopen_local_max_stock_days=parse_exact_fraction(
            raw_ce.get("reopen_local_max_stock_days"),
            field_name="city_expansion.reopen_local_max_stock_days",
        ),
        reopen_export_max_stock_days=parse_exact_fraction(
            raw_ce.get("reopen_export_max_stock_days"),
            field_name="city_expansion.reopen_export_max_stock_days",
        ),
        ping_pong_window_days=parse_strict_int(
            raw_ce.get("ping_pong_window_days"),
            field_name="city_expansion.ping_pong_window_days",
        ),
        min_external_consumer_ports=parse_strict_int(
            raw_ce.get("min_external_consumer_ports", 1),
            field_name="city_expansion.min_external_consumer_ports",
        ),
        min_external_producer_ports=parse_strict_int(
            raw_ce.get("min_external_producer_ports", 1),
            field_name="city_expansion.min_external_producer_ports",
        ),
        separate_city_treasury_enabled=parse_strict_bool(
            raw_ce.get("separate_city_treasury_enabled", False),
            field_name="city_expansion.separate_city_treasury_enabled",
        ),
        housing_construction_cash_cost_ratio_of_materials=(
            parse_exact_fraction(
                raw_ce["housing_construction_cash_cost_ratio_of_materials"],
                field_name="city_expansion.housing_construction_cash_cost_ratio_of_materials",
            )
            if raw_ce.get("housing_construction_cash_cost_ratio_of_materials")
            is not None
            else None
        ),
        workshop_construction_cash_cost_ratio_of_materials_by_tier=workshop_cash_ratio_by_tier,
        workshop_cash_distress_stop_loss_enabled=parse_strict_bool(
            raw_ce.get("workshop_cash_distress_stop_loss_enabled", True),
            field_name="city_expansion.workshop_cash_distress_stop_loss_enabled",
        ),
        workshop_chronic_loss_bypass_glut_days=parse_strict_int(
            raw_ce.get("workshop_chronic_loss_bypass_glut_days", 14),
            field_name="city_expansion.workshop_chronic_loss_bypass_glut_days",
        ),
        lord_allow_higher_tier_workshops=parse_strict_bool(
            raw_ce.get("lord_allow_higher_tier_workshops", True),
            field_name="city_expansion.lord_allow_higher_tier_workshops",
        ),
        lord_fallback_housing_occupancy_ratio=(
            parse_exact_fraction(
                raw_ce["lord_fallback_housing_occupancy_ratio"],
                field_name="city_expansion.lord_fallback_housing_occupancy_ratio",
            )
            if raw_ce.get("lord_fallback_housing_occupancy_ratio") is not None
            else None
        ),
        excess_market_direct_buy_enabled=parse_strict_bool(
            raw_ce.get("excess_market_direct_buy_enabled", False),
            field_name="city_expansion.excess_market_direct_buy_enabled",
        ),
        excess_market_direct_buy_max_base_ratio=parse_exact_fraction(
            raw_ce.get("excess_market_direct_buy_max_base_ratio", "1.00"),
            field_name="city_expansion.excess_market_direct_buy_max_base_ratio",
        ),
        band4_glut_throttle_enabled=parse_strict_bool(
            raw_ce.get("band4_glut_throttle_enabled", False),
            field_name="city_expansion.band4_glut_throttle_enabled",
        ),
        band4_glut_throttle_trigger_stock_days=parse_strict_int(
            raw_ce.get("band4_glut_throttle_trigger_stock_days", 60),
            field_name="city_expansion.band4_glut_throttle_trigger_stock_days",
        ),
        band4_glut_throttle_recover_stock_days=parse_strict_int(
            raw_ce.get("band4_glut_throttle_recover_stock_days", 35),
            field_name="city_expansion.band4_glut_throttle_recover_stock_days",
        ),
        band4_glut_throttle_zero_consume_daily_output_mult=parse_strict_int(
            raw_ce.get("band4_glut_throttle_zero_consume_daily_output_mult", 60),
            field_name="city_expansion.band4_glut_throttle_zero_consume_daily_output_mult",
        ),
        band4_glut_throttle_output_rate_bps=parse_strict_int(
            raw_ce.get("band4_glut_throttle_output_rate_bps", 5000),
            field_name="city_expansion.band4_glut_throttle_output_rate_bps",
        ),
        band4_glut_exempt_goods=tuple(
            _require_list(raw_ce, "band4_glut_exempt_goods", context="city_expansion")
            if raw_ce.get("band4_glut_exempt_goods") is not None
            else ()
        ),
        price_floor_stop_bleed_enabled=parse_strict_bool(
            raw_ce.get("price_floor_stop_bleed_enabled", False),
            field_name="city_expansion.price_floor_stop_bleed_enabled",
        ),
        price_floor_stop_bleed_ratio_of_base=parse_exact_fraction(
            raw_ce.get("price_floor_stop_bleed_ratio_of_base", "0.35"),
            field_name="city_expansion.price_floor_stop_bleed_ratio_of_base",
        ),
        price_floor_stop_bleed_days_trigger=parse_strict_int(
            raw_ce.get("price_floor_stop_bleed_days_trigger", 10),
            field_name="city_expansion.price_floor_stop_bleed_days_trigger",
        ),
        price_floor_stop_bleed_min_stock_days=parse_exact_fraction(
            raw_ce.get("price_floor_stop_bleed_min_stock_days", "25"),
            field_name="city_expansion.price_floor_stop_bleed_min_stock_days",
        ),
        price_floor_stop_bleed_grace_days=parse_strict_int(
            raw_ce.get("price_floor_stop_bleed_grace_days", 14),
            field_name="city_expansion.price_floor_stop_bleed_grace_days",
        ),
        price_floor_stop_bleed_cooldown_days=parse_strict_int(
            raw_ce.get("price_floor_stop_bleed_cooldown_days", 14),
            field_name="city_expansion.price_floor_stop_bleed_cooldown_days",
        ),
        price_floor_reopen_min_price_ratio_of_base=parse_exact_fraction(
            raw_ce.get("price_floor_reopen_min_price_ratio_of_base", "0.55"),
            field_name="city_expansion.price_floor_reopen_min_price_ratio_of_base",
        ),
        workshop_rebuild_enabled=parse_strict_bool(
            raw_ce.get("workshop_rebuild_enabled", True),
            field_name="city_expansion.workshop_rebuild_enabled",
        ),
        workshop_rebuild_cash_cost_multiplier=parse_exact_fraction(
            raw_ce.get("workshop_rebuild_cash_cost_multiplier", "1.00"),
            field_name="city_expansion.workshop_rebuild_cash_cost_multiplier",
        ),
        workshop_rebuild_cooldown_days=parse_strict_int(
            raw_ce.get("workshop_rebuild_cooldown_days", 90),
            field_name="city_expansion.workshop_rebuild_cooldown_days",
        ),
        workshop_rebuild_loss_window_days=parse_strict_int(
            raw_ce.get("workshop_rebuild_loss_window_days", 30),
            field_name="city_expansion.workshop_rebuild_loss_window_days",
        ),
        workshop_rebuild_ai_material_buffer_multiplier=parse_exact_fraction(
            raw_ce.get("workshop_rebuild_ai_material_buffer_multiplier", "2.00"),
            field_name="city_expansion.workshop_rebuild_ai_material_buffer_multiplier",
        ),
        max_workshops_per_city=parse_strict_int(
            raw_ce.get("max_workshops_per_city", 38),
            field_name="city_expansion.max_workshops_per_city",
        ),
    )

    return EconomyRulesData(
        schema_version=schema_version,
        money_scale=parse_strict_int(precision.get("money_scale"), field_name="precision.money_scale"),
        qty_scale=parse_strict_int(precision.get("qty_scale"), field_name="precision.qty_scale"),
        ticks_per_day=parse_strict_int(time_sec.get("ticks_per_day"), field_name="time.ticks_per_day"),
        port_min_stay_ticks=parse_strict_int(
            time_sec.get("port_min_stay_ticks"), field_name="time.port_min_stay_ticks"
        ),
        zero_port_stay_without_cargo=parse_strict_bool(
            time_sec.get("zero_port_stay_without_cargo", False),
            field_name="time.zero_port_stay_without_cargo",
        ),
        min_voyage_ticks=parse_strict_int(
            time_sec.get("min_voyage_ticks"), field_name="time.min_voyage_ticks"
        ),
        default_trade_tax_rate=parse_exact_fraction(
            tax.get("default_trade_tax_rate"), field_name="tax.default_trade_tax_rate"
        ),
        city_trade_tax_share=parse_exact_fraction(
            tax.get("city_trade_tax_share", "0"),
            field_name="tax.city_trade_tax_share",
        ),
        band0_width_days=parse_exact_fraction(
            pricing.get("band0_width_days"), field_name="pricing.band0_width_days"
        ),
        band1_width_days=parse_exact_fraction(
            pricing.get("band1_width_days"), field_name="pricing.band1_width_days"
        ),
        band2_base_width_days=parse_exact_fraction(
            pricing.get("band2_base_width_days"), field_name="pricing.band2_base_width_days"
        ),
        specialty_band2_multiplier=parse_exact_fraction(
            pricing.get("specialty_band2_multiplier"), field_name="pricing.specialty_band2_multiplier"
        ),
        band2_half_swing_ratio=parse_exact_fraction(
            pricing.get("band2_half_swing_ratio"), field_name="pricing.band2_half_swing_ratio"
        ),
        band1_swing_ratio=parse_exact_fraction(
            pricing.get("band1_swing_ratio"), field_name="pricing.band1_swing_ratio"
        ),
        default_floor_ratio_of_base=parse_exact_fraction(
            pricing.get("default_floor_ratio_of_base"), field_name="pricing.default_floor_ratio_of_base"
        ),
        default_ceiling_ratio_of_base=parse_exact_fraction(
            pricing.get("default_ceiling_ratio_of_base"), field_name="pricing.default_ceiling_ratio_of_base"
        ),
        inactive_city_workshop_demand_weight=parse_exact_fraction(
            pricing.get("inactive_city_workshop_demand_weight"),
            field_name="pricing.inactive_city_workshop_demand_weight",
        ),
        local_production_reference_weight=parse_exact_fraction(
            pricing.get("local_production_reference_weight", "0"),
            field_name="pricing.local_production_reference_weight",
        ),
        inactive_city_workshop_production_weight=parse_exact_fraction(
            pricing.get("inactive_city_workshop_production_weight", "0"),
            field_name="pricing.inactive_city_workshop_production_weight",
        ),
        active_city_workshop_min_reference_ratio=parse_exact_fraction(
            pricing.get("active_city_workshop_min_reference_ratio", "0"),
            field_name="pricing.active_city_workshop_min_reference_ratio",
        ),
        min_processing_base_margin_ratio=parse_exact_fraction(
            pricing.get("min_processing_base_margin_ratio", "0"),
            field_name="pricing.min_processing_base_margin_ratio",
        ),
        min_reference_rates_by_good={
            gid: parse_exact_fraction(
                val, field_name=f"pricing.min_reference_rates_by_good.{gid}"
            )
            for gid, val in _require_mapping(
                pricing, "min_reference_rates_by_good", context="pricing"
            ).items()
            if (isinstance(gid, str) and gid.strip())
            or (_ for _ in ()).throw(
                ValueError(f"pricing.min_reference_rates_by_good: 貨物編號不可為空 ({gid!r})")
            )
        }
        if pricing.get("min_reference_rates_by_good") is not None
        else {},
        labor_per_employable_resident=parse_strict_int(
            labor.get("labor_per_employable_resident"),
            field_name="labor_and_housing.labor_per_employable_resident",
        ),
        wages_by_class=wages,
        rents_by_class=rents,
        sat_max=parse_exact_fraction(sat.get("sat_max"), field_name="satisfaction.sat_max"),
        base_cap=parse_exact_fraction(sat.get("base_cap"), field_name="satisfaction.base_cap"),
        migration_threshold=parse_exact_fraction(
            sat.get("migration_threshold"), field_name="satisfaction.migration_threshold"
        ),
        leave_threshold=parse_exact_fraction(
            sat.get("leave_threshold"), field_name="satisfaction.leave_threshold"
        ),
        rich_demote_threshold=parse_exact_fraction(
            sat.get("rich_demote_threshold"), field_name="satisfaction.rich_demote_threshold"
        ),
        rise_step=parse_exact_fraction(sat.get("rise_step"), field_name="satisfaction.rise_step"),
        fall_step=parse_exact_fraction(sat.get("fall_step"), field_name="satisfaction.fall_step"),
        shortage_min_speed_ratio=parse_exact_fraction(
            sat.get("shortage_min_speed_ratio"), field_name="satisfaction.shortage_min_speed_ratio"
        ),
        daily_upgrade_rate_cap=parse_exact_fraction(
            pop_flow.get("daily_upgrade_rate_cap"), field_name="population_flow.daily_upgrade_rate_cap"
        ),
        daily_unemployed_demote_ratio=parse_exact_fraction(
            pop_flow.get("daily_unemployed_demote_ratio"),
            field_name="population_flow.daily_unemployed_demote_ratio",
        ),
        migration_speed_per_point=parse_exact_fraction(
            pop_flow.get("migration_speed_per_point"),
            field_name="population_flow.migration_speed_per_point",
        ),
        unemployed_poor_migration_threshold=parse_strict_int(
            pop_flow.get("unemployed_poor_migration_threshold"),
            field_name="population_flow.unemployed_poor_migration_threshold",
        ),
        leave_speed_per_point=parse_exact_fraction(
            pop_flow.get("leave_speed_per_point"), field_name="population_flow.leave_speed_per_point"
        ),
        rich_demote_speed_per_point=parse_exact_fraction(
            pop_flow.get("rich_demote_speed_per_point"),
            field_name="population_flow.rich_demote_speed_per_point",
        ),
        poor_floor_vacancy_ratio=parse_exact_fraction(
            pop_flow.get("poor_floor_vacancy_ratio"),
            field_name="population_flow.poor_floor_vacancy_ratio",
        ),
        mothballed_poor_floor_weight=parse_exact_fraction(
            pop_flow.get("mothballed_poor_floor_weight", "0"),
            field_name="population_flow.mothballed_poor_floor_weight",
        ),
        rich_inherit_elite_consumer_quorum=parse_strict_bool(
            sat.get("rich_inherit_elite_consumer_quorum", False),
            field_name="satisfaction.rich_inherit_elite_consumer_quorum",
        ),
        rich_can_leave_city_directly=parse_strict_bool(
            pop_flow.get("rich_can_leave_city_directly", True),
            field_name="population_flow.rich_can_leave_city_directly",
        ),
        elite_t2_quorum_promote=parse_strict_int(
            sat.get("elite_t2_quorum_promote", 3),
            field_name="satisfaction.elite_t2_quorum_promote",
        ),
        elite_t2_quorum_hold=parse_strict_int(
            sat.get("elite_t2_quorum_hold", 2),
            field_name="satisfaction.elite_t2_quorum_hold",
        ),
        elite_t2_hold_cap=parse_exact_fraction(
            sat.get("elite_t2_hold_cap", "75"),
            field_name="satisfaction.elite_t2_hold_cap",
        ),
        rich_t2_quorum_promote=parse_strict_int(
            sat.get("rich_t2_quorum_promote", 3),
            field_name="satisfaction.rich_t2_quorum_promote",
        ),
        rich_t2_quorum_hold=parse_strict_int(
            sat.get("rich_t2_quorum_hold", 2),
            field_name="satisfaction.rich_t2_quorum_hold",
        ),
        rich_t3_quorum_promote=parse_strict_int(
            sat.get("rich_t3_quorum_promote", 2),
            field_name="satisfaction.rich_t3_quorum_promote",
        ),
        rich_t3_quorum_hold=parse_strict_int(
            sat.get("rich_t3_quorum_hold", 1),
            field_name="satisfaction.rich_t3_quorum_hold",
        ),
        rich_hold_cap=parse_exact_fraction(
            sat.get("rich_hold_cap", "65"),
            field_name="satisfaction.rich_hold_cap",
        ),
        quorum_item_penalty=parse_exact_fraction(
            sat.get("quorum_item_penalty", "3"),
            field_name="satisfaction.quorum_item_penalty",
        ),
        upgrade_rate_poor_to_middle=parse_exact_fraction(
            (pop_flow.get("upgrade_rates_by_class") or {}).get("poor", "0.008"),
            field_name="population_flow.upgrade_rates_by_class.poor",
        ),
        upgrade_rate_middle_to_elite=parse_exact_fraction(
            (pop_flow.get("upgrade_rates_by_class") or {}).get("middle", "0.004"),
            field_name="population_flow.upgrade_rates_by_class.middle",
        ),
        upgrade_rate_elite_to_rich=parse_exact_fraction(
            (pop_flow.get("upgrade_rates_by_class") or {}).get("elite", "0.003"),
            field_name="population_flow.upgrade_rates_by_class.elite",
        ),
        max_middle_ratio=parse_exact_fraction(
            pop_flow.get("max_middle_ratio", "0.30"),
            field_name="population_flow.max_middle_ratio",
        ),
        max_non_poor_ratio=parse_exact_fraction(
            pop_flow.get("max_non_poor_ratio", "0.60"),
            field_name="population_flow.max_non_poor_ratio",
        ),
        max_elite_ratio=parse_exact_fraction(
            pop_flow.get("max_elite_ratio", "0.20"),
            field_name="population_flow.max_elite_ratio",
        ),
        max_elite_plus_rich_ratio=parse_exact_fraction(
            pop_flow.get("max_elite_plus_rich_ratio", "0.30"),
            field_name="population_flow.max_elite_plus_rich_ratio",
        ),
        max_rich_ratio=parse_exact_fraction(
            pop_flow.get("max_rich_ratio", "0.10"),
            field_name="population_flow.max_rich_ratio",
        ),
        rich_promotion_requires_labor_surplus=parse_strict_bool(
            pop_flow.get("rich_promotion_requires_labor_surplus", True),
            field_name="population_flow.rich_promotion_requires_labor_surplus",
        ),
        trader_allow_negative_buy=parse_strict_bool(
            trader.get("allow_negative_buy"), field_name="trader_ai.allow_negative_buy"
        ),
        trader_min_dispatch_profit=parse_exact_fraction(
            trader.get("min_dispatch_profit"), field_name="trader_ai.min_dispatch_profit"
        ),
        trader_min_dispatch_roi=parse_exact_fraction(
            trader.get("min_dispatch_roi"), field_name="trader_ai.min_dispatch_roi"
        ),
        trader_idle_recheck_ticks=parse_strict_int(
            trader.get("idle_recheck_ticks"), field_name="trader_ai.idle_recheck_ticks"
        ),
        trader_hop_discount_step=parse_exact_fraction(
            trader.get("hop_discount_step"), field_name="trader_ai.hop_discount_step"
        ),
        trader_min_discount_floor_ratio=parse_exact_fraction(
            trader.get("min_discount_floor_ratio"),
            field_name="trader_ai.min_discount_floor_ratio",
        ),
        trader_max_cargo_hops=parse_strict_int(
            trader.get("max_cargo_hops"), field_name="trader_ai.max_cargo_hops"
        ),
        trader_max_cargo_hold_ticks=parse_strict_int(
            trader.get("max_cargo_hold_ticks"), field_name="trader_ai.max_cargo_hold_ticks"
        ),
        trader_initial_stagger_max_ticks=parse_strict_int(
            trader.get("initial_stagger_max_ticks"),
            field_name="trader_ai.initial_stagger_max_ticks",
        ),
        trader_initial_stagger_seed=parse_strict_int(
            trader.get("initial_stagger_seed"), field_name="trader_ai.initial_stagger_seed"
        ),
        trader_startup_capital_safety_multiplier=parse_exact_fraction(
            trader.get("startup_capital_safety_multiplier"),
            field_name="trader_ai.startup_capital_safety_multiplier",
        ),
        trader_startup_capital_min_whole=parse_strict_int(
            trader.get("startup_capital_min_whole"),
            field_name="trader_ai.startup_capital_min_whole",
        ),
        trader_startup_capital_round_step_whole=parse_strict_int(
            trader.get("startup_capital_round_step_whole"),
            field_name="trader_ai.startup_capital_round_step_whole",
        ),
        trader_include_port_stay_in_score=parse_strict_bool(
            trader.get("include_port_stay_in_score"),
            field_name="trader_ai.include_port_stay_in_score",
        ),
        trader_compare_empty_reposition_against_local=parse_strict_bool(
            trader.get("compare_empty_reposition_against_local"),
            field_name="trader_ai.compare_empty_reposition_against_local",
        ),
        trader_in_transit_cargo_discount_ratio=parse_exact_fraction(
            trader.get("in_transit_cargo_discount_ratio"),
            field_name="trader_ai.in_transit_cargo_discount_ratio",
        ),
        trader_planned_return_reservation_ratio=parse_exact_fraction(
            trader.get("planned_return_reservation_ratio"),
            field_name="trader_ai.planned_return_reservation_ratio",
        ),
        trader_home_port_return_priority_multiplier=parse_exact_fraction(
            trader.get("home_port_return_priority_multiplier"),
            field_name="trader_ai.home_port_return_priority_multiplier",
        ),
        trader_home_port_max_away_hops=parse_strict_int(
            trader.get("home_port_max_away_hops"),
            field_name="trader_ai.home_port_max_away_hops",
        ),
        trader_allow_reposition_piggyback_cargo=parse_strict_bool(
            trader.get("allow_reposition_piggyback_cargo"),
            field_name="trader_ai.allow_reposition_piggyback_cargo",
        ),
        trader_empty_reposition_vs_local_min_ratio=parse_exact_fraction(
            trader.get("empty_reposition_vs_local_min_ratio"),
            field_name="trader_ai.empty_reposition_vs_local_min_ratio",
        ),
        trader_reposition_origin_reservation_ratio=parse_exact_fraction(
            trader.get("reposition_origin_reservation_ratio"),
            field_name="trader_ai.reposition_origin_reservation_ratio",
        ),
        trader_voyage_consumption_projection_ratio=parse_exact_fraction(
            trader.get("voyage_consumption_projection_ratio"),
            field_name="trader_ai.voyage_consumption_projection_ratio",
        ),
        city_expansion=ce_rules,
        standard_workshop_max_workers_by_tier=ws_max_by_tier,
        default_good_cargo_space=parse_exact_fraction(
            shipping.get("default_good_cargo_space"),
            field_name="shipping.default_good_cargo_space",
        ),
        sailor_wage_per_day=parse_exact_fraction(
            shipping.get("sailor_wage_per_day"),
            field_name="shipping.sailor_wage_per_day",
        ),
        trader_fleet_expansion=_parse_fleet_expansion_rules(
            trader.get("fleet_expansion")
        ),
        trader_same_owner_reservation_only=parse_strict_bool(
            trader.get("same_owner_reservation_only", False),
            field_name="trader_ai.same_owner_reservation_only",
        ),
        trader_enable_freshness_risk_discount=parse_strict_bool(
            trader.get("enable_freshness_risk_discount", False),
            field_name="trader_ai.enable_freshness_risk_discount",
        ),
        trader_freshness_discount_horizon_days=parse_strict_int(
            trader.get("freshness_discount_horizon_days", 30),
            field_name="trader_ai.freshness_discount_horizon_days",
        ),
        trader_freshness_min_confidence_ratio=parse_exact_fraction(
            trader.get("freshness_min_confidence_ratio", "0.70"),
            field_name="trader_ai.freshness_min_confidence_ratio",
        ),
        trader_enable_top_k_route_dispersion=parse_strict_bool(
            trader.get("enable_top_k_route_dispersion", False),
            field_name="trader_ai.enable_top_k_route_dispersion",
        ),
        trader_dispersion_top_k=parse_strict_int(
            trader.get("dispersion_top_k", 3),
            field_name="trader_ai.dispersion_top_k",
        ),
        trader_dispersion_score_min_ratio=parse_exact_fraction(
            trader.get("dispersion_score_min_ratio", "0.88"),
            field_name="trader_ai.dispersion_score_min_ratio",
        ),
        trader_enable_home_port_preventive_restock=parse_strict_bool(
            trader.get("enable_home_port_preventive_restock", False),
            field_name="trader_ai.enable_home_port_preventive_restock",
        ),
        trader_preventive_restock_low_stock_days=parse_exact_fraction(
            trader.get("preventive_restock_low_stock_days", "15"),
            field_name="trader_ai.preventive_restock_low_stock_days",
        ),
        trader_preventive_restock_priority_multiplier=parse_exact_fraction(
            trader.get("preventive_restock_priority_multiplier", "1.5"),
            field_name="trader_ai.preventive_restock_priority_multiplier",
        ),
        trader_stop_loss_local_small_cargo_ratio=parse_exact_fraction(
            trader.get("stop_loss_local_small_cargo_ratio", "0.15"),
            field_name="trader_ai.stop_loss_local_small_cargo_ratio",
        ),
        trader_stop_loss_relocation_require_gain_above_wages=parse_strict_bool(
            trader.get("stop_loss_relocation_require_gain_above_wages", True),
            field_name="trader_ai.stop_loss_relocation_require_gain_above_wages",
        ),
        trader_stop_loss_max_relocation_voyage_ticks=parse_strict_int(
            trader.get("stop_loss_max_relocation_voyage_ticks", 120),
            field_name="trader_ai.stop_loss_max_relocation_voyage_ticks",
        ),
        trader_stop_loss_dust_clear_ratio=parse_exact_fraction(
            trader.get("stop_loss_dust_clear_ratio", "0"),
            field_name="trader_ai.stop_loss_dust_clear_ratio",
        ),
        trader_shipbuilding_ordnance_urgent_priority_mult=parse_exact_fraction(
            trader.get("shipbuilding_ordnance_urgent_priority_mult", "1"),
            field_name="trader_ai.shipbuilding_ordnance_urgent_priority_mult",
        ),
        trader_band4_glut_export_priority_mult=parse_exact_fraction(
            trader.get("band4_glut_export_priority_mult", "1"),
            field_name="trader_ai.band4_glut_export_priority_mult",
        ),
        warehouse_keeper_default_max_stock_cap=(
            parse_strict_int(
                raw["warehouse_keeper"].get("default_max_stock_cap", 0),
                field_name="warehouse_keeper.default_max_stock_cap",
            )
            if isinstance(raw.get("warehouse_keeper"), Mapping)
            else 0
        ),
        steward_normal_message_auto_archive_days=(
            parse_strict_int(
                raw["steward_comms"].get("normal_message_auto_archive_days", 15),
                field_name="steward_comms.normal_message_auto_archive_days",
            )
            if isinstance(raw.get("steward_comms"), Mapping)
            else 15
        ),
        broker_intel=_parse_broker_intel_rules(raw.get("broker_intel")),
        trader_advisor=_parse_trader_advisor_rules(raw.get("trader_advisor")),
        hull_wear_repair=_parse_hull_wear_repair_rules(raw.get("hull_wear_repair")),
        harbor_lighterage=_parse_harbor_lighterage_rules(raw.get("harbor_lighterage")),
        shipbuilding=_parse_shipbuilding_rules(raw.get("shipbuilding")),
        land_rent=_parse_land_rent_rules(raw.get("land_rent")),
        maritime_network_raw=raw.get("maritime_network"),
        polity_governance_raw=raw.get("polity_governance"),
        official_procurement_raw=raw.get("official_procurement"),
        port_projects_raw=raw.get("port_projects"),
        tavern_raw=raw.get("tavern"),
        naval_combat_raw=raw.get("naval_combat"),
        pirate_director_raw=raw.get("pirate_director"),
        official_staple_service_raw=_parse_check_official_staple_commercial(
            raw.get("official_staple_service")
        ),
        rival_tycoon_raw=raw.get("rival_tycoon"),
        property_acquisition_raw=raw.get("property_acquisition"),
        emergency_relief_raw=raw.get("emergency_relief"),
        warehouse_keeper_raw=raw.get("warehouse_keeper"),
        steward_comms_raw=raw.get("steward_comms"),
        market_share_titles=(
            parse_market_share_titles_config(raw.get("market_share_titles"))
            if raw.get("market_share_titles") is not None
            else None
        ),
        auto_route=_parse_auto_route_rules(raw.get("auto_route")),
        trader_ai_perf=_parse_trader_ai_perf_rules(raw.get("trader_ai_perf")),
        save_retention=_parse_save_retention_rules(raw.get("save_retention")),
    )


def _parse_check_official_staple_commercial(raw_os: Any) -> Mapping[str, Any] | None:
    if raw_os is None:
        return None
    if not isinstance(raw_os, Mapping):
        raise ValueError("rules.official_staple_service 須為 JSON 物件")
    for fk in (
        "commercial_emergency_stock_days",
        "commercial_emergency_target_stock_days",
        "commercial_origin_min_reserve_days",
    ):
        if fk in raw_os:
            parse_exact_fraction(raw_os[fk], field_name=f"rules.official_staple_service.{fk}")
    if "commercial_route_cooldown_ticks" in raw_os:
        parse_strict_int(
            raw_os["commercial_route_cooldown_ticks"],
            field_name="rules.official_staple_service.commercial_route_cooldown_ticks",
        )
    return raw_os


def _parse_trader_ai_perf_rules(raw_tp: Any) -> TraderAIPerfRulesData | None:
    if raw_tp is None:
        return None
    if not isinstance(raw_tp, Mapping):
        raise ValueError("trader_ai_perf 須為 JSON 物件")

    def _req_bool(key: str) -> bool:
        if key not in raw_tp:
            raise ValueError(f"trader_ai_perf 缺少必填參數: {key}")
        return parse_strict_bool(raw_tp[key], field_name=f"trader_ai_perf.{key}")

    def _req_int(key: str) -> int:
        if key not in raw_tp:
            raise ValueError(f"trader_ai_perf 缺少必填參數: {key}")
        return parse_strict_int(raw_tp[key], field_name=f"trader_ai_perf.{key}")

    return TraderAIPerfRulesData(
        enabled=_req_bool("enabled"),
        idle_replan_cooldown_hours=_req_int("idle_replan_cooldown_hours"),
        advisor_replan_interval_days=_req_int("advisor_replan_interval_days"),
        max_fleet_evals_per_tick=_req_int("max_fleet_evals_per_tick"),
        enable_tick_intel_cache=_req_bool("enable_tick_intel_cache"),
        enable_fast_candidate_pruning=_req_bool("enable_fast_candidate_pruning"),
    )


def _parse_save_retention_rules(raw_sr: Any) -> SaveRetentionRulesData | None:
    if raw_sr is None:
        return None
    if not isinstance(raw_sr, Mapping):
        raise ValueError("save_retention 須為 JSON 物件")

    def _req_int(key: str) -> int:
        if key not in raw_sr:
            raise ValueError(f"save_retention 缺少必填參數: {key}")
        return parse_strict_int(raw_sr[key], field_name=f"save_retention.{key}")

    return SaveRetentionRulesData(
        ledger_retain_days=_req_int("ledger_retain_days"),
        city_expansion_max_events=_req_int("city_expansion_max_events"),
        broker_macro_history_max_days=_req_int("broker_macro_history_max_days"),
    )


def _parse_auto_route_rules(raw_ar: Any) -> AutoRouteRulesData | None:
    if raw_ar is None:
        return None
    if not isinstance(raw_ar, Mapping):
        raise ValueError("auto_route 須為 JSON 物件")

    def _req_int(key: str) -> int:
        if key not in raw_ar:
            raise ValueError(f"auto_route 缺少必填參數: {key}")
        return parse_strict_int(raw_ar[key], field_name=f"auto_route.{key}")

    return AutoRouteRulesData(
        smart_hold_buffer_pct=_req_int("smart_hold_buffer_pct"),
        smart_hold_min_stop_share_pct=_req_int("smart_hold_min_stop_share_pct"),
        workshop_keep_safety_days=_req_int("workshop_keep_safety_days"),
        workshop_unload_target_days=_req_int("workshop_unload_target_days"),
        transit_warehouse_default_target_qty=_req_int("transit_warehouse_default_target_qty"),
        market_demand_horizon_pad_days=_req_int("market_demand_horizon_pad_days"),
        market_sell_max_consumption_days=_req_int("market_sell_max_consumption_days"),
        unexplored_port_fallback_demand_qty=_req_int("unexplored_port_fallback_demand_qty"),
        smart_hold_max_reserve_pct=_req_int("smart_hold_max_reserve_pct"),
        sell_hold_for_better_port_min_gain_bps=_req_int("sell_hold_for_better_port_min_gain_bps"),
        sell_hold_lookahead_max_stops=_req_int("sell_hold_lookahead_max_stops"),
        buy_min_profit_margin_bps=_req_int("buy_min_profit_margin_bps"),
    )


def _parse_land_rent_rules(raw_lr: Any) -> LandRentRulesData | None:
    if raw_lr is None:
        return None
    if not isinstance(raw_lr, Mapping):
        raise ValueError("land_rent 須為 JSON 物件")
    enabled = parse_strict_bool(
        raw_lr.get("enabled", False),
        field_name="land_rent.enabled",
    )
    raw_h = _require_mapping(raw_lr, "housing_daily_by_zone", context="land_rent")
    housing_daily: dict[str, Fraction] = {}
    for z_key, val in raw_h.items():
        if not isinstance(z_key, str) or not z_key.strip():
            raise ValueError("land_rent.housing_daily_by_zone key 須為非空字串")
        housing_daily[z_key] = parse_exact_fraction(
            val, field_name=f"land_rent.housing_daily_by_zone.{z_key}"
        )
    raw_w = _require_mapping(raw_lr, "workshop_daily_by_tier", context="land_rent")
    workshop_daily: dict[int, Fraction] = {}
    for t_str, val in raw_w.items():
        if not isinstance(t_str, str) or not t_str.strip():
            raise ValueError("land_rent.workshop_daily_by_tier key 須為層級字串")
        try:
            t_num = int(t_str)
        except ValueError as exc:
            raise ValueError(
                f"land_rent.workshop_daily_by_tier 未知層級 {t_str!r}"
            ) from exc
        workshop_daily[t_num] = parse_exact_fraction(
            val, field_name=f"land_rent.workshop_daily_by_tier.{t_str}"
        )
    return LandRentRulesData(
        enabled=enabled,
        housing_daily_by_zone=housing_daily,
        workshop_daily_by_tier=workshop_daily,
    )


def _parse_broker_intel_rules(raw_bi: Any) -> BrokerIntelRulesData | None:
    if raw_bi is None:
        return None
    if not isinstance(raw_bi, Mapping):
        raise ValueError("broker_intel 須為 JSON 物件")
    return BrokerIntelRulesData(
        enabled=parse_strict_bool(
            raw_bi.get("enabled"),
            field_name="broker_intel.enabled",
        ),
        seed_initial_world_snapshots=parse_strict_bool(
            raw_bi.get("seed_initial_world_snapshots"),
            field_name="broker_intel.seed_initial_world_snapshots",
        ),
        reversion_horizon_days=parse_strict_int(
            raw_bi.get("reversion_horizon_days"),
            field_name="broker_intel.reversion_horizon_days",
        ),
        stale_specialty_target_days=parse_exact_fraction(
            raw_bi.get("stale_specialty_target_days"),
            field_name="broker_intel.stale_specialty_target_days",
        ),
        stale_non_specialty_target_days=parse_exact_fraction(
            raw_bi.get("stale_non_specialty_target_days"),
            field_name="broker_intel.stale_non_specialty_target_days",
        ),
        unknown_port_fallback_daily_demand=parse_exact_fraction(
            raw_bi.get("unknown_port_fallback_daily_demand"),
            field_name="broker_intel.unknown_port_fallback_daily_demand",
        ),
        global_broadcast_buy_orders=parse_strict_bool(
            raw_bi.get("global_broadcast_buy_orders"),
            field_name="broker_intel.global_broadcast_buy_orders",
        ),
        enable_local_departure_chalkboard=parse_strict_bool(
            raw_bi.get("enable_local_departure_chalkboard", False),
            field_name="broker_intel.enable_local_departure_chalkboard",
        ),
        local_departure_projection_weight=parse_exact_fraction(
            raw_bi.get("local_departure_projection_weight", "0.75"),
            field_name="broker_intel.local_departure_projection_weight",
        ),
        local_departure_horizon_days=parse_strict_int(
            raw_bi.get("local_departure_horizon_days", 7),
            field_name="broker_intel.local_departure_horizon_days",
        ),
        macro_stats_short_window_days=parse_strict_int(
            raw_bi.get("macro_stats_short_window_days", 30),
            field_name="broker_intel.macro_stats_short_window_days",
        ),
        macro_stats_long_window_days=parse_strict_int(
            raw_bi.get("macro_stats_long_window_days", 360),
            field_name="broker_intel.macro_stats_long_window_days",
        ),
        macro_stats_stale_age_days=parse_strict_int(
            raw_bi.get("macro_stats_stale_age_days", 15),
            field_name="broker_intel.macro_stats_stale_age_days",
        ),
    )


def _parse_archetype_fraction_map(
    raw_map: Any, *, field_name: str
) -> dict[MerchantArchetype, Fraction]:
    if not isinstance(raw_map, Mapping):
        raise ValueError(f"{field_name} 須為 JSON 物件")
    expected_keys = {arch.value for arch in MerchantArchetype}
    actual_keys = set(raw_map.keys())
    if actual_keys != expected_keys:
        raise ValueError(
            f"{field_name} 須包含完整流派鍵 {sorted(expected_keys)}，實得 {sorted(actual_keys)}"
        )
    return {
        arch: parse_exact_fraction(
            raw_map.get(arch.value), field_name=f"{field_name}.{arch.value}"
        )
        for arch in MerchantArchetype
    }


def _parse_trader_advisor_rules(raw_ta: Any) -> TraderAdvisorRulesData | None:
    if raw_ta is None:
        return None
    if not isinstance(raw_ta, Mapping):
        raise ValueError("trader_advisor 須為 JSON 物件")
    return TraderAdvisorRulesData(
        enabled=parse_strict_bool(
            raw_ta.get("enabled"), field_name="trader_advisor.enabled"
        ),
        enable_liner_loops=parse_strict_bool(
            raw_ta.get("enable_liner_loops"),
            field_name="trader_advisor.enable_liner_loops",
        ),
        enable_archetypes=parse_strict_bool(
            raw_ta.get("enable_archetypes"),
            field_name="trader_advisor.enable_archetypes",
        ),
        enable_burn_memory=parse_strict_bool(
            raw_ta.get("enable_burn_memory"),
            field_name="trader_advisor.enable_burn_memory",
        ),
        enable_staple_feeder_bonus=parse_strict_bool(
            raw_ta.get("enable_staple_feeder_bonus"),
            field_name="trader_advisor.enable_staple_feeder_bonus",
        ),
        enable_mandate_hysteresis=parse_strict_bool(
            raw_ta.get("enable_mandate_hysteresis"),
            field_name="trader_advisor.enable_mandate_hysteresis",
        ),
        enable_liner_circuit_breaker=parse_strict_bool(
            raw_ta.get("enable_liner_circuit_breaker"),
            field_name="trader_advisor.enable_liner_circuit_breaker",
        ),
        review_interval_days=parse_strict_int(
            raw_ta.get("review_interval_days"),
            field_name="trader_advisor.review_interval_days",
        ),
        mandate_switch_hysteresis_ratio=parse_exact_fraction(
            raw_ta.get("mandate_switch_hysteresis_ratio"),
            field_name="trader_advisor.mandate_switch_hysteresis_ratio",
        ),
        emergency_replan_cooldown_days=parse_strict_int(
            raw_ta.get("emergency_replan_cooldown_days"),
            field_name="trader_advisor.emergency_replan_cooldown_days",
        ),
        broken_loop_replan_delay_ticks=parse_strict_int(
            raw_ta.get("broken_loop_replan_delay_ticks"),
            field_name="trader_advisor.broken_loop_replan_delay_ticks",
        ),
        broken_consecutive_unprofitable_legs=parse_strict_int(
            raw_ta.get("broken_consecutive_unprofitable_legs"),
            field_name="trader_advisor.broken_consecutive_unprofitable_legs",
        ),
        roamer_exact_shortlist_size=parse_strict_int(
            raw_ta.get("roamer_exact_shortlist_size"),
            field_name="trader_advisor.roamer_exact_shortlist_size",
        ),
        distance_exponent_by_archetype=_parse_archetype_fraction_map(
            raw_ta.get("distance_exponent_by_archetype"),
            field_name="trader_advisor.distance_exponent_by_archetype",
        ),
        staple_score_multiplier_by_archetype=_parse_archetype_fraction_map(
            raw_ta.get("staple_score_multiplier_by_archetype"),
            field_name="trader_advisor.staple_score_multiplier_by_archetype",
        ),
        trunk_specialty_multiplier_by_archetype=_parse_archetype_fraction_map(
            raw_ta.get("trunk_specialty_multiplier_by_archetype"),
            field_name="trader_advisor.trunk_specialty_multiplier_by_archetype",
        ),
        urgent_shortage_multiplier_by_archetype=_parse_archetype_fraction_map(
            raw_ta.get("urgent_shortage_multiplier_by_archetype"),
            field_name="trader_advisor.urgent_shortage_multiplier_by_archetype",
        ),
        staple_feeder_low_stock_days=parse_exact_fraction(
            raw_ta.get("staple_feeder_low_stock_days"),
            field_name="trader_advisor.staple_feeder_low_stock_days",
        ),
        home_staple_deficit_stock_days=parse_exact_fraction(
            raw_ta.get("home_staple_deficit_stock_days"),
            field_name="trader_advisor.home_staple_deficit_stock_days",
        ),
        home_staple_recovery_stock_days=parse_exact_fraction(
            raw_ta.get("home_staple_recovery_stock_days"),
            field_name="trader_advisor.home_staple_recovery_stock_days",
        ),
        home_staple_self_rescue_bonus=parse_exact_fraction(
            raw_ta.get("home_staple_self_rescue_bonus"),
            field_name="trader_advisor.home_staple_self_rescue_bonus",
        ),
        staple_feeder_bonus_multiplier=parse_exact_fraction(
            raw_ta.get("staple_feeder_bonus_multiplier"),
            field_name="trader_advisor.staple_feeder_bonus_multiplier",
        ),
        max_triangle_loops_per_anchor=parse_strict_int(
            raw_ta.get("max_triangle_loops_per_anchor"),
            field_name="trader_advisor.max_triangle_loops_per_anchor",
        ),
        triangle_neighbor_pool_size=parse_strict_int(
            raw_ta.get("triangle_neighbor_pool_size"),
            field_name="trader_advisor.triangle_neighbor_pool_size",
        ),
        triangle_min_complementary_legs=parse_strict_int(
            raw_ta.get("triangle_min_complementary_legs"),
            field_name="trader_advisor.triangle_min_complementary_legs",
        ),
        max_focus_goods_per_mandate=parse_strict_int(
            raw_ta.get("max_focus_goods_per_mandate"),
            field_name="trader_advisor.max_focus_goods_per_mandate",
        ),
        liner_fleet_ratio=parse_exact_fraction(
            raw_ta.get("liner_fleet_ratio"),
            field_name="trader_advisor.liner_fleet_ratio",
        ),
        score_scale=parse_strict_int(
            raw_ta.get("score_scale"),
            field_name="trader_advisor.score_scale",
        ),
        burn_memory_horizon_days=parse_strict_int(
            raw_ta.get("burn_memory_horizon_days"),
            field_name="trader_advisor.burn_memory_horizon_days",
        ),
        burn_realization_threshold=parse_exact_fraction(
            raw_ta.get("burn_realization_threshold"),
            field_name="trader_advisor.burn_realization_threshold",
        ),
        burn_initial_discount_ratio=parse_exact_fraction(
            raw_ta.get("burn_initial_discount_ratio"),
            field_name="trader_advisor.burn_initial_discount_ratio",
        ),
        algebraic_dest_depth_days=parse_exact_fraction(
            raw_ta.get("algebraic_dest_depth_days"),
            field_name="trader_advisor.algebraic_dest_depth_days",
        ),
        prefer_shallow_draft_for_feeder=parse_strict_bool(
            raw_ta.get("prefer_shallow_draft_for_feeder", False),
            field_name="trader_advisor.prefer_shallow_draft_for_feeder",
        ),
    )


def _parse_fleet_expansion_rules(
    raw_fe: Any,
) -> FleetExpansionRulesData | None:
    if raw_fe is None:
        return None
    if not isinstance(raw_fe, Mapping):
        raise ValueError("trader_ai.fleet_expansion 須為 JSON 物件")
    raw_costs = raw_fe.get("ship_purchase_cost_by_type")
    costs: dict[str, Fraction] = {}
    if raw_costs is not None:
        if not isinstance(raw_costs, Mapping):
            raise ValueError(
                "trader_ai.fleet_expansion.ship_purchase_cost_by_type 須為 JSON 物件"
            )
        for st_id, val in raw_costs.items():
            if not isinstance(st_id, str) or not st_id:
                raise ValueError(
                    "trader_ai.fleet_expansion.ship_purchase_cost_by_type 鍵須為非空字串"
                )
            costs[st_id] = parse_exact_fraction(
                val,
                field_name=f"trader_ai.fleet_expansion.ship_purchase_cost_by_type.{st_id}",
            )
    return FleetExpansionRulesData(
        enabled=parse_strict_bool(
            raw_fe.get("enabled"),
            field_name="trader_ai.fleet_expansion.enabled",
        ),
        review_interval_days=parse_strict_int(
            raw_fe.get("review_interval_days"),
            field_name="trader_ai.fleet_expansion.review_interval_days",
        ),
        min_recent_trade_load_ratio=parse_exact_fraction(
            raw_fe.get("min_recent_trade_load_ratio"),
            field_name="trader_ai.fleet_expansion.min_recent_trade_load_ratio",
        ),
        max_ships_per_fleet=parse_strict_int(
            raw_fe.get("max_ships_per_fleet"),
            field_name="trader_ai.fleet_expansion.max_ships_per_fleet",
        ),
        cash_reserve_after_purchase=parse_exact_fraction(
            raw_fe.get("cash_reserve_after_purchase"),
            field_name="trader_ai.fleet_expansion.cash_reserve_after_purchase",
        ),
        ship_purchase_cost_by_type=costs,
        max_new_ships_per_trader_per_review=parse_strict_int(
            raw_fe.get("max_new_ships_per_trader_per_review"),
            field_name="trader_ai.fleet_expansion.max_new_ships_per_trader_per_review",
        ),
        min_trips_since_last_expansion=parse_strict_int(
            raw_fe.get("min_trips_since_last_expansion"),
            field_name="trader_ai.fleet_expansion.min_trips_since_last_expansion",
        ),
        working_capital_per_existing_ship=parse_exact_fraction(
            raw_fe.get("working_capital_per_existing_ship"),
            field_name="trader_ai.fleet_expansion.working_capital_per_existing_ship",
        ),
        require_retained_earnings_only=parse_strict_bool(
            raw_fe.get("require_retained_earnings_only"),
            field_name="trader_ai.fleet_expansion.require_retained_earnings_only",
        ),
        require_positive_recent_operating_profit=parse_strict_bool(
            raw_fe.get("require_positive_recent_operating_profit"),
            field_name="trader_ai.fleet_expansion.require_positive_recent_operating_profit",
        ),
    )


def _parse_hull_wear_repair_rules(
    raw_hw: Any,
) -> HullWearRepairRulesData | None:
    if raw_hw is None:
        return None
    if not isinstance(raw_hw, Mapping):
        raise ValueError("hull_wear_repair 須為 JSON 物件")
    ctx = "hull_wear_repair"
    return HullWearRepairRulesData(
        enabled=parse_strict_bool(
            raw_hw.get("enabled"), field_name=f"{ctx}.enabled"
        ),
        hull_scale=parse_strict_int(
            raw_hw.get("hull_scale"), field_name=f"{ctx}.hull_scale"
        ),
        natural_wear_floor_ratio=parse_exact_fraction(
            raw_hw.get("natural_wear_floor_ratio"),
            field_name=f"{ctx}.natural_wear_floor_ratio",
        ),
        yellow_zone_upper_ratio=parse_exact_fraction(
            raw_hw.get("yellow_zone_upper_ratio"),
            field_name=f"{ctx}.yellow_zone_upper_ratio",
        ),
        yellow_min_speed_ratio=parse_exact_fraction(
            raw_hw.get("yellow_min_speed_ratio"),
            field_name=f"{ctx}.yellow_min_speed_ratio",
        ),
        red_zone_mandatory_ratio=parse_exact_fraction(
            raw_hw.get("red_zone_mandatory_ratio"),
            field_name=f"{ctx}.red_zone_mandatory_ratio",
        ),
        routine_repair_threshold_ratio=parse_exact_fraction(
            raw_hw.get("routine_repair_threshold_ratio"),
            field_name=f"{ctx}.routine_repair_threshold_ratio",
        ),
        routine_repair_target_ratio=parse_exact_fraction(
            raw_hw.get("routine_repair_target_ratio"),
            field_name=f"{ctx}.routine_repair_target_ratio",
        ),
        emergency_repair_target_ratio=parse_exact_fraction(
            raw_hw.get("emergency_repair_target_ratio"),
            field_name=f"{ctx}.emergency_repair_target_ratio",
        ),
        full_repair_cost_ratio_of_ship_price=parse_exact_fraction(
            raw_hw.get("full_repair_cost_ratio_of_ship_price"),
            field_name=f"{ctx}.full_repair_cost_ratio_of_ship_price",
        ),
        red_zone_repair_hours_per_pct=parse_exact_fraction(
            raw_hw.get("red_zone_repair_hours_per_pct"),
            field_name=f"{ctx}.red_zone_repair_hours_per_pct",
        ),
        yellow_zone_repair_hours_per_pct=parse_exact_fraction(
            raw_hw.get("yellow_zone_repair_hours_per_pct"),
            field_name=f"{ctx}.yellow_zone_repair_hours_per_pct",
        ),
        green_zone_repair_hours_per_pct=parse_exact_fraction(
            raw_hw.get("green_zone_repair_hours_per_pct"),
            field_name=f"{ctx}.green_zone_repair_hours_per_pct",
        ),
        default_dockyard_price_multiplier=parse_exact_fraction(
            raw_hw.get("default_dockyard_price_multiplier"),
            field_name=f"{ctx}.default_dockyard_price_multiplier",
        ),
        default_dockyard_speed_multiplier=parse_exact_fraction(
            raw_hw.get("default_dockyard_speed_multiplier"),
            field_name=f"{ctx}.default_dockyard_speed_multiplier",
        ),
        default_city_revenue_share=parse_exact_fraction(
            raw_hw.get("default_city_revenue_share"),
            field_name=f"{ctx}.default_city_revenue_share",
        ),
        default_gov_revenue_share=parse_exact_fraction(
            raw_hw.get("default_gov_revenue_share"),
            field_name=f"{ctx}.default_gov_revenue_share",
        ),
        default_mars_revenue_share=parse_exact_fraction(
            raw_hw.get("default_mars_revenue_share"),
            field_name=f"{ctx}.default_mars_revenue_share",
        ),
        default_dockyard_revenue_share=parse_exact_fraction(
            raw_hw.get("default_dockyard_revenue_share"),
            field_name=f"{ctx}.default_dockyard_revenue_share",
        ),
        routine_repair_working_capital_per_fleet_ship=parse_exact_fraction(
            raw_hw.get("routine_repair_working_capital_per_fleet_ship"),
            field_name=f"{ctx}.routine_repair_working_capital_per_fleet_ship",
        ),
        enable_consumable_materials=parse_strict_bool(
            raw_hw.get("enable_consumable_materials"),
            field_name=f"{ctx}.enable_consumable_materials",
        ),
        allow_manual_negative_repair_overdraft=parse_strict_bool(
            raw_hw.get("allow_manual_negative_repair_overdraft"),
            field_name=f"{ctx}.allow_manual_negative_repair_overdraft",
        ),
    )


def _parse_shipbuilding_rules(raw_sb: Any) -> ShipbuildingRulesData | None:
    if raw_sb is None:
        return None
    if not isinstance(raw_sb, Mapping):
        raise ValueError("shipbuilding 須為 JSON 物件")
    ctx = "shipbuilding"
    raw_tiers = _require_mapping(raw_sb, "shipyard_tiers", context=ctx)
    tiers: dict[ShipyardTier, ShipyardTierRulesData] = {}
    for tier in ShipyardTier:
        t_raw = raw_tiers.get(tier.value)
        if not isinstance(t_raw, Mapping):
            raise ValueError(f"{ctx}.shipyard_tiers.{tier.value} 須為 JSON 物件")
        tiers[tier] = ShipyardTierRulesData(
            max_active_orders=parse_strict_int(
                t_raw.get("max_active_orders"),
                field_name=f"{ctx}.shipyard_tiers.{tier.value}.max_active_orders",
            ),
            slipways=parse_strict_int(
                t_raw.get("slipways"),
                field_name=f"{ctx}.shipyard_tiers.{tier.value}.slipways",
            ),
        )
    raw_shallow_tier = _require_str(
        raw_sb, "default_shallow_shipyard_tier", context=ctx
    )
    raw_deep_tier = _require_str(
        raw_sb, "default_deep_shipyard_tier", context=ctx
    )
    try:
        shallow_tier = ShipyardTier(raw_shallow_tier)
    except ValueError as exc:
        raise ValueError(
            f"{ctx}.default_shallow_shipyard_tier: 未知船廠等級 {raw_shallow_tier!r}"
        ) from exc
    try:
        deep_tier = ShipyardTier(raw_deep_tier)
    except ValueError as exc:
        raise ValueError(
            f"{ctx}.default_deep_shipyard_tier: 未知船廠等級 {raw_deep_tier!r}"
        ) from exc

    return ShipbuildingRulesData(
        enabled=parse_strict_bool(
            raw_sb.get("enabled"), field_name=f"{ctx}.enabled"
        ),
        enforce_warship_origin_region=parse_strict_bool(
            raw_sb.get("enforce_warship_origin_region"),
            field_name=f"{ctx}.enforce_warship_origin_region",
        ),
        enforce_trade_ship_origin_region=parse_strict_bool(
            raw_sb.get("enforce_trade_ship_origin_region"),
            field_name=f"{ctx}.enforce_trade_ship_origin_region",
        ),
        unactivated_material_cost_multiplier=parse_exact_fraction(
            raw_sb.get("unactivated_material_cost_multiplier"),
            field_name=f"{ctx}.unactivated_material_cost_multiplier",
        ),
        city_safety_reserve_days=parse_exact_fraction(
            raw_sb.get("city_safety_reserve_days"),
            field_name=f"{ctx}.city_safety_reserve_days",
        ),
        buy_order_price_multiplier=parse_exact_fraction(
            raw_sb.get("buy_order_price_multiplier"),
            field_name=f"{ctx}.buy_order_price_multiplier",
        ),
        buy_order_market_premium_multiplier=parse_exact_fraction(
            raw_sb.get("buy_order_market_premium_multiplier"),
            field_name=f"{ctx}.buy_order_market_premium_multiplier",
        ),
        buy_order_escalation_grace_days=parse_strict_int(
            raw_sb.get("buy_order_escalation_grace_days"),
            field_name=f"{ctx}.buy_order_escalation_grace_days",
        ),
        buy_order_escalation_step_days=parse_strict_int(
            raw_sb.get("buy_order_escalation_step_days"),
            field_name=f"{ctx}.buy_order_escalation_step_days",
        ),
        buy_order_escalation_step_increment=parse_exact_fraction(
            raw_sb.get("buy_order_escalation_step_increment"),
            field_name=f"{ctx}.buy_order_escalation_step_increment",
        ),
        buy_order_max_price_multiplier=parse_exact_fraction(
            raw_sb.get("buy_order_max_price_multiplier"),
            field_name=f"{ctx}.buy_order_max_price_multiplier",
        ),
        buy_order_priority_rank=parse_strict_int(
            raw_sb.get("buy_order_priority_rank"),
            field_name=f"{ctx}.buy_order_priority_rank",
        ),
        max_concurrent_orders_per_trader=parse_strict_int(
            raw_sb.get("max_concurrent_orders_per_trader"),
            field_name=f"{ctx}.max_concurrent_orders_per_trader",
        ),
        max_concurrent_orders_per_fleet=parse_strict_int(
            raw_sb.get("max_concurrent_orders_per_fleet"),
            field_name=f"{ctx}.max_concurrent_orders_per_fleet",
        ),
        order_seek_redirect_days=parse_strict_int(
            raw_sb.get("order_seek_redirect_days"),
            field_name=f"{ctx}.order_seek_redirect_days",
        ),
        pickup_overdue_redirect_days=parse_strict_int(
            raw_sb.get("pickup_overdue_redirect_days"),
            field_name=f"{ctx}.pickup_overdue_redirect_days",
        ),
        long_gather_warning_days=parse_strict_int(
            raw_sb.get("long_gather_warning_days"),
            field_name=f"{ctx}.long_gather_warning_days",
        ),
        default_shallow_shipyard_tier=shallow_tier,
        default_deep_shipyard_tier=deep_tier,
        shipyard_tiers=tiers,
    )


def _parse_harbor_lighterage_rules(
    raw_hl: Any,
) -> HarborLighterageRulesData | None:
    if raw_hl is None:
        return None
    if not isinstance(raw_hl, Mapping):
        raise ValueError("harbor_lighterage 須為 JSON 物件")
    ctx = "harbor_lighterage"
    return HarborLighterageRulesData(
        enabled=parse_strict_bool(
            raw_hl.get("enabled"), field_name=f"{ctx}.enabled"
        ),
        extra_stay_ticks=parse_strict_int(
            raw_hl.get("extra_stay_ticks"), field_name=f"{ctx}.extra_stay_ticks"
        ),
        fee_per_deep_cargo_capacity=parse_exact_fraction(
            raw_hl.get("fee_per_deep_cargo_capacity"),
            field_name=f"{ctx}.fee_per_deep_cargo_capacity",
        ),
        default_lighterage_revenue_share=parse_exact_fraction(
            raw_hl.get("default_lighterage_revenue_share"),
            field_name=f"{ctx}.default_lighterage_revenue_share",
        ),
        default_city_revenue_share=parse_exact_fraction(
            raw_hl.get("default_city_revenue_share"),
            field_name=f"{ctx}.default_city_revenue_share",
        ),
        default_gov_revenue_share=parse_exact_fraction(
            raw_hl.get("default_gov_revenue_share"),
            field_name=f"{ctx}.default_gov_revenue_share",
        ),
        default_mars_revenue_share=parse_exact_fraction(
            raw_hl.get("default_mars_revenue_share"),
            field_name=f"{ctx}.default_mars_revenue_share",
        ),
    )


def _parse_goods(raw: dict[str, Any]) -> tuple[GoodData, ...]:
    items = _require_list(raw, "goods", context="goods")
    goods: list[GoodData] = []
    for idx, entry in enumerate(items):
        ctx = f"goods[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        raw_tags = _require_list(entry, "tags", context=ctx)
        tags: list[str] = []
        for t_idx, t in enumerate(raw_tags):
            if not isinstance(t, str) or not t.strip():
                raise ValueError(f"{ctx}.tags[{t_idx}]: 須為非空字串")
            tags.append(t)
        floor_raw = entry.get("price_floor_override")
        ceil_raw = entry.get("price_ceiling_override")
        goods.append(
            GoodData(
                good_id=_require_str(entry, "good_id", context=ctx),
                name_zh_tw=_require_str(entry, "name_zh_tw", context=ctx),
                tier=parse_strict_int(entry.get("tier"), field_name=f"{ctx}.tier"),
                category=_require_str(entry, "category", context=ctx),
                tags=tuple(tags),
                active_in_simulation=parse_strict_bool(
                    entry.get("active_in_simulation"),
                    field_name=f"{ctx}.active_in_simulation",
                ),
                reserved_reason=_require_optional_str(
                    entry, "reserved_reason", context=ctx
                ),
                base_price=parse_exact_fraction(
                    entry.get("base_price"), field_name=f"{ctx}.base_price"
                ),
                elasticity=parse_exact_fraction(
                    entry.get("elasticity"), field_name=f"{ctx}.elasticity"
                ),
                cargo_space=parse_exact_fraction(
                    entry.get("cargo_space"), field_name=f"{ctx}.cargo_space"
                ),
                price_floor_override=(
                    None
                    if floor_raw is None
                    else parse_exact_fraction(
                        floor_raw, field_name=f"{ctx}.price_floor_override"
                    )
                ),
                price_ceiling_override=(
                    None
                    if ceil_raw is None
                    else parse_exact_fraction(
                        ceil_raw, field_name=f"{ctx}.price_ceiling_override"
                    )
                ),
                status=_require_str(entry, "status", context=ctx),
            )
        )
    return tuple(goods)


def _parse_recipes(raw: dict[str, Any]) -> tuple[RecipeData, ...]:
    items = _require_list(raw, "recipes", context="recipes")
    recipes: list[RecipeData] = []
    for idx, entry in enumerate(items):
        ctx = f"recipes[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        raw_inputs = _require_mapping(
            entry, "inputs_per_worker_per_day", context=ctx
        )
        inputs: dict[str, Fraction] = {}
        for gid, amt in raw_inputs.items():
            if not isinstance(gid, str) or not gid.strip():
                raise ValueError(f"{ctx}.inputs_per_worker_per_day: 貨物編號須為非空字串")
            inputs[gid] = parse_exact_fraction(
                amt, field_name=f"{ctx}.inputs_per_worker_per_day.{gid}"
            )
        recipes.append(
            RecipeData(
                recipe_id=_require_str(entry, "recipe_id", context=ctx),
                output_good_id=_require_str(entry, "output_good_id", context=ctx),
                worker_class=_parse_resident_class(
                    _require_str(entry, "worker_class", context=ctx),
                    context=f"{ctx}.worker_class",
                ),
                output_per_worker_per_day=parse_exact_fraction(
                    entry.get("output_per_worker_per_day"),
                    field_name=f"{ctx}.output_per_worker_per_day",
                ),
                inputs_per_worker_per_day=inputs,
                status=_require_str(entry, "status", context=ctx),
            )
        )
    return tuple(recipes)


def _parse_class_good_table(
    raw_section: Mapping[str, Any], *, context: str
) -> dict[ResidentClass, dict[str, Fraction]]:
    table: dict[ResidentClass, dict[str, Fraction]] = {}
    for cls_str, goods_map in raw_section.items():
        cls = _parse_resident_class(cls_str, context=context)
        if not isinstance(goods_map, Mapping):
            raise ValueError(f"{context}.{cls_str}: 須為 JSON 物件")
        parsed_goods: dict[str, Fraction] = {}
        for gid, val in goods_map.items():
            if not isinstance(gid, str) or not gid.strip():
                raise ValueError(f"{context}.{cls_str}: 貨物編號須為非空字串")
            parsed_goods[gid] = parse_exact_fraction(
                val, field_name=f"{context}.{cls_str}.{gid}"
            )
        table[cls] = parsed_goods
    return table


def _parse_consumption(raw: dict[str, Any]) -> ConsumptionData:
    per_capita = _parse_class_good_table(
        _require_mapping(raw, "per_capita_daily", context="consumption"),
        context="consumption.per_capita_daily",
    )
    penalties = _parse_class_good_table(
        _require_mapping(raw, "necessity_shortage_penalties", context="consumption"),
        context="consumption.necessity_shortage_penalties",
    )
    bonuses = _parse_class_good_table(
        _require_mapping(raw, "consumer_good_bonuses", context="consumption"),
        context="consumption.consumer_good_bonuses",
    )
    return ConsumptionData(
        per_capita_daily=per_capita,
        necessity_shortage_penalties=penalties,
        consumer_good_bonuses=bonuses,
    )


def _parse_ship_types(raw: dict[str, Any]) -> tuple[ShipTypeData, ...]:
    items = _require_list(raw, "ship_types", context="ships")
    ship_types: list[ShipTypeData] = []
    for idx, entry in enumerate(items):
        ctx = f"ships.ship_types[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        raw_mats = _require_mapping(entry, "build_materials", context=ctx)
        mats: dict[str, Fraction] = {}
        for gid, amt in raw_mats.items():
            if not isinstance(gid, str) or not gid.strip():
                raise ValueError(f"{ctx}.build_materials: 貨物編號須為非空字串")
            mats[gid] = parse_exact_fraction(
                amt, field_name=f"{ctx}.build_materials.{gid}"
            )
        min_crew = parse_strict_int(
            entry.get("min_crew"),
            field_name=f"{ctx}.min_crew",
        )
        raw_std_crew = entry.get("standard_crew")
        standard_crew = (
            min_crew
            if raw_std_crew is None
            else parse_strict_int(raw_std_crew, field_name=f"{ctx}.standard_crew")
        )
        max_crew = parse_strict_int(
            entry.get("max_crew"),
            field_name=f"{ctx}.max_crew",
        )

        raw_role = entry.get("ship_role", ShipRole.TRADE.value)
        if not isinstance(raw_role, str):
            raise ValueError(f"{ctx}.ship_role: 須為字串")
        try:
            ship_role = ShipRole(raw_role)
        except ValueError as exc:
            raise ValueError(f"{ctx}.ship_role: 未知船型角色 {raw_role!r}") from exc

        raw_draft = entry.get("draft_class", DraftClass.SHALLOW.value)
        if not isinstance(raw_draft, str):
            raise ValueError(f"{ctx}.draft_class: 須為字串")
        try:
            draft_class = DraftClass(raw_draft)
        except ValueError as exc:
            raise ValueError(f"{ctx}.draft_class: 未知吃水等級 {raw_draft!r}") from exc

        cannons = (
            0
            if entry.get("cannons") is None
            else parse_strict_int(entry.get("cannons"), field_name=f"{ctx}.cannons")
        )
        raw_has_cannons = entry.get("has_cannons")
        has_cannons = (
            cannons > 0
            if raw_has_cannons is None
            else parse_strict_bool(raw_has_cannons, field_name=f"{ctx}.has_cannons")
        )
        raw_combat = entry.get("combat_capable")
        combat_capable = (
            (cannons > 0 or ship_role is not ShipRole.TRADE)
            if raw_combat is None
            else parse_strict_bool(raw_combat, field_name=f"{ctx}.combat_capable")
        )

        raw_ref_px = entry.get("reference_price")
        raw_base_px = entry.get("base_price")
        if raw_ref_px is not None:
            ref_px = parse_exact_fraction(raw_ref_px, field_name=f"{ctx}.reference_price")
            base_px = (
                ref_px
                if raw_base_px is None
                else parse_exact_fraction(raw_base_px, field_name=f"{ctx}.base_price")
            )
        elif raw_base_px is not None:
            base_px = parse_exact_fraction(raw_base_px, field_name=f"{ctx}.base_price")
            ref_px = base_px
        else:
            ref_px = Fraction(0, 1)
            base_px = Fraction(0, 1)

        raw_tier = entry.get("tier")
        tier_val = (
            None
            if raw_tier is None
            else parse_strict_int(raw_tier, field_name=f"{ctx}.tier")
        )
        raw_region = entry.get("origin_region", "")
        if not isinstance(raw_region, str):
            raise ValueError(f"{ctx}.origin_region: 須為字串")

        ship_types.append(
            ShipTypeData(
                ship_type_id=_require_str(entry, "ship_type_id", context=ctx),
                name_zh_tw=_require_str(entry, "name_zh_tw", context=ctx),
                tier=tier_val,
                speed_cells_per_tick=parse_exact_fraction(
                    entry.get("speed_cells_per_tick"),
                    field_name=f"{ctx}.speed_cells_per_tick",
                ),
                cargo_capacity=parse_exact_fraction(
                    entry.get("cargo_capacity"),
                    field_name=f"{ctx}.cargo_capacity",
                ),
                min_crew=min_crew,
                standard_crew=standard_crew,
                max_crew=max_crew,
                has_cannons=has_cannons,
                combat_capable=combat_capable,
                build_materials=mats,
                status=_require_str(entry, "status", context=ctx),
                max_hull=parse_exact_fraction(
                    entry.get("max_hull"),
                    field_name=f"{ctx}.max_hull",
                ),
                base_wear_rate_per_sailing_day=parse_exact_fraction(
                    entry.get("base_wear_rate_per_sailing_day"),
                    field_name=f"{ctx}.base_wear_rate_per_sailing_day",
                ),
                rough_sea_wear_factor=parse_exact_fraction(
                    entry.get("rough_sea_wear_factor", "1.0"),
                    field_name=f"{ctx}.rough_sea_wear_factor",
                ),
                base_price=base_px,
                ship_role=ship_role,
                buildable=(
                    True
                    if entry.get("buildable") is None
                    else parse_strict_bool(
                        entry.get("buildable"), field_name=f"{ctx}.buildable"
                    )
                ),
                capturable=(
                    False
                    if entry.get("capturable") is None
                    else parse_strict_bool(
                        entry.get("capturable"), field_name=f"{ctx}.capturable"
                    )
                ),
                draft_class=draft_class,
                cannons=cannons,
                deterrence_rating=parse_exact_fraction(
                    entry.get("deterrence_rating", "0"),
                    field_name=f"{ctx}.deterrence_rating",
                ),
                boarding_mult=parse_exact_fraction(
                    entry.get("boarding_mult", "1.0"),
                    field_name=f"{ctx}.boarding_mult",
                ),
                anti_boarding=(
                    False
                    if entry.get("anti_boarding") is None
                    else parse_strict_bool(
                        entry.get("anti_boarding"), field_name=f"{ctx}.anti_boarding"
                    )
                ),
                origin_region=raw_region,
                repair_cost_multiplier=parse_exact_fraction(
                    entry.get("repair_cost_multiplier", "1.0"),
                    field_name=f"{ctx}.repair_cost_multiplier",
                ),
                reference_price=ref_px,
                build_days=parse_strict_int(
                    entry.get("build_days", 0),
                    field_name=f"{ctx}.build_days",
                ),
            )
        )
    return tuple(ship_types)


def _parse_world_map(raw: dict[str, Any]) -> WorldMapData:
    raw_govs = _require_list(raw, "governments", context="world_map")
    govs: list[GovernmentData] = []
    for idx, entry in enumerate(raw_govs):
        ctx = f"world_map.governments[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        govs.append(
            GovernmentData(
                gov_id=_require_str(entry, "gov_id", context=ctx),
                name_zh_tw=_require_str(entry, "name_zh_tw", context=ctx),
                default_trade_tax_rate=parse_exact_fraction(
                    entry.get("default_trade_tax_rate"),
                    field_name=f"{ctx}.default_trade_tax_rate",
                ),
                status=_require_str(entry, "status", context=ctx),
            )
        )

    raw_nodes = _require_list(raw, "nodes", context="world_map")
    nodes: list[SeaNodeData] = []
    for idx, entry in enumerate(raw_nodes):
        ctx = f"world_map.nodes[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        nodes.append(
            SeaNodeData(
                node_id=_require_str(entry, "node_id", context=ctx),
                name_zh_tw=_require_str(entry, "name_zh_tw", context=ctx),
                node_type=_parse_node_type(
                    _require_str(entry, "node_type", context=ctx),
                    context=f"{ctx}.node_type",
                ),
                region=_require_str(entry, "region", context=ctx),
                map_x=parse_strict_int(entry.get("map_x"), field_name=f"{ctx}.map_x"),
                map_y=parse_strict_int(entry.get("map_y"), field_name=f"{ctx}.map_y"),
            )
        )

    raw_lanes = _require_list(raw, "lanes", context="world_map")
    lanes: list[SeaLaneData] = []
    for idx, entry in enumerate(raw_lanes):
        ctx = f"world_map.lanes[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        raw_tps = entry.get("track_points")
        parsed_tps: tuple[tuple[int, int], ...] = ()
        if isinstance(raw_tps, list):
            parsed_tps = tuple(
                (parse_strict_int(pt[0], field_name=f"{ctx}.track_points[{i}][0]"),
                 parse_strict_int(pt[1], field_name=f"{ctx}.track_points[{i}][1]"))
                for i, pt in enumerate(raw_tps)
                if isinstance(pt, list) and len(pt) == 2
            )
        lanes.append(
            SeaLaneData(
                from_node_id=_require_str(entry, "from_node_id", context=ctx),
                to_node_id=_require_str(entry, "to_node_id", context=ctx),
                distance_cells=parse_exact_fraction(
                    entry.get("distance_cells"), field_name=f"{ctx}.distance_cells"
                ),
                bidirectional=parse_strict_bool(
                    entry.get("bidirectional"), field_name=f"{ctx}.bidirectional"
                ),
                status=_require_str(entry, "status", context=ctx),
                sea_condition_wear_mult=parse_exact_fraction(
                    entry.get("sea_condition_wear_mult", "1.0"),
                    field_name=f"{ctx}.sea_condition_wear_mult",
                ),
                lane_id=str(entry.get("lane_id", "")),
                lane_category=str(entry.get("lane_category", "coastal")),
                track_points=parsed_tps,
            )
        )

    raw_cities = _require_list(raw, "cities", context="world_map")
    cities: list[CityData] = []
    for idx, entry in enumerate(raw_cities):
        ctx = f"world_map.cities[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        raw_specs = _require_list(entry, "specialty_goods", context=ctx)
        specs: list[str] = []
        for s_idx, sg in enumerate(raw_specs):
            if not isinstance(sg, str) or not sg.strip():
                raise ValueError(f"{ctx}.specialty_goods[{s_idx}]: 須為非空字串")
            specs.append(sg)

        raw_pops = _require_mapping(entry, "initial_populations", context=ctx)
        pops: dict[ResidentClass, int] = {}
        for cls_str, count in raw_pops.items():
            cls = _parse_resident_class(cls_str, context=f"{ctx}.initial_populations")
            pops[cls] = parse_strict_int(
                count, field_name=f"{ctx}.initial_populations.{cls_str}"
            )

        raw_housing = _require_list(entry, "housing_buildings", context=ctx)
        housing: list[CityHousingData] = []
        for h_idx, hb in enumerate(raw_housing):
            h_ctx = f"{ctx}.housing_buildings[{h_idx}]"
            if not isinstance(hb, Mapping):
                raise ValueError(f"{h_ctx}: 須為 JSON 物件")
            housing.append(
                CityHousingData(
                    building_id=_require_str(hb, "building_id", context=h_ctx),
                    beds=parse_strict_int(hb.get("beds"), field_name=f"{h_ctx}.beds"),
                    location_score=parse_strict_int(
                        hb.get("location_score"), field_name=f"{h_ctx}.location_score"
                    ),
                )
            )

        raw_ws = _require_list(entry, "workshops", context=ctx)
        workshops: list[CityWorkshopData] = []
        for w_idx, ws in enumerate(raw_ws):
            w_ctx = f"{ctx}.workshops[{w_idx}]"
            if not isinstance(ws, Mapping):
                raise ValueError(f"{w_ctx}: 須為 JSON 物件")
            workshops.append(
                CityWorkshopData(
                    workshop_id=_require_str(ws, "workshop_id", context=w_ctx),
                    recipe_id=_require_str(ws, "recipe_id", context=w_ctx),
                    active_workers=parse_strict_int(
                        ws.get("active_workers"), field_name=f"{w_ctx}.active_workers"
                    ),
                    max_workers=parse_strict_int(
                        ws.get("max_workers"), field_name=f"{w_ctx}.max_workers"
                    ),
                )
            )

        raw_stocks = _require_mapping(entry, "initial_stocks", context=ctx)
        stocks: dict[str, Fraction] = {}
        for gid, amt in raw_stocks.items():
            if not isinstance(gid, str) or not gid.strip():
                raise ValueError(f"{ctx}.initial_stocks: 貨物編號須為非空字串")
            stocks[gid] = parse_exact_fraction(
                amt, field_name=f"{ctx}.initial_stocks.{gid}"
            )

        raw_city_tax_share = entry.get("city_trade_tax_share")
        city_tax_share = (
            None
            if raw_city_tax_share is None
            else parse_exact_fraction(
                raw_city_tax_share, field_name=f"{ctx}.city_trade_tax_share"
            )
        )
        raw_city_initial_cash = entry.get("initial_cash")
        city_initial_cash = (
            None
            if raw_city_initial_cash is None
            else parse_exact_fraction(
                raw_city_initial_cash, field_name=f"{ctx}.initial_cash"
            )
        )
        raw_shipyard = entry.get("shipyard")
        shipyard_data: CityShipyardData | None = None
        if raw_shipyard is not None:
            sy_ctx = f"{ctx}.shipyard"
            if not isinstance(raw_shipyard, Mapping):
                raise ValueError(f"{sy_ctx}: 須為 JSON 物件")
            raw_otype = raw_shipyard.get(
                "owner_account_type", AccountType.DOCKYARD.value
            )
            if not isinstance(raw_otype, str):
                raise ValueError(f"{sy_ctx}.owner_account_type: 須為字串")
            try:
                otype = AccountType(raw_otype)
            except ValueError as exc:
                raise ValueError(
                    f"{sy_ctx}.owner_account_type: 未知帳戶類型 {raw_otype!r}"
                ) from exc
            oentity = str(
                raw_shipyard.get("owner_entity_id", DEFAULT_DOCKYARD_ENTITY_ID)
            )
            shipyard_data = CityShipyardData(
                owner_account_type=otype,
                owner_entity_id=oentity,
                price_multiplier=(
                    None
                    if raw_shipyard.get("price_multiplier") is None
                    else parse_exact_fraction(
                        raw_shipyard.get("price_multiplier"),
                        field_name=f"{sy_ctx}.price_multiplier",
                    )
                ),
                speed_multiplier=(
                    None
                    if raw_shipyard.get("speed_multiplier") is None
                    else parse_exact_fraction(
                        raw_shipyard.get("speed_multiplier"),
                        field_name=f"{sy_ctx}.speed_multiplier",
                    )
                ),
                city_revenue_share=(
                    None
                    if raw_shipyard.get("city_revenue_share") is None
                    else parse_exact_fraction(
                        raw_shipyard.get("city_revenue_share"),
                        field_name=f"{sy_ctx}.city_revenue_share",
                    )
                ),
                gov_revenue_share=(
                    None
                    if raw_shipyard.get("gov_revenue_share") is None
                    else parse_exact_fraction(
                        raw_shipyard.get("gov_revenue_share"),
                        field_name=f"{sy_ctx}.gov_revenue_share",
                    )
                ),
                mars_revenue_share=(
                    None
                    if raw_shipyard.get("mars_revenue_share") is None
                    else parse_exact_fraction(
                        raw_shipyard.get("mars_revenue_share"),
                        field_name=f"{sy_ctx}.mars_revenue_share",
                    )
                ),
                dockyard_revenue_share=(
                    None
                    if raw_shipyard.get("dockyard_revenue_share") is None
                    else parse_exact_fraction(
                        raw_shipyard.get("dockyard_revenue_share"),
                        field_name=f"{sy_ctx}.dockyard_revenue_share",
                    )
                ),
            )

        raw_depth_str = entry.get("harbor_depth", HarborDepth.DEEP.value)
        if not isinstance(raw_depth_str, str):
            raise ValueError(f"{ctx}.harbor_depth: 須為字串")
        try:
            harbor_depth = HarborDepth(raw_depth_str)
        except ValueError as exc:
            raise ValueError(
                f"{ctx}.harbor_depth: 未知港口水深 {raw_depth_str!r}"
            ) from exc

        raw_lighterage = entry.get("lighterage")
        lighterage_data: CityLighterageData | None = None
        if raw_lighterage is not None:
            lt_ctx = f"{ctx}.lighterage"
            if not isinstance(raw_lighterage, Mapping):
                raise ValueError(f"{lt_ctx}: 須為 JSON 物件")
            raw_lt_otype = raw_lighterage.get(
                "owner_account_type", AccountType.LIGHTERAGE.value
            )
            if not isinstance(raw_lt_otype, str):
                raise ValueError(f"{lt_ctx}.owner_account_type: 須為字串")
            try:
                lt_otype = AccountType(raw_lt_otype)
            except ValueError as exc:
                raise ValueError(
                    f"{lt_ctx}.owner_account_type: 未知帳戶類型 {raw_lt_otype!r}"
                ) from exc
            lt_oentity = str(
                raw_lighterage.get("owner_entity_id", DEFAULT_LIGHTERAGE_ENTITY_ID)
            )
            lighterage_data = CityLighterageData(
                owner_account_type=lt_otype,
                owner_entity_id=lt_oentity,
                lighterage_revenue_share=(
                    None
                    if raw_lighterage.get("lighterage_revenue_share") is None
                    else parse_exact_fraction(
                        raw_lighterage.get("lighterage_revenue_share"),
                        field_name=f"{lt_ctx}.lighterage_revenue_share",
                    )
                ),
                city_revenue_share=(
                    None
                    if raw_lighterage.get("city_revenue_share") is None
                    else parse_exact_fraction(
                        raw_lighterage.get("city_revenue_share"),
                        field_name=f"{lt_ctx}.city_revenue_share",
                    )
                ),
                gov_revenue_share=(
                    None
                    if raw_lighterage.get("gov_revenue_share") is None
                    else parse_exact_fraction(
                        raw_lighterage.get("gov_revenue_share"),
                        field_name=f"{lt_ctx}.gov_revenue_share",
                    )
                ),
                mars_revenue_share=(
                    None
                    if raw_lighterage.get("mars_revenue_share") is None
                    else parse_exact_fraction(
                        raw_lighterage.get("mars_revenue_share"),
                        field_name=f"{lt_ctx}.mars_revenue_share",
                    )
                ),
            )

        raw_gov_acct = entry.get("governor_account")
        if raw_gov_acct is not None and not isinstance(raw_gov_acct, str):
            raise ValueError(f"{ctx}.governor_account: 須為字串或 null")
        gov_acct_val = raw_gov_acct.strip() if isinstance(raw_gov_acct, str) else None

        raw_sy_tier = entry.get("shipyard_tier")
        sy_tier: ShipyardTier | None = None
        if raw_sy_tier is not None:
            if not isinstance(raw_sy_tier, str):
                raise ValueError(f"{ctx}.shipyard_tier: 須為字串")
            try:
                sy_tier = ShipyardTier(raw_sy_tier)
            except ValueError as exc:
                raise ValueError(
                    f"{ctx}.shipyard_tier: 未知造船廠等級 {raw_sy_tier!r}"
                ) from exc

        raw_sy_regions = entry.get("shipyard_regions")
        sy_regions: tuple[str, ...] = ()
        if raw_sy_regions is not None:
            if not isinstance(raw_sy_regions, list):
                raise ValueError(f"{ctx}.shipyard_regions: 須為字串陣列")
            parsed_regs: list[str] = []
            for r_idx, r_val in enumerate(raw_sy_regions):
                if not isinstance(r_val, str) or not r_val.strip():
                    raise ValueError(
                        f"{ctx}.shipyard_regions[{r_idx}]: 須為非空字串"
                    )
                parsed_regs.append(r_val)
            sy_regions = tuple(parsed_regs)

        cities.append(
            CityData(
                city_id=_require_str(entry, "city_id", context=ctx),
                name_zh_tw=_require_str(entry, "name_zh_tw", context=ctx),
                gov_id=_require_str(entry, "gov_id", context=ctx),
                trade_tax_rate=parse_exact_fraction(
                    entry.get("trade_tax_rate"), field_name=f"{ctx}.trade_tax_rate"
                ),
                specialty_goods=tuple(specs),
                initial_populations=pops,
                housing_buildings=tuple(housing),
                workshops=tuple(workshops),
                initial_stocks=stocks,
                status=_require_str(entry, "status", context=ctx),
                city_trade_tax_share=city_tax_share,
                initial_cash=city_initial_cash,
                shipyard=shipyard_data,
                harbor_depth=harbor_depth,
                lighterage=lighterage_data,
                governor_account=gov_acct_val,
                shipyard_tier=sy_tier,
                shipyard_regions=sy_regions,
                trade_circle_id=str(entry.get("trade_circle_id") or entry.get("gov_id", "")),
                local_polity_label=str(entry.get("local_polity_label") or entry.get("name_zh_tw", "")),
                governor_title=str(entry.get("governor_title") or "甲必丹"),
            )
        )

    raw_traders = _require_list(raw, "traders", context="world_map")
    traders: list[TraderInitData] = []
    for idx, entry in enumerate(raw_traders):
        ctx = f"world_map.traders[{idx}]"
        if not isinstance(entry, Mapping):
            raise ValueError(f"{ctx}: 須為 JSON 物件")
        raw_fleets = _require_list(entry, "fleets", context=ctx)
        fleets: list[TraderFleetInitData] = []
        for f_idx, fl in enumerate(raw_fleets):
            f_ctx = f"{ctx}.fleets[{f_idx}]"
            if not isinstance(fl, Mapping):
                raise ValueError(f"{f_ctx}: 須為 JSON 物件")
            raw_ships = _require_list(fl, "ships", context=f_ctx)
            ships: list[TraderShipInitData] = []
            for s_idx, sh in enumerate(raw_ships):
                s_ctx = f"{f_ctx}.ships[{s_idx}]"
                if not isinstance(sh, Mapping):
                    raise ValueError(f"{s_ctx}: 須為 JSON 物件")
                ships.append(
                    TraderShipInitData(
                        ship_id=_require_str(sh, "ship_id", context=s_ctx),
                        ship_type_id=_require_str(sh, "ship_type_id", context=s_ctx),
                    )
                )
            fleets.append(
                TraderFleetInitData(
                    fleet_id=_require_str(fl, "fleet_id", context=f_ctx),
                    home_port_id=_require_str(fl, "home_port_id", context=f_ctx),
                    ships=tuple(ships),
                    bound_to_home_port=parse_strict_bool(
                        fl.get("bound_to_home_port"),
                        field_name=f"{f_ctx}.bound_to_home_port",
                    ),
                )
            )
        raw_arch = entry.get("archetype")
        if "archetype" in entry:
            arch_str = _require_str(entry, "archetype", context=ctx)
            try:
                archetype = MerchantArchetype(arch_str)
            except ValueError as exc:
                raise ValueError(
                    f"{ctx}.archetype: 未知流派 {arch_str!r}（僅允許 {[a.value for a in MerchantArchetype]}）"
                ) from exc
        else:
            del raw_arch
            archetype = MerchantArchetype.TRUNK_MERCHANT
        actor_tier = "rival_tycoon"
        if "actor_tier" in entry:
            actor_tier = _require_str(entry, "actor_tier", context=ctx)
            if actor_tier not in ("official_staple", "rival_tycoon"):
                raise ValueError(
                    f"{ctx}.actor_tier: 未知層級 {actor_tier!r}（僅允許 official_staple / rival_tycoon）"
                )
        display_name_zh = str(entry.get("display_name_zh", "") or "")
        doctrine = str(entry.get("doctrine", "") or "")
        raw_fixed = entry.get("fixed_route_ports", ())
        fixed_route_ports: tuple[str, ...] = ()
        if raw_fixed:
            if not isinstance(raw_fixed, list):
                raise ValueError(f"{ctx}.fixed_route_ports: 須為陣列")
            fixed_route_ports = tuple(str(p) for p in raw_fixed if str(p))
        traders.append(
            TraderInitData(
                trader_id=_require_str(entry, "trader_id", context=ctx),
                initial_cash=parse_exact_fraction(
                    entry.get("initial_cash"), field_name=f"{ctx}.initial_cash"
                ),
                fleets=tuple(fleets),
                status=_require_str(entry, "status", context=ctx),
                archetype=archetype,
                actor_tier=actor_tier,
                display_name_zh=display_name_zh,
                doctrine=doctrine,
                fixed_route_ports=fixed_route_ports,
            )
        )

    return WorldMapData(
        governments=tuple(govs),
        nodes=tuple(nodes),
        lanes=tuple(lanes),
        cities=tuple(cities),
        traders=tuple(traders),
    )


def load_world_data(data_dir: Path, *, validate: bool = True) -> WorldDataBundle:
    """從指定資料夾載入全套通用 JSON 資料檔，並預設執行完整靜態防呆驗證。"""
    try:
        rules = _parse_rules(_load_json_object(data_dir / "economy_rules.json"))
        goods = _parse_goods(_load_json_object(data_dir / "goods.json"))
        recipes = _parse_recipes(_load_json_object(data_dir / "recipes.json"))
        consumption = _parse_consumption(_load_json_object(data_dir / "consumption.json"))
        ship_types = _parse_ship_types(_load_json_object(data_dir / "ships.json"))
        world_map = _parse_world_map(_load_json_object(data_dir / "world_map.json"))
    except WorldDataValidationError:
        raise
    except ValueError as exc:
        raise WorldDataValidationError((str(exc),)) from exc

    bundle = WorldDataBundle(
        rules=rules,
        goods=goods,
        recipes=recipes,
        consumption=consumption,
        ship_types=ship_types,
        world_map=world_map,
    )
    if validate:
        assert_valid_world_data(bundle)
    return bundle


def _recipe_topo_sort(
    recipes: tuple[RecipeData, ...],
    goods_map: Mapping[str, GoodData],
) -> tuple[list[RecipeData], set[str]]:
    """依原料依賴對配方進行 Kahn 拓樸排序，並回傳無法排序（含循環）的貨物 ID 集合。"""
    # 只針對所有原料均在 goods_map 內且產量 > 0 的配方構圖
    in_degree: dict[str, int] = {gid: 0 for gid in goods_map}
    dependents: dict[str, list[str]] = {gid: [] for gid in goods_map}
    recipes_by_out: dict[str, list[RecipeData]] = {gid: [] for gid in goods_map}

    for r in recipes:
        if r.output_good_id not in goods_map:
            continue
        recipes_by_out[r.output_good_id].append(r)

    # 對每個貨物建立其所有合法原料邊（若該貨物有多條配方，此處確保全配方圖亦無循環）
    edge_seen: set[tuple[str, str]] = set()
    for r in recipes:
        if r.output_good_id not in goods_map:
            continue
        for inp_gid in r.inputs_per_worker_per_day:
            if inp_gid not in goods_map:
                continue
            edge = (inp_gid, r.output_good_id)
            if edge not in edge_seen:
                edge_seen.add(edge)
                dependents[inp_gid].append(r.output_good_id)
                in_degree[r.output_good_id] += 1

    queue: deque[str] = deque(
        sorted(gid for gid, deg in in_degree.items() if deg == 0)
    )
    ordered_goods: list[str] = []
    while queue:
        cur = queue.popleft()
        ordered_goods.append(cur)
        for nxt in sorted(dependents[cur]):
            in_degree[nxt] -= 1
            if in_degree[nxt] == 0:
                queue.append(nxt)

    cyclic_goods = {gid for gid, deg in in_degree.items() if deg > 0}
    ordered_recipes: list[RecipeData] = []
    for gid in ordered_goods:
        for r in recipes_by_out[gid]:
            ordered_recipes.append(r)
    return ordered_recipes, cyclic_goods


def compute_min_production_costs(bundle: WorldDataBundle) -> dict[str, Fraction]:
    """依配方拓樸順序計算每種貨物的全世界最低理論單位生產成本（供 B2 檢查與報告使用）。"""
    goods_map = bundle.goods_by_id()
    ordered_recipes, cyclic_goods = _recipe_topo_sort(bundle.recipes, goods_map)
    if cyclic_goods:
        raise WorldDataValidationError(
            (f"配方存在循環依賴，無法計算最低生產成本：{sorted(cyclic_goods)}",)
        )

    min_costs: dict[str, Fraction] = {}
    for recipe in ordered_recipes:
        if recipe.worker_class not in bundle.rules.wages_by_class:
            raise WorldDataValidationError(
                (f"缺乏階層 {recipe.worker_class.value} 之日薪設定，無法計算成本",)
            )
        if recipe.output_per_worker_per_day <= 0:
            raise WorldDataValidationError(
                (f"配方 {recipe.recipe_id} 產量須大於 0",)
            )
        wage = bundle.rules.wages_by_class[recipe.worker_class]
        mat_cost = Fraction(0)
        missing_input = False
        for inp_gid, inp_qty in recipe.inputs_per_worker_per_day.items():
            if inp_gid not in min_costs:
                missing_input = True
                break
            mat_cost += inp_qty * min_costs[inp_gid]
        if missing_input:
            continue
        unit_cost = (wage + mat_cost) / recipe.output_per_worker_per_day
        prev = min_costs.get(recipe.output_good_id)
        if prev is None or unit_cost < prev:
            min_costs[recipe.output_good_id] = unit_cost

    return min_costs


def compute_base_price_processing_costs(
    bundle: WorldDataBundle,
) -> dict[str, Fraction]:
    """依每種貨物的原料「基準價」＋工資計算加工單位成本（供 1-A 正毛利防呆檢查使用）。"""
    goods_map = bundle.goods_by_id()
    proc_costs: dict[str, Fraction] = {}
    for recipe in bundle.recipes:
        if recipe.worker_class not in bundle.rules.wages_by_class:
            raise WorldDataValidationError(
                (f"缺乏階層 {recipe.worker_class.value} 之日薪設定，無法計算成本",)
            )
        if recipe.output_per_worker_per_day <= 0:
            raise WorldDataValidationError(
                (f"配方 {recipe.recipe_id} 產量須大於 0",)
            )
        wage = bundle.rules.wages_by_class[recipe.worker_class]
        mat_cost = Fraction(0)
        for inp_gid, inp_qty in recipe.inputs_per_worker_per_day.items():
            if inp_gid not in goods_map:
                raise WorldDataValidationError(
                    (f"配方 {recipe.recipe_id} 引用未知原料 {inp_gid!r}",)
                )
            mat_cost += inp_qty * goods_map[inp_gid].base_price
        unit_cost = (wage + mat_cost) / recipe.output_per_worker_per_day
        prev = proc_costs.get(recipe.output_good_id)
        if prev is None or unit_cost < prev:
            proc_costs[recipe.output_good_id] = unit_cost
    return proc_costs


def _validate_rules(
    rules: EconomyRulesData,
    add_issue: Callable[[str], None],
    *,
    known_ship_ids: frozenset[str],
) -> None:
    if rules.money_scale < 1:
        add_issue(f"rules.money_scale 須 >= 1，實際為 {rules.money_scale}")
    if rules.qty_scale < 1:
        add_issue(f"rules.qty_scale 須 >= 1，實際為 {rules.qty_scale}")
    if rules.ticks_per_day < 1:
        add_issue(f"rules.ticks_per_day 須 >= 1，實際為 {rules.ticks_per_day}")
    if rules.port_min_stay_ticks < 0:
        add_issue(f"rules.port_min_stay_ticks 須 >= 0，實際為 {rules.port_min_stay_ticks}")
    if rules.min_voyage_ticks < 1:
        add_issue(f"rules.min_voyage_ticks 須 >= 1，實際為 {rules.min_voyage_ticks}")
    if rules.default_trade_tax_rate < 0:
        add_issue(f"rules.default_trade_tax_rate 須 >= 0，實際為 {rules.default_trade_tax_rate}")
    if not (0 <= rules.city_trade_tax_share <= 1):
        add_issue("rules.city_trade_tax_share 須介於 [0, 1]")
    if rules.band0_width_days <= 0:
        add_issue("rules.band0_width_days 須 > 0")
    if rules.band1_width_days <= 0:
        add_issue("rules.band1_width_days 須 > 0")
    if rules.band2_base_width_days <= 0:
        add_issue("rules.band2_base_width_days 須 > 0")
    if rules.specialty_band2_multiplier < 1:
        add_issue("rules.specialty_band2_multiplier 須 >= 1")
    if rules.band2_half_swing_ratio < 0:
        add_issue("rules.band2_half_swing_ratio 須 >= 0")
    if rules.band1_swing_ratio <= 0:
        add_issue("rules.band1_swing_ratio 須 > 0")
    if not (0 <= rules.default_floor_ratio_of_base < 1):
        add_issue("rules.default_floor_ratio_of_base 須介於 [0, 1)")
    if rules.default_ceiling_ratio_of_base <= 1:
        add_issue("rules.default_ceiling_ratio_of_base 須 > 1")
    if rules.inactive_city_workshop_demand_weight < 0:
        add_issue("rules.inactive_city_workshop_demand_weight 須 >= 0")
    if rules.local_production_reference_weight < 0:
        add_issue("rules.local_production_reference_weight 須 >= 0")
    if rules.inactive_city_workshop_production_weight < 0:
        add_issue("rules.inactive_city_workshop_production_weight 須 >= 0")
    if not (0 <= rules.active_city_workshop_min_reference_ratio <= 1):
        add_issue("rules.active_city_workshop_min_reference_ratio 須介於 [0, 1]")
    if rules.min_processing_base_margin_ratio < 0:
        add_issue("rules.min_processing_base_margin_ratio 須 >= 0")
    if rules.labor_per_employable_resident < 1:
        add_issue("rules.labor_per_employable_resident 須 >= 1")

    for cls in sorted(EMPLOYABLE_CLASSES, key=lambda c: c.value):
        if cls not in rules.wages_by_class:
            add_issue(f"rules.wages_by_class 缺少就業階層 {cls.value}")
        elif rules.wages_by_class[cls] <= 0:
            add_issue(f"rules.wages_by_class[{cls.value}] 須 > 0")
    for cls in RESIDENT_SUPPLY_PRIORITY:
        if cls not in rules.rents_by_class:
            add_issue(f"rules.rents_by_class 缺少階層 {cls.value}")
        elif rules.rents_by_class[cls] < 0:
            add_issue(f"rules.rents_by_class[{cls.value}] 須 >= 0")

    if rules.sat_max <= 0:
        add_issue("rules.sat_max 須 > 0")
    if not (0 <= rules.base_cap <= rules.sat_max):
        add_issue("rules.base_cap 須介於 [0, sat_max]")
    if not (0 <= rules.migration_threshold <= rules.sat_max):
        add_issue("rules.migration_threshold 須介於 [0, sat_max]")
    if not (0 <= rules.leave_threshold <= rules.sat_max):
        add_issue("rules.leave_threshold 須介於 [0, sat_max]")
    if not (0 <= rules.rich_demote_threshold <= rules.sat_max):
        add_issue("rules.rich_demote_threshold 須介於 [0, sat_max]")
    if rules.rise_step < 0 or rules.fall_step < 0:
        add_issue("rules.rise_step 與 fall_step 須 >= 0")
    if not (0 < rules.shortage_min_speed_ratio <= 1):
        add_issue("rules.shortage_min_speed_ratio 須介於 (0, 1]")

    if not (0 <= rules.daily_upgrade_rate_cap <= 1):
        add_issue("rules.daily_upgrade_rate_cap 須介於 [0, 1]")
    if not (0 <= rules.daily_unemployed_demote_ratio <= 1):
        add_issue("rules.daily_unemployed_demote_ratio 須介於 [0, 1]")
    if rules.migration_speed_per_point < 0:
        add_issue("rules.migration_speed_per_point 須 >= 0")
    if rules.unemployed_poor_migration_threshold < 0:
        add_issue("rules.unemployed_poor_migration_threshold 須 >= 0")
    if rules.leave_speed_per_point < 0 or rules.rich_demote_speed_per_point < 0:
        add_issue("rules.leave_speed_per_point 與 rich_demote_speed_per_point 須 >= 0")
    if not (0 <= rules.poor_floor_vacancy_ratio <= 1):
        add_issue("rules.poor_floor_vacancy_ratio 須介於 [0, 1]")
    if not (0 <= rules.mothballed_poor_floor_weight <= 1):
        add_issue("rules.mothballed_poor_floor_weight 須介於 [0, 1]")

    if rules.trader_min_dispatch_profit < 0 or rules.trader_min_dispatch_roi < 0:
        add_issue("rules.trader_min_dispatch_profit 與 roi 須 >= 0")
    if rules.trader_idle_recheck_ticks < 1:
        add_issue("rules.trader_idle_recheck_ticks 須 >= 1")
    if rules.trader_hop_discount_step < 0:
        add_issue("rules.trader_hop_discount_step 須 >= 0")
    if not (0 <= rules.trader_min_discount_floor_ratio <= 1):
        add_issue("rules.trader_min_discount_floor_ratio 須介於 [0, 1]")
    if rules.trader_max_cargo_hops < 1 or rules.trader_max_cargo_hold_ticks < 1:
        add_issue("rules.trader_max_cargo_hops 與 max_cargo_hold_ticks 須 >= 1")
    if rules.trader_initial_stagger_max_ticks < 0:
        add_issue("rules.trader_initial_stagger_max_ticks 須 >= 0")
    if rules.trader_startup_capital_safety_multiplier < 1:
        add_issue("rules.trader_startup_capital_safety_multiplier 須 >= 1")
    if rules.trader_startup_capital_min_whole < 0:
        add_issue("rules.trader_startup_capital_min_whole 須 >= 0")
    if rules.trader_startup_capital_round_step_whole < 1:
        add_issue("rules.trader_startup_capital_round_step_whole 須 >= 1")
    if not (0 <= rules.trader_in_transit_cargo_discount_ratio <= 1):
        add_issue("rules.trader_in_transit_cargo_discount_ratio 須介於 [0, 1]")
    if not (0 <= rules.trader_planned_return_reservation_ratio <= 1):
        add_issue("rules.trader_planned_return_reservation_ratio 須介於 [0, 1]")
    if rules.trader_home_port_return_priority_multiplier < 1:
        add_issue("rules.trader_home_port_return_priority_multiplier 須 >= 1")
    if rules.trader_home_port_max_away_hops < 0:
        add_issue("rules.trader_home_port_max_away_hops 須 >= 0")
    if rules.trader_empty_reposition_vs_local_min_ratio < 1:
        add_issue("rules.trader_empty_reposition_vs_local_min_ratio 須 >= 1")
    if not (0 <= rules.trader_reposition_origin_reservation_ratio <= 1):
        add_issue("rules.trader_reposition_origin_reservation_ratio 須介於 [0, 1]")
    if not (0 <= rules.trader_voyage_consumption_projection_ratio <= 1):
        add_issue("rules.trader_voyage_consumption_projection_ratio 須介於 [0, 1]")
    if rules.trader_freshness_discount_horizon_days < 1:
        add_issue("rules.trader_freshness_discount_horizon_days 須 >= 1")
    if not (0 <= rules.trader_freshness_min_confidence_ratio <= 1):
        add_issue("rules.trader_freshness_min_confidence_ratio 須介於 [0, 1]")
    if rules.trader_dispersion_top_k < 1:
        add_issue("rules.trader_dispersion_top_k 須 >= 1")
    if not (0 <= rules.trader_dispersion_score_min_ratio <= 1):
        add_issue("rules.trader_dispersion_score_min_ratio 須介於 [0, 1]")
    if rules.trader_preventive_restock_low_stock_days < 0:
        add_issue("rules.trader_preventive_restock_low_stock_days 須 >= 0")
    if rules.trader_preventive_restock_priority_multiplier < 1:
        add_issue("rules.trader_preventive_restock_priority_multiplier 須 >= 1")
    if rules.auto_route is not None:
        ar = rules.auto_route
        if not (0 <= ar.smart_hold_buffer_pct < 100):
            add_issue("rules.auto_route.smart_hold_buffer_pct 須介於 [0, 99]")
        if not (0 <= ar.smart_hold_min_stop_share_pct <= 100):
            add_issue("rules.auto_route.smart_hold_min_stop_share_pct 須介於 [0, 100]")
        if ar.workshop_keep_safety_days < 0:
            add_issue("rules.auto_route.workshop_keep_safety_days 須 >= 0")
        if ar.workshop_unload_target_days < 0:
            add_issue("rules.auto_route.workshop_unload_target_days 須 >= 0")
        if ar.transit_warehouse_default_target_qty < 0:
            add_issue("rules.auto_route.transit_warehouse_default_target_qty 須 >= 0")
        if ar.market_demand_horizon_pad_days < 0:
            add_issue("rules.auto_route.market_demand_horizon_pad_days 須 >= 0")
        if ar.market_sell_max_consumption_days < 0:
            add_issue("rules.auto_route.market_sell_max_consumption_days 須 >= 0")
        if ar.unexplored_port_fallback_demand_qty < 0:
            add_issue("rules.auto_route.unexplored_port_fallback_demand_qty 須 >= 0")
        if not (0 <= ar.smart_hold_max_reserve_pct <= 90):
            add_issue("rules.auto_route.smart_hold_max_reserve_pct 須介於 [0, 90]")
        if ar.sell_hold_for_better_port_min_gain_bps < 0:
            add_issue("rules.auto_route.sell_hold_for_better_port_min_gain_bps 須 >= 0")
        if ar.sell_hold_lookahead_max_stops < 0:
            add_issue("rules.auto_route.sell_hold_lookahead_max_stops 須 >= 0")
        if ar.buy_min_profit_margin_bps < 0:
            add_issue("rules.auto_route.buy_min_profit_margin_bps 須 >= 0")
    if rules.trader_ai_perf is not None:
        tp = rules.trader_ai_perf
        if tp.idle_replan_cooldown_hours < 1:
            add_issue("rules.trader_ai_perf.idle_replan_cooldown_hours 須 >= 1")
        if tp.advisor_replan_interval_days < 1:
            add_issue("rules.trader_ai_perf.advisor_replan_interval_days 須 >= 1")
        if tp.max_fleet_evals_per_tick < 0:
            add_issue("rules.trader_ai_perf.max_fleet_evals_per_tick 須 >= 0")
    if rules.save_retention is not None:
        sr = rules.save_retention
        if sr.ledger_retain_days < 1:
            add_issue("rules.save_retention.ledger_retain_days 須 >= 1")
        if sr.city_expansion_max_events < 1:
            add_issue("rules.save_retention.city_expansion_max_events 須 >= 1")
        if sr.broker_macro_history_max_days < 1:
            add_issue("rules.save_retention.broker_macro_history_max_days 須 >= 1")
    if rules.broker_intel is not None:
        bi = rules.broker_intel
        if bi.reversion_horizon_days < 1:
            add_issue("rules.broker_intel.reversion_horizon_days 須 >= 1")
        if bi.stale_specialty_target_days < 0:
            add_issue("rules.broker_intel.stale_specialty_target_days 須 >= 0")
        if bi.stale_non_specialty_target_days < 0:
            add_issue("rules.broker_intel.stale_non_specialty_target_days 須 >= 0")
        if bi.unknown_port_fallback_daily_demand <= 0:
            add_issue("rules.broker_intel.unknown_port_fallback_daily_demand 須 > 0")
        if not (0 <= bi.local_departure_projection_weight <= 1):
            add_issue(
                "rules.broker_intel.local_departure_projection_weight 須介於 [0, 1]"
            )
        if bi.local_departure_horizon_days < 1:
            add_issue("rules.broker_intel.local_departure_horizon_days 須 >= 1")
        if bi.macro_stats_short_window_days < 1:
            add_issue("rules.broker_intel.macro_stats_short_window_days 須 >= 1")
        if bi.macro_stats_long_window_days < bi.macro_stats_short_window_days:
            add_issue(
                "rules.broker_intel.macro_stats_long_window_days 須 >= macro_stats_short_window_days"
            )
        if bi.macro_stats_stale_age_days < 1:
            add_issue("rules.broker_intel.macro_stats_stale_age_days 須 >= 1")

    if rules.trader_advisor is not None:
        ta = rules.trader_advisor
        if ta.review_interval_days < 1:
            add_issue("rules.trader_advisor.review_interval_days 須 >= 1")
        if ta.mandate_switch_hysteresis_ratio < 1:
            add_issue("rules.trader_advisor.mandate_switch_hysteresis_ratio 須 >= 1")
        if ta.emergency_replan_cooldown_days < 0:
            add_issue("rules.trader_advisor.emergency_replan_cooldown_days 須 >= 0")
        if ta.broken_loop_replan_delay_ticks < 0:
            add_issue("rules.trader_advisor.broken_loop_replan_delay_ticks 須 >= 0")
        if ta.broken_consecutive_unprofitable_legs < 1:
            add_issue(
                "rules.trader_advisor.broken_consecutive_unprofitable_legs 須 >= 1"
            )
        if ta.roamer_exact_shortlist_size < 1:
            add_issue("rules.trader_advisor.roamer_exact_shortlist_size 須 >= 1")
        if ta.staple_feeder_low_stock_days < 0:
            add_issue("rules.trader_advisor.staple_feeder_low_stock_days 須 >= 0")
        if ta.home_staple_deficit_stock_days < 0:
            add_issue("rules.trader_advisor.home_staple_deficit_stock_days 須 >= 0")
        if ta.home_staple_recovery_stock_days < 0:
            add_issue("rules.trader_advisor.home_staple_recovery_stock_days 須 >= 0")
        if ta.home_staple_recovery_stock_days < ta.home_staple_deficit_stock_days:
            add_issue(
                "rules.trader_advisor.home_staple_recovery_stock_days 須 >= home_staple_deficit_stock_days"
            )
        if ta.home_staple_self_rescue_bonus < 1:
            add_issue("rules.trader_advisor.home_staple_self_rescue_bonus 須 >= 1")
        if ta.staple_feeder_bonus_multiplier < 1:
            add_issue("rules.trader_advisor.staple_feeder_bonus_multiplier 須 >= 1")
        if ta.max_triangle_loops_per_anchor < 0:
            add_issue("rules.trader_advisor.max_triangle_loops_per_anchor 須 >= 0")
        if ta.triangle_neighbor_pool_size < 1:
            add_issue("rules.trader_advisor.triangle_neighbor_pool_size 須 >= 1")
        if not (1 <= ta.triangle_min_complementary_legs <= 3):
            add_issue(
                "rules.trader_advisor.triangle_min_complementary_legs 須介於 [1, 3]"
            )
        if ta.max_focus_goods_per_mandate < 1:
            add_issue("rules.trader_advisor.max_focus_goods_per_mandate 須 >= 1")
        if not (0 <= ta.liner_fleet_ratio <= 1):
            add_issue("rules.trader_advisor.liner_fleet_ratio 須介於 [0, 1]")
        if ta.score_scale < 1:
            add_issue("rules.trader_advisor.score_scale 須 >= 1")
        if ta.burn_memory_horizon_days < 1:
            add_issue("rules.trader_advisor.burn_memory_horizon_days 須 >= 1")
        if not (0 <= ta.burn_realization_threshold <= 1):
            add_issue("rules.trader_advisor.burn_realization_threshold 須介於 [0, 1]")
        if not (0 <= ta.burn_initial_discount_ratio <= 1):
            add_issue("rules.trader_advisor.burn_initial_discount_ratio 須介於 [0, 1]")
        if ta.algebraic_dest_depth_days <= 0:
            add_issue("rules.trader_advisor.algebraic_dest_depth_days 須 > 0")
        for map_label, map_val in (
            ("distance_exponent_by_archetype", ta.distance_exponent_by_archetype),
            (
                "staple_score_multiplier_by_archetype",
                ta.staple_score_multiplier_by_archetype,
            ),
            (
                "trunk_specialty_multiplier_by_archetype",
                ta.trunk_specialty_multiplier_by_archetype,
            ),
            (
                "urgent_shortage_multiplier_by_archetype",
                ta.urgent_shortage_multiplier_by_archetype,
            ),
        ):
            for arch in MerchantArchetype:
                if arch not in map_val:
                    add_issue(f"rules.trader_advisor.{map_label} 缺少流派 {arch.value!r}")
                elif map_val[arch] <= 0:
                    add_issue(
                        f"rules.trader_advisor.{map_label}[{arch.value!r}] 須 > 0"
                    )
    for tier in VALID_TIERS:
        if tier not in rules.standard_workshop_max_workers_by_tier:
            add_issue(f"rules.standard_workshop_max_workers_by_tier 缺少層級 {tier}")
        elif rules.standard_workshop_max_workers_by_tier[tier] < 1:
            add_issue(
                f"rules.standard_workshop_max_workers_by_tier[{tier}] 須 >= 1"
            )
    if rules.default_good_cargo_space <= 0:
        add_issue("rules.default_good_cargo_space 須 > 0")
    if rules.sailor_wage_per_day < 0:
        add_issue("rules.sailor_wage_per_day 須 >= 0")

    ce = rules.city_expansion
    if ce.decision_interval_days < 1:
        add_issue("rules.city_expansion.decision_interval_days 須 >= 1")
    if ce.housing_standard_beds < 1:
        add_issue("rules.city_expansion.housing_standard_beds 須 >= 1")
    inner_sc = ce.housing_zone_scores.get(HousingZoneRing.INNER_CORE.value)
    outer_sc = ce.housing_zone_scores.get(HousingZoneRing.CITY_OUTER.value)
    suburb_sc = ce.housing_zone_scores.get(HousingZoneRing.SUBURB.value)
    if inner_sc is None or outer_sc is None or suburb_sc is None:
        add_issue(
            "rules.city_expansion.housing_zone_scores 須包含 inner_core, city_outer, suburb"
        )
    elif not (inner_sc > outer_sc > suburb_sc >= 0):
        add_issue(
            "rules.city_expansion.housing_zone_scores 須滿足 inner_core > city_outer > suburb >= 0"
        )
    for ring_key in (HousingZoneRing.INNER_CORE.value, HousingZoneRing.CITY_OUTER.value):
        ratio = ce.housing_zone_vacant_ratios.get(ring_key)
        if ratio is None or ratio < 0:
            add_issue(
                f"rules.city_expansion.housing_zone_vacant_ratios[{ring_key!r}] 須 >= 0"
            )
    if not (0 < ce.housing_occupancy_trigger_ratio <= 1):
        add_issue("rules.city_expansion.housing_occupancy_trigger_ratio 須介於 (0, 1]")
    if not (0 <= ce.housing_min_actual_occupancy_ratio <= 1):
        add_issue("rules.city_expansion.housing_min_actual_occupancy_ratio 須介於 [0, 1]")
    if ce.housing_lookahead_days < 1:
        add_issue("rules.city_expansion.housing_lookahead_days 須 >= 1")
    if ce.housing_max_new_per_review < 0:
        add_issue("rules.city_expansion.housing_max_new_per_review 須 >= 0（0 表示不限每週上限）")
    if ce.city_safety_reserve_days < 0 or ce.player_safety_reserve_days < 0:
        add_issue("rules.city_expansion safety_reserve_days 須 >= 0")
    if ce.buy_order_price_multiplier <= 0:
        add_issue("rules.city_expansion.buy_order_price_multiplier 須 > 0")
    if ce.buy_order_market_premium_multiplier < 0:
        add_issue("rules.city_expansion.buy_order_market_premium_multiplier 須 >= 0")
    if ce.initial_city_cash < 0:
        add_issue("rules.city_expansion.initial_city_cash 須 >= 0")
    if ce.city_wallet_safety_reserve < 0:
        add_issue("rules.city_expansion.city_wallet_safety_reserve 須 >= 0")

    fe = rules.trader_fleet_expansion
    if fe is not None:
        if fe.review_interval_days < 1:
            add_issue("rules.trader_fleet_expansion.review_interval_days 須 >= 1")
        if not (0 < fe.min_recent_trade_load_ratio <= 1):
            add_issue(
                "rules.trader_fleet_expansion.min_recent_trade_load_ratio 須介於 (0, 1]"
            )
        if fe.max_ships_per_fleet < 1:
            add_issue("rules.trader_fleet_expansion.max_ships_per_fleet 須 >= 1")
        if fe.max_new_ships_per_trader_per_review < 1:
            add_issue(
                "rules.trader_fleet_expansion.max_new_ships_per_trader_per_review 須 >= 1"
            )
        if fe.min_trips_since_last_expansion < 1:
            add_issue(
                "rules.trader_fleet_expansion.min_trips_since_last_expansion 須 >= 1"
            )
        if fe.cash_reserve_after_purchase < 0:
            add_issue("rules.trader_fleet_expansion.cash_reserve_after_purchase 須 >= 0")
        if fe.working_capital_per_existing_ship < 0:
            add_issue(
                "rules.trader_fleet_expansion.working_capital_per_existing_ship 須 >= 0"
            )
        for st_id, cost in fe.ship_purchase_cost_by_type.items():
            if st_id not in known_ship_ids:
                add_issue(
                    f"rules.trader_fleet_expansion.ship_purchase_cost_by_type 含未知船型 {st_id!r}"
                )
            elif cost <= 0:
                add_issue(
                    f"rules.trader_fleet_expansion.ship_purchase_cost_by_type[{st_id!r}] 須 > 0"
                )
    if (
        ce.housing_buy_order_priority_rank < 0
        or ce.workshop_buy_order_priority_rank <= ce.housing_buy_order_priority_rank
    ):
        add_issue("rules.city_expansion buy_order_priority_rank 須滿足 0 <= 住宅 < 工坊")
    if ce.housing_build_days < 1 or ce.workshop_build_days < 1:
        add_issue("rules.city_expansion housing_build_days 與 workshop_build_days 須 >= 1")
    if ce.construction_cash_cost_ratio_of_materials < 0:
        add_issue(
            "rules.city_expansion.construction_cash_cost_ratio_of_materials 須 >= 0"
        )
    if (
        ce.housing_construction_cash_cost_ratio_of_materials is not None
        and ce.housing_construction_cash_cost_ratio_of_materials < 0
    ):
        add_issue(
            "rules.city_expansion.housing_construction_cash_cost_ratio_of_materials 須 >= 0"
        )
    if ce.workshop_construction_cash_cost_ratio_of_materials_by_tier is not None:
        for t_lvl, r_val in (
            ce.workshop_construction_cash_cost_ratio_of_materials_by_tier.items()
        ):
            if t_lvl not in (1, 2, 3) or r_val < 0:
                add_issue(
                    "rules.city_expansion.workshop_construction_cash_cost_ratio_of_materials_by_tier"
                    f"[{t_lvl}] 須為 1/2/3 且 >= 0"
                )
    if rules.land_rent is not None:
        lr = rules.land_rent
        for req_z in (
            HousingZoneRing.INNER_CORE.value,
            HousingZoneRing.CITY_OUTER.value,
            HousingZoneRing.SUBURB.value,
        ):
            z_val = lr.housing_daily_by_zone.get(req_z)
            if z_val is None or z_val < 0:
                add_issue(
                    f"rules.land_rent.housing_daily_by_zone[{req_z!r}] 缺少或小於 0"
                )
        for t_lvl in VALID_TIERS:
            t_val = lr.workshop_daily_by_tier.get(t_lvl)
            if t_val is None or t_val < 0:
                add_issue(
                    f"rules.land_rent.workshop_daily_by_tier[{t_lvl}] 缺少或小於 0"
                )
    if not ce.housing_build_materials:
        add_issue("rules.city_expansion.housing_build_materials 不可為空")
    else:
        for gid, amt in ce.housing_build_materials.items():
            if not gid or amt <= 0:
                add_issue(f"rules.city_expansion.housing_build_materials[{gid!r}] 須 > 0")
    for tier in VALID_TIERS:
        t_mats = ce.workshop_build_materials_by_tier.get(tier)
        if not t_mats:
            add_issue(
                f"rules.city_expansion.workshop_build_materials_by_tier 缺少層級 {tier}"
            )
        else:
            for gid, amt in t_mats.items():
                if not gid or amt <= 0:
                    add_issue(
                        f"rules.city_expansion.workshop_build_materials_by_tier[{tier}][{gid!r}] 須 > 0"
                    )
    if not (0 < ce.workshop_capacity_band_step <= 1):
        add_issue("rules.city_expansion.workshop_capacity_band_step 須介於 (0, 1]")
    if (
        ce.workshop_expansion_cooldown_days < 0
        or ce.workshop_hot_expansion_cooldown_days < 0
    ):
        add_issue("rules.city_expansion 擴廠冷卻天數須 >= 0")
    if not (0 < ce.existing_workshop_min_occupancy_ratio <= 1):
        add_issue(
            "rules.city_expansion.existing_workshop_min_occupancy_ratio 須介於 (0, 1]"
        )
    if ce.signal_window_days < 1:
        add_issue("rules.city_expansion.signal_window_days 須 >= 1")
    if ce.high_price_ratio_of_base < 1 or ce.hot_shortage_price_ratio_of_base < 1:
        add_issue(
            "rules.city_expansion high_price_ratio_of_base 與 hot_shortage_price_ratio_of_base 須 >= 1"
        )
    if not (0 < ce.local_shortage_band_day_ratio <= 1):
        add_issue("rules.city_expansion.local_shortage_band_day_ratio 須介於 (0, 1]")
    if ce.local_tight_stock_days < 0 or ce.export_local_max_stock_days < 0:
        add_issue(
            "rules.city_expansion local_tight_stock_days 與 export_local_max_stock_days 須 >= 0"
        )
    if ce.startup_zero_to_one_warmup_days < 0 or ce.intel_max_age_days < 0:
        add_issue(
            "rules.city_expansion startup_zero_to_one_warmup_days 與 intel_max_age_days 須 >= 0"
        )
    if ce.min_external_consumer_ports < 1:
        add_issue("rules.city_expansion.min_external_consumer_ports 須 >= 1")
    if ce.min_external_producer_ports < 1:
        add_issue("rules.city_expansion.min_external_producer_ports 須 >= 1")
    if not (0 < ce.external_shortage_port_ratio <= 1):
        add_issue("rules.city_expansion.external_shortage_port_ratio 須介於 (0, 1]")
    if not (0 < ce.external_producer_glut_port_ratio <= 1):
        add_issue(
            "rules.city_expansion.external_producer_glut_port_ratio 須介於 (0, 1]"
        )
    if ce.external_priority_bonus_weight < 0:
        add_issue("rules.city_expansion.external_priority_bonus_weight 須 >= 0")
    if ce.min_expansion_margin_ratio < 0:
        add_issue("rules.city_expansion.min_expansion_margin_ratio 須 >= 0")
    if ce.upgrade_base_lookahead_days < 1 or ce.upgrade_base_min_people < 0:
        add_issue("rules.city_expansion upgrade_base 參數不合法")
    if (
        ce.workshop_post_start_grace_days < 0
        or ce.workshop_severe_post_start_grace_days < 0
        or ce.workshop_mothball_cooldown_days < 0
    ):
        add_issue("rules.city_expansion grace/cooldown 天數須 >= 0")
    if (
        ce.loss_window_days < 1
        or ce.loss_days_trigger < 1
        or ce.loss_days_trigger > ce.loss_window_days
    ):
        add_issue("rules.city_expansion loss_window_days / loss_days_trigger 不合法")
    if ce.severe_loss_margin_threshold > 0:
        add_issue("rules.city_expansion.severe_loss_margin_threshold 須 <= 0")
    if (
        ce.severe_loss_days_trigger < 1
        or ce.severe_loss_days_trigger > ce.loss_window_days
    ):
        add_issue("rules.city_expansion.severe_loss_days_trigger 須介於 [1, loss_window_days]")
    if ce.mothball_extreme_glut_stock_days < 0:
        add_issue("rules.city_expansion.mothball_extreme_glut_stock_days 須 >= 0")
    if (
        ce.workshop_reopen_cooldown_days < 0
        or ce.workshop_t1_emergency_reopen_cooldown_days < 0
    ):
        add_issue("rules.city_expansion reopen 冷卻天數須 >= 0")
    if (
        ce.reopen_min_input_buffer_days < 0
        or ce.reopen_local_max_stock_days < 0
        or ce.reopen_export_max_stock_days < 0
    ):
        add_issue("rules.city_expansion reopen 天數門檻須 >= 0")
    if ce.ping_pong_window_days < 1:
        add_issue("rules.city_expansion.ping_pong_window_days 須 >= 1")
    if ce.workshop_chronic_loss_bypass_glut_days < 0:
        add_issue("rules.city_expansion.workshop_chronic_loss_bypass_glut_days 須 >= 0")
    if ce.lord_fallback_housing_occupancy_ratio is not None and not (
        0 < ce.lord_fallback_housing_occupancy_ratio <= 1
    ):
        add_issue("rules.city_expansion.lord_fallback_housing_occupancy_ratio 須介於 (0, 1]")
    if ce.excess_market_direct_buy_max_base_ratio < 0:
        add_issue("rules.city_expansion.excess_market_direct_buy_max_base_ratio 須 >= 0")
    if ce.band4_glut_throttle_trigger_stock_days < 1:
        add_issue("rules.city_expansion.band4_glut_throttle_trigger_stock_days 須 >= 1")
    if (
        ce.band4_glut_throttle_recover_stock_days < 0
        or ce.band4_glut_throttle_recover_stock_days
        > ce.band4_glut_throttle_trigger_stock_days
    ):
        add_issue(
            "rules.city_expansion.band4_glut_throttle_recover_stock_days 須介於 [0, trigger_stock_days]"
        )
    if ce.band4_glut_throttle_zero_consume_daily_output_mult < 1:
        add_issue(
            "rules.city_expansion.band4_glut_throttle_zero_consume_daily_output_mult 須 >= 1"
        )
    if not (0 <= ce.band4_glut_throttle_output_rate_bps <= 10000):
        add_issue("rules.city_expansion.band4_glut_throttle_output_rate_bps 須介於 [0, 10000]")
    for eg in ce.band4_glut_exempt_goods:
        if not isinstance(eg, str) or not eg:
            add_issue("rules.city_expansion.band4_glut_exempt_goods 項目須為非空字串")
    if not isinstance(ce.price_floor_stop_bleed_enabled, bool):
        add_issue("rules.city_expansion.price_floor_stop_bleed_enabled 須為布林值")
    if ce.price_floor_stop_bleed_ratio_of_base <= 0:
        add_issue("rules.city_expansion.price_floor_stop_bleed_ratio_of_base 須 > 0")
    if isinstance(ce.price_floor_stop_bleed_days_trigger, bool) or ce.price_floor_stop_bleed_days_trigger < 1:
        add_issue("rules.city_expansion.price_floor_stop_bleed_days_trigger 須 >= 1")
    if ce.price_floor_stop_bleed_min_stock_days < 0:
        add_issue("rules.city_expansion.price_floor_stop_bleed_min_stock_days 須 >= 0")
    if isinstance(ce.price_floor_stop_bleed_grace_days, bool) or ce.price_floor_stop_bleed_grace_days < 0:
        add_issue("rules.city_expansion.price_floor_stop_bleed_grace_days 須 >= 0")
    if isinstance(ce.price_floor_stop_bleed_cooldown_days, bool) or ce.price_floor_stop_bleed_cooldown_days < 0:
        add_issue("rules.city_expansion.price_floor_stop_bleed_cooldown_days 須 >= 0")
    if ce.price_floor_reopen_min_price_ratio_of_base < 0:
        add_issue("rules.city_expansion.price_floor_reopen_min_price_ratio_of_base 須 >= 0")
    wr_en_v: Any = ce.workshop_rebuild_enabled
    if not isinstance(wr_en_v, bool):
        add_issue("rules.city_expansion.workshop_rebuild_enabled 須為布林值")
    if ce.workshop_rebuild_cash_cost_multiplier <= 0:
        add_issue("rules.city_expansion.workshop_rebuild_cash_cost_multiplier 須 > 0")
    if isinstance(ce.workshop_rebuild_cooldown_days, bool) or ce.workshop_rebuild_cooldown_days < 0:
        add_issue("rules.city_expansion.workshop_rebuild_cooldown_days 須 >= 0")
    if isinstance(ce.workshop_rebuild_loss_window_days, bool) or ce.workshop_rebuild_loss_window_days < 1:
        add_issue("rules.city_expansion.workshop_rebuild_loss_window_days 須 >= 1")
    if ce.workshop_rebuild_ai_material_buffer_multiplier < 0:
        add_issue("rules.city_expansion.workshop_rebuild_ai_material_buffer_multiplier 須 >= 0")
    if rules.official_staple_service_raw is not None:
        os_raw_v: Any = rules.official_staple_service_raw
        if not isinstance(os_raw_v, Mapping):
            add_issue("rules.official_staple_service 須為 JSON 物件")
        else:
            _validate_official_staple_commercial_rules(os_raw_v, add_issue)
    if rules.market_share_titles is not None:
        ms = rules.market_share_titles
        for bps_k, bps_v in (
            ("city_min_share_bps", ms.city_min_share_bps),
            ("circle_min_share_bps", ms.circle_min_share_bps),
            ("world_min_share_bps", ms.world_min_share_bps),
        ):
            if isinstance(bps_v, bool) or not isinstance(bps_v, int) or not (0 <= bps_v <= 10000):
                add_issue(f"rules.market_share_titles.{bps_k} 須介於 [0, 10000]")
        for cnt_k, cnt_v in (
            ("city_min_workshops", ms.city_min_workshops),
            ("circle_min_workshops", ms.circle_min_workshops),
            ("circle_reveal_min_explored_ports", ms.circle_reveal_min_explored_ports),
            ("world_min_workshops", ms.world_min_workshops),
            ("world_reveal_min_explored_ports", ms.world_reveal_min_explored_ports),
        ):
            if isinstance(cnt_v, bool) or not isinstance(cnt_v, int) or cnt_v < 1:
                add_issue(f"rules.market_share_titles.{cnt_k} 須 >= 1")
        if not isinstance(ms.default_merchant_title, str) or not ms.default_merchant_title.strip():
            add_issue("rules.market_share_titles.default_merchant_title 須為非空字串")
        if not isinstance(ms.world_good_titles, Mapping) or not ms.world_good_titles:
            add_issue("rules.market_share_titles.world_good_titles 須為非空 JSON 物件")
    if rules.trader_shipbuilding_ordnance_urgent_priority_mult < 1:
        add_issue("rules.trader_ai.shipbuilding_ordnance_urgent_priority_mult 須 >= 1")
    if rules.trader_band4_glut_export_priority_mult < 1:
        add_issue("rules.trader_ai.band4_glut_export_priority_mult 須 >= 1")
    if rules.warehouse_keeper_default_max_stock_cap < 0:
        add_issue("rules.warehouse_keeper.default_max_stock_cap 須 >= 0")
    if rules.steward_normal_message_auto_archive_days < 0:
        add_issue("rules.steward_comms.normal_message_auto_archive_days 須 >= 0")

    if rules.rival_tycoon_raw is not None:
        if not isinstance(rules.rival_tycoon_raw, Mapping):
            add_issue("rules.rival_tycoon 須為 JSON 物件")
        else:
            _validate_rival_tycoon_profiles(rules.rival_tycoon_raw, add_issue)

    hw = rules.hull_wear_repair
    if hw is not None:
        if hw.hull_scale < 1:
            add_issue("rules.hull_wear_repair.hull_scale 須 >= 1")
        for fname, val in (
            ("natural_wear_floor_ratio", hw.natural_wear_floor_ratio),
            ("yellow_zone_upper_ratio", hw.yellow_zone_upper_ratio),
            ("yellow_min_speed_ratio", hw.yellow_min_speed_ratio),
            ("red_zone_mandatory_ratio", hw.red_zone_mandatory_ratio),
            ("routine_repair_threshold_ratio", hw.routine_repair_threshold_ratio),
            ("routine_repair_target_ratio", hw.routine_repair_target_ratio),
            ("emergency_repair_target_ratio", hw.emergency_repair_target_ratio),
            ("default_city_revenue_share", hw.default_city_revenue_share),
            ("default_gov_revenue_share", hw.default_gov_revenue_share),
            ("default_mars_revenue_share", hw.default_mars_revenue_share),
            ("default_dockyard_revenue_share", hw.default_dockyard_revenue_share),
        ):
            if val < 0 or val > 1:
                add_issue(f"rules.hull_wear_repair.{fname} 須介於 [0, 1]")
        if hw.natural_wear_floor_ratio > hw.red_zone_mandatory_ratio:
            add_issue(
                "rules.hull_wear_repair.natural_wear_floor_ratio 須 <= red_zone_mandatory_ratio"
            )
        if not (hw.red_zone_mandatory_ratio < hw.yellow_zone_upper_ratio <= 1):
            add_issue(
                "rules.hull_wear_repair 須滿足 0 <= red_zone_mandatory_ratio < yellow_zone_upper_ratio <= 1"
            )
        if hw.yellow_min_speed_ratio <= 0:
            add_issue("rules.hull_wear_repair.yellow_min_speed_ratio 須 > 0")
        if not (hw.red_zone_mandatory_ratio < hw.emergency_repair_target_ratio <= 1):
            add_issue(
                "rules.hull_wear_repair 須滿足 red_zone_mandatory_ratio < emergency_repair_target_ratio <= 1"
            )
        if (
            hw.routine_repair_threshold_ratio <= 0
            or hw.routine_repair_target_ratio <= 0
            or hw.routine_repair_threshold_ratio > hw.routine_repair_target_ratio
        ):
            add_issue(
                "rules.hull_wear_repair routine_repair_threshold_ratio 須在 (0, routine_repair_target_ratio]"
            )
        if (
            hw.full_repair_cost_ratio_of_ship_price < 0
            or hw.red_zone_repair_hours_per_pct < 0
            or hw.yellow_zone_repair_hours_per_pct < 0
            or hw.green_zone_repair_hours_per_pct < 0
            or hw.routine_repair_working_capital_per_fleet_ship < 0
        ):
            add_issue("rules.hull_wear_repair 費用比率、修船時薪與周轉金底線不可為負")
        if (
            hw.default_dockyard_price_multiplier <= 0
            or hw.default_dockyard_speed_multiplier <= 0
        ):
            add_issue(
                "rules.hull_wear_repair default_dockyard_price_multiplier 與 speed_multiplier 須 > 0"
            )
        share_sum = (
            hw.default_city_revenue_share
            + hw.default_gov_revenue_share
            + hw.default_mars_revenue_share
            + hw.default_dockyard_revenue_share
        )
        if share_sum != Fraction(1, 1):
            add_issue(
                f"rules.hull_wear_repair 預設四方分流比例總和須為 1，實際為 {share_sum}"
            )

    hl = rules.harbor_lighterage
    if hl is not None:
        if hl.extra_stay_ticks < 0:
            add_issue("rules.harbor_lighterage.extra_stay_ticks 須 >= 0")
        if hl.fee_per_deep_cargo_capacity < 0:
            add_issue("rules.harbor_lighterage.fee_per_deep_cargo_capacity 須 >= 0")
        for fname, val in (
            ("default_lighterage_revenue_share", hl.default_lighterage_revenue_share),
            ("default_city_revenue_share", hl.default_city_revenue_share),
            ("default_gov_revenue_share", hl.default_gov_revenue_share),
            ("default_mars_revenue_share", hl.default_mars_revenue_share),
        ):
            if val < 0 or val > 1:
                add_issue(f"rules.harbor_lighterage.{fname} 須介於 [0, 1]")
        hl_sum = (
            hl.default_lighterage_revenue_share
            + hl.default_city_revenue_share
            + hl.default_gov_revenue_share
            + hl.default_mars_revenue_share
        )
        if hl_sum != Fraction(1, 1):
            add_issue(
                f"rules.harbor_lighterage 預設四方分流比例總和須為 1，實際為 {hl_sum}"
            )


def validate_world_data(bundle: WorldDataBundle) -> tuple[str, ...]:
    """對完整世界資料執行全套靜態防呆檢驗，回傳錯誤訊息清單（空 tuple 表示全數通過）。"""
    issues: list[str] = []
    add = issues.append
    rules = bundle.rules

    # 1. 全域規則邊界檢查
    _validate_rules(
        rules,
        add,
        known_ship_ids=frozenset(st.ship_type_id for st in bundle.ship_types),
    )

    # 2. 貨物基本檢驗
    if not bundle.goods:
        add("goods 不可為空")
    goods_map: dict[str, GoodData] = {}
    for g in bundle.goods:
        if g.good_id in goods_map:
            add(f"goods 重複編號：{g.good_id!r}")
        else:
            goods_map[g.good_id] = g
        if g.tier not in VALID_TIERS:
            add(f"good {g.good_id!r}: tier={g.tier} 非法（僅允許 {VALID_TIERS}）")
        if g.base_price <= 0:
            add(f"good {g.good_id!r}: base_price 須 > 0")
        if g.elasticity <= 0:
            add(f"good {g.good_id!r}: elasticity 須 > 0")
        if g.cargo_space <= 0:
            add(f"good {g.good_id!r}: cargo_space 須 > 0")
        floor = g.resolved_floor(rules.default_floor_ratio_of_base)
        ceiling = g.resolved_ceiling(rules.default_ceiling_ratio_of_base)
        if not (0 <= floor < g.base_price):
            add(
                f"good {g.good_id!r}: floor={floor} 須滿足 0 <= floor < base_price={g.base_price}"
            )
        if ceiling <= g.base_price:
            add(
                f"good {g.good_id!r}: ceiling={ceiling} 須 > base_price={g.base_price}"
            )

    active_goods = {g.good_id: g for g in bundle.goods if g.active_in_simulation}
    if not active_goods:
        add("至少須有 1 種啟用中（active_in_simulation=true）的貨物")
    for mrr_gid, mrr_val in rules.min_reference_rates_by_good.items():
        if mrr_gid not in goods_map:
            add(f"rules.min_reference_rates_by_good 含未知貨物：{mrr_gid!r}")
        if mrr_val < 0:
            add(f"rules.min_reference_rates_by_good[{mrr_gid!r}] 須 >= 0")
    for eg in rules.city_expansion.band4_glut_exempt_goods:
        if isinstance(eg, str) and eg and eg not in goods_map:
            add(f"rules.city_expansion.band4_glut_exempt_goods 含未知貨物：{eg!r}")
    if rules.market_share_titles is not None:
        wgt = rules.market_share_titles.world_good_titles
        for ag_id in sorted(active_goods.keys()):
            title_val = wgt.get(ag_id)
            if not isinstance(title_val, str) or not title_val.strip():
                add(
                    f"rules.market_share_titles.world_good_titles 缺少啟用貨物封號：{ag_id!r}"
                )

    for mat_gid, mat_amt in rules.city_expansion.housing_build_materials.items():
        if mat_gid not in goods_map:
            add(f"city_expansion.housing_build_materials: 未知貨物 {mat_gid!r}")
        elif mat_gid not in active_goods:
            add(
                f"city_expansion.housing_build_materials: 不可使用未啟用貨物 {mat_gid!r}"
            )
        if mat_amt <= 0:
            add(f"city_expansion.housing_build_materials[{mat_gid!r}] 須 > 0")
    for tier, mats in rules.city_expansion.workshop_build_materials_by_tier.items():
        for mat_gid, mat_amt in mats.items():
            if mat_gid not in goods_map:
                add(
                    f"city_expansion.workshop_build_materials_by_tier[{tier}]: 未知貨物 {mat_gid!r}"
                )
            elif mat_gid not in active_goods:
                add(
                    f"city_expansion.workshop_build_materials_by_tier[{tier}]: 不可使用未啟用貨物 {mat_gid!r}"
                )
            if mat_amt <= 0:
                add(
                    f"city_expansion.workshop_build_materials_by_tier[{tier}][{mat_gid!r}] 須 > 0"
                )

    # 3. 配方基本檢驗與 DAG / B2 檢驗
    recipes_map: dict[str, RecipeData] = {}
    recipes_by_good: dict[str, list[RecipeData]] = {}
    for r in bundle.recipes:
        if r.recipe_id in recipes_map:
            add(f"recipes 重複編號：{r.recipe_id!r}")
        else:
            recipes_map[r.recipe_id] = r
        if r.output_good_id not in goods_map:
            add(f"recipe {r.recipe_id!r}: 未知產出貨物 {r.output_good_id!r}")
            continue
        recipes_by_good.setdefault(r.output_good_id, []).append(r)

        out_good = goods_map[r.output_good_id]
        if r.worker_class not in EMPLOYABLE_CLASSES:
            add(f"recipe {r.recipe_id!r}: 工人階層 {r.worker_class.value} 不可參與就業")
        elif out_good.tier in _TIER_TO_WORKER_CLASS and r.worker_class is not _TIER_TO_WORKER_CLASS[out_good.tier]:
            add(
                f"recipe {r.recipe_id!r}: 工人階層 {r.worker_class.value} "
                f"與貨物層級 tier={out_good.tier} 不符"
            )
        if r.output_per_worker_per_day <= 0:
            add(f"recipe {r.recipe_id!r}: output_per_worker_per_day 須 > 0")

        for inp_gid, inp_qty in r.inputs_per_worker_per_day.items():
            if inp_gid not in goods_map:
                add(f"recipe {r.recipe_id!r}: 未知原料 {inp_gid!r}")
            elif out_good.active_in_simulation and not goods_map[inp_gid].active_in_simulation:
                add(
                    f"recipe {r.recipe_id!r}: 啟用貨物 {out_good.good_id!r} "
                    f"不可依賴未啟用預留原料 {inp_gid!r}"
                )
            if inp_qty <= 0:
                add(f"recipe {r.recipe_id!r}: 原料 {inp_gid!r} 用量須 > 0")

    for gid in goods_map:
        if gid not in recipes_by_good:
            add(f"good {gid!r}: 缺乏對應工坊生產配方")

    _, cyclic_goods = _recipe_topo_sort(bundle.recipes, goods_map)
    if cyclic_goods:
        add(f"recipes 存在循環依賴：{sorted(cyclic_goods)}")
    elif all(gid in recipes_by_good for gid in goods_map) and all(
        cls in rules.wages_by_class for cls in EMPLOYABLE_CLASSES
    ):
        try:
            min_costs = compute_min_production_costs(bundle)
            for gid, g in goods_map.items():
                if gid not in min_costs:
                    add(f"B2: 無法計算貨物 {gid!r} 之最低理論成本")
                    continue
                floor = g.resolved_floor(rules.default_floor_ratio_of_base)
                min_cost = min_costs[gid]
                if not (floor < min_cost):
                    add(
                        f"B2 刷錢風險：good {gid!r} 地板價 {floor} 不低於最低成本 {min_cost}"
                    )
                if not (min_cost < g.base_price):
                    add(
                        f"good {gid!r}: 最低理論成本 {min_cost} 應低於基準價 {g.base_price}"
                    )
            proc_costs = compute_base_price_processing_costs(bundle)
            for gid, g in goods_map.items():
                has_inputs = any(
                    r.inputs_per_worker_per_day
                    for r in bundle.recipes
                    if r.output_good_id == gid
                )
                if not has_inputs or gid not in proc_costs:
                    continue
                proc_cost = proc_costs[gid]
                required_price = proc_cost * (
                    Fraction(1) + rules.min_processing_base_margin_ratio
                )
                if g.base_price < required_price:
                    add(
                        f"加工毛利不足：good {gid!r} 基準價 {g.base_price} "
                        f"低於所需最低基準價 {required_price}（按原料基準價＋工資成本 {proc_cost}）"
                    )
        except WorldDataValidationError as exc:
            for item in exc.issues:
                add(item)

    # 4. 消費階梯與「不雞生蛋」檢驗
    cons = bundle.consumption
    for cls in RESIDENT_SUPPLY_PRIORITY:
        if cls not in cons.per_capita_daily:
            add(f"consumption.per_capita_daily 缺少階層 {cls.value}")
        if cls not in cons.necessity_shortage_penalties:
            add(f"consumption.necessity_shortage_penalties 缺少階層 {cls.value}")
        if cls not in cons.consumer_good_bonuses:
            add(f"consumption.consumer_good_bonuses 缺少階層 {cls.value}")

    for cls, gmap in cons.per_capita_daily.items():
        for gid, amt in gmap.items():
            if gid not in goods_map:
                add(f"consumption.per_capita_daily[{cls.value}]: 未知貨物 {gid!r}")
            elif gid not in active_goods:
                add(
                    f"consumption.per_capita_daily[{cls.value}]: 不可消耗未啟用預留貨物 {gid!r}"
                )
            if amt < 0:
                add(f"consumption.per_capita_daily[{cls.value}][{gid!r}] 不可為負")

    necessity_sets: dict[ResidentClass, set[str]] = {}
    consumer_sets: dict[ResidentClass, set[str]] = {}
    for cls in RESIDENT_SUPPLY_PRIORITY:
        pen_map = cons.necessity_shortage_penalties.get(cls, {})
        bon_map = cons.consumer_good_bonuses.get(cls, {})
        per_cap = cons.per_capita_daily.get(cls, {})
        nec_set: set[str] = set()
        con_set: set[str] = set()
        for gid, w in pen_map.items():
            if gid not in active_goods:
                add(
                    f"consumption.necessity_shortage_penalties[{cls.value}]: "
                    f"貨物 {gid!r} 不存在或未啟用"
                )
            if w <= 0:
                add(
                    f"consumption.necessity_shortage_penalties[{cls.value}][{gid!r}] 須 > 0"
                )
            if per_cap.get(gid, Fraction(0)) <= 0:
                add(
                    f"consumption[{cls.value}]: 必需品 {gid!r} 之每人每日消耗量須 > 0"
                )
            nec_set.add(gid)
        for gid, b in bon_map.items():
            if gid not in active_goods:
                add(
                    f"consumption.consumer_good_bonuses[{cls.value}]: "
                    f"貨物 {gid!r} 不存在或未啟用"
                )
            if b <= 0:
                add(
                    f"consumption.consumer_good_bonuses[{cls.value}][{gid!r}] 須 > 0"
                )
            if per_cap.get(gid, Fraction(0)) <= 0:
                add(
                    f"consumption[{cls.value}]: 消費品 {gid!r} 之每人每日消耗量須 > 0"
                )
            con_set.add(gid)
        overlap = nec_set & con_set
        if overlap:
            add(f"consumption[{cls.value}]: 貨物同時為必需品與消費品：{sorted(overlap)}")
        necessity_sets[cls] = nec_set
        consumer_sets[cls] = con_set

        # 不雞生蛋規則：本階層任何必需品或消費品，必須能由不高於本階層的工坊生產
        for gid in sorted(nec_set | con_set):
            prod_recipes = recipes_by_good.get(gid, [])
            if not any(
                _CLASS_RANK[r.worker_class] <= _CLASS_RANK[cls] for r in prod_recipes
            ):
                add(
                    f"違反不雞生蛋原則：階層 {cls.value} 所需貨物 {gid!r} "
                    f"不可僅由高於本階層之工坊生產"
                )

    if consumer_sets.get(ResidentClass.RICH):
        add("consumption.consumer_good_bonuses[rich] 必須為空（富戶無額外消費品）")

    for cls in (ResidentClass.POOR, ResidentClass.MIDDLE, ResidentClass.ELITE):
        bonus_sum = sum(cons.consumer_good_bonuses.get(cls, {}).values())
        if rules.base_cap + bonus_sum < rules.sat_max:
            add(
                f"階層 {cls.value} 消費品加成總和不足以達到滿意度上限："
                f"base_cap({rules.base_cap}) + bonus({bonus_sum}) < sat_max({rules.sat_max})"
            )

    ladder_pairs = (
        (ResidentClass.POOR, ResidentClass.MIDDLE),
        (ResidentClass.MIDDLE, ResidentClass.ELITE),
        (ResidentClass.ELITE, ResidentClass.RICH),
    )
    for lower_cls, upper_cls in ladder_pairs:
        expected = necessity_sets[lower_cls] | consumer_sets[lower_cls]
        missing = expected - necessity_sets[upper_cls]
        if missing:
            add(
                f"消費階梯斷鏈：{upper_cls.value} 必需品未包含 {lower_cls.value} "
                f"之全部必需品與消費品，缺少：{sorted(missing)}"
            )

    # 5. 船型定位、吃水、兩段水手與建造材料規則檢驗（全面資料驅動）
    if not bundle.ship_types:
        add("ships.ship_types 不可為空")
    ship_type_ids: set[str] = set()
    ship_types_by_id: dict[str, ShipTypeData] = {}
    for st in bundle.ship_types:
        if st.ship_type_id in ship_type_ids:
            add(f"ships 重複船型編號：{st.ship_type_id!r}")
        else:
            ship_type_ids.add(st.ship_type_id)
            ship_types_by_id[st.ship_type_id] = st
        if st.tier is not None and st.tier not in VALID_TIERS:
            add(f"ship {st.ship_type_id!r}: tier={st.tier} 非法")
        raw_role_val: Any = st.ship_role
        if not isinstance(raw_role_val, ShipRole):
            add(f"ship {st.ship_type_id!r}: 非法船型角色 {st.ship_role!r}")
        raw_draft_val: Any = st.draft_class
        if not isinstance(raw_draft_val, DraftClass):
            add(f"ship {st.ship_type_id!r}: 非法吃水等級 {st.draft_class!r}")
        if st.speed_cells_per_tick <= 0:
            add(f"ship {st.ship_type_id!r}: speed_cells_per_tick 須 > 0")
        if st.cargo_capacity <= 0:
            add(f"ship {st.ship_type_id!r}: cargo_capacity 須 > 0")
        if st.min_crew < 1:
            add(f"ship {st.ship_type_id!r}: min_crew 須 >= 1")
        if st.standard_crew < st.min_crew:
            add(
                f"ship {st.ship_type_id!r}: standard_crew ({st.standard_crew}) "
                f"不可低於 min_crew ({st.min_crew})"
            )
        if st.max_crew < st.standard_crew:
            add(
                f"ship {st.ship_type_id!r}: max_crew ({st.max_crew}) "
                f"不可低於 standard_crew ({st.standard_crew})"
            )
        if st.max_hull <= 0:
            add(f"ship {st.ship_type_id!r}: max_hull 須 > 0")
        elif rules.hull_wear_repair is not None:
            hull_scaled = st.max_hull * rules.hull_wear_repair.hull_scale
            if hull_scaled.denominator != 1 or hull_scaled.numerator < 1:
                add(
                    f"ship {st.ship_type_id!r}: max_hull * hull_scale 須為正整數"
                )
        if st.base_wear_rate_per_sailing_day < 0:
            add(
                f"ship {st.ship_type_id!r}: base_wear_rate_per_sailing_day 須 >= 0"
            )
        if st.rough_sea_wear_factor < 0:
            add(f"ship {st.ship_type_id!r}: rough_sea_wear_factor 須 >= 0")
        if st.repair_cost_multiplier <= 0:
            add(f"ship {st.ship_type_id!r}: repair_cost_multiplier 須 > 0")
        if st.deterrence_rating < 0:
            add(f"ship {st.ship_type_id!r}: deterrence_rating 須 >= 0")
        if st.boarding_mult <= 0:
            add(f"ship {st.ship_type_id!r}: boarding_mult 須 > 0")
        if st.cannons < 0:
            add(f"ship {st.ship_type_id!r}: cannons 須 >= 0")

        eff_price = st.effective_reference_price
        if st.reference_price < 0 or st.base_price < 0:
            add(f"ship {st.ship_type_id!r}: reference_price / base_price 不可為負")
        elif (
            st.reference_price > 0
            and st.base_price > 0
            and st.reference_price != st.base_price
        ):
            add(
                f"ship {st.ship_type_id!r}: reference_price ({st.reference_price}) "
                f"與 base_price ({st.base_price}) 不一致"
            )
        elif eff_price <= 0:
            add(f"ship {st.ship_type_id!r}: reference_price 須 > 0")
        elif (
            rules.trader_fleet_expansion is not None
            and st.ship_type_id in rules.trader_fleet_expansion.ship_purchase_cost_by_type
        ):
            exp_cost = rules.trader_fleet_expansion.ship_purchase_cost_by_type[
                st.ship_type_id
            ]
            if eff_price != exp_cost:
                add(
                    f"ship {st.ship_type_id!r}: reference_price ({eff_price}) "
                    f"與 fleet_expansion.ship_purchase_cost_by_type ({exp_cost}) 不一致"
                )

        for mat_gid, amt in st.build_materials.items():
            if mat_gid not in goods_map:
                add(f"ship {st.ship_type_id!r}: 未知造船材料 {mat_gid!r}")
            if amt <= 0:
                add(f"ship {st.ship_type_id!r}: 造船材料 {mat_gid!r} 數量須 > 0")

        if st.ship_role is ShipRole.PIRATE_EXCLUSIVE and st.buildable:
            add(f"ship {st.ship_type_id!r}: 海盜專屬船型須設 buildable=false")
        if st.build_days < 0:
            add(f"ship {st.ship_type_id!r}: build_days 須 >= 0")
        if not st.buildable and st.build_days != 0:
            add(f"不可建造船型 {st.ship_type_id!r} 之 build_days 須為 0")
        if st.buildable:
            if bundle.rules.shipbuilding is not None and st.build_days < 1:
                add(f"可建造船型 {st.ship_type_id!r} 不可缺少或低於 1 天 build_days")
            if not st.build_materials:
                add(f"可建造船型 {st.ship_type_id!r} 不可缺少 build_materials")
            if st.cannons > 0:
                mat_cannon = st.build_materials.get(CANNON_GOOD_ID)
                if mat_cannon != Fraction(st.cannons, 1):
                    add(
                        f"火炮船型 {st.ship_type_id!r} 造船材料 {CANNON_GOOD_ID!r}={mat_cannon} "
                        f"須等於 cannons={st.cannons}"
                    )
            elif CANNON_GOOD_ID in st.build_materials:
                add(
                    f"無炮船型 {st.ship_type_id!r} (cannons=0) 材料不可包含 {CANNON_GOOD_ID!r}"
                )
        if st.ship_role is ShipRole.WARSHIP and st.cannons <= 0 and st.boarding_mult <= 1:
            add(f"戰艦船型 {st.ship_type_id!r} 須具備 cannons > 0 或 boarding_mult > 1")

    # 6. 政權、海圖節點、航道與強連通檢驗
    wm = bundle.world_map
    if not wm.governments:
        add("world_map.governments 不可為空")
    gov_ids: set[str] = set()
    for gov in wm.governments:
        if gov.gov_id in gov_ids:
            add(f"world_map.governments 重複編號：{gov.gov_id!r}")
        else:
            gov_ids.add(gov.gov_id)
        if gov.default_trade_tax_rate < 0:
            add(f"government {gov.gov_id!r}: default_trade_tax_rate 須 >= 0")

    node_map: dict[str, SeaNodeData] = {}
    for node in wm.nodes:
        if node.node_id in node_map:
            add(f"world_map.nodes 重複編號：{node.node_id!r}")
        else:
            node_map[node.node_id] = node

    adj: dict[str, list[str]] = {nid: [] for nid in node_map}
    directed_edges: set[tuple[str, str]] = set()
    for lane in wm.lanes:
        if lane.from_node_id not in node_map:
            add(f"lane 起點未知：{lane.from_node_id!r}")
            continue
        if lane.to_node_id not in node_map:
            add(f"lane 終點未知：{lane.to_node_id!r}")
            continue
        if lane.from_node_id == lane.to_node_id:
            add(f"lane 禁止自環：{lane.from_node_id!r}")
            continue
        if lane.distance_cells <= 0:
            add(f"lane ({lane.from_node_id}->{lane.to_node_id}) distance_cells 須 > 0")
        if lane.sea_condition_wear_mult < 0:
            add(
                f"lane ({lane.from_node_id}->{lane.to_node_id}) sea_condition_wear_mult 須 >= 0"
            )
        pairs = [(lane.from_node_id, lane.to_node_id)]
        if lane.bidirectional:
            pairs.append((lane.to_node_id, lane.from_node_id))
        for u, v in pairs:
            if (u, v) in directed_edges:
                add(f"lane 重複有向邊：{u!r} -> {v!r}")
            else:
                directed_edges.add((u, v))
                adj[u].append(v)

    # 7. 城市、港口一一對應、人口/床位/工坊、全圖強連通與啟用貨物全覆蓋
    if not wm.cities:
        add("world_map.cities 不可為空")
    city_ids: set[str] = set()
    housing_ids_global: set[str] = set()
    workshop_ids_global: set[str] = set()
    produced_active_goods: set[str] = set()

    for city in wm.cities:
        if city.city_id in city_ids:
            add(f"world_map.cities 重複城市編號：{city.city_id!r}")
        else:
            city_ids.add(city.city_id)
        if city.gov_id not in gov_ids:
            add(f"city {city.city_id!r}: 未知政權 {city.gov_id!r}")
        if city.trade_tax_rate < 0:
            add(f"city {city.city_id!r}: trade_tax_rate 須 >= 0")
        if city.city_trade_tax_share is not None and not (
            0 <= city.city_trade_tax_share <= 1
        ):
            add(f"city {city.city_id!r}: city_trade_tax_share 須介於 [0, 1]")
        if city.initial_cash is not None and city.initial_cash < 0:
            add(f"city {city.city_id!r}: initial_cash 不可為負")
        if city.governor_account is not None:
            raw_ga = city.governor_account.strip()
            if not raw_ga:
                add(f"city {city.city_id!r}: governor_account 不可為空白字串")
            elif ":" in raw_ga:
                ga_type_str, ga_eid = raw_ga.split(":", 1)
                try:
                    ga_at = AccountType(ga_type_str)
                except ValueError:
                    add(
                        f"city {city.city_id!r}: governor_account 未知帳戶類型 {ga_type_str!r}"
                    )
                else:
                    if ga_at not in (AccountType.PLAYER, AccountType.TRADER):
                        add(
                            f"city {city.city_id!r}: governor_account 僅限 PLAYER 或 TRADER，不可為 {ga_at.value}"
                        )
                    if not ga_eid:
                        add(f"city {city.city_id!r}: governor_account entity_id 不可為空")
        if city.shipyard is not None:
            sy = city.shipyard
            if sy.owner_account_type not in (
                AccountType.DOCKYARD,
                AccountType.CITY,
                AccountType.GOV,
                AccountType.PLAYER,
                AccountType.MARS_POOL,
            ):
                add(
                    f"city {city.city_id!r}.shipyard: 非法業主帳戶類型 {sy.owner_account_type!r}"
                )
            if not sy.owner_entity_id:
                add(f"city {city.city_id!r}.shipyard: owner_entity_id 不可為空")
            if sy.price_multiplier is not None and sy.price_multiplier <= 0:
                add(f"city {city.city_id!r}.shipyard: price_multiplier 須 > 0")
            if sy.speed_multiplier is not None and sy.speed_multiplier <= 0:
                add(f"city {city.city_id!r}.shipyard: speed_multiplier 須 > 0")
            if rules.hull_wear_repair is not None:
                hw = rules.hull_wear_repair
                cs = (
                    hw.default_city_revenue_share
                    if sy.city_revenue_share is None
                    else sy.city_revenue_share
                )
                gs = (
                    hw.default_gov_revenue_share
                    if sy.gov_revenue_share is None
                    else sy.gov_revenue_share
                )
                ms = (
                    hw.default_mars_revenue_share
                    if sy.mars_revenue_share is None
                    else sy.mars_revenue_share
                )
                ds = (
                    hw.default_dockyard_revenue_share
                    if sy.dockyard_revenue_share is None
                    else sy.dockyard_revenue_share
                )
                if any(s < 0 or s > 1 for s in (cs, gs, ms, ds)) or (
                    cs + gs + ms + ds != Fraction(1, 1)
                ):
                    add(
                        f"city {city.city_id!r}.shipyard: 四方修船分流比例須皆在 [0, 1] 且總和為 1"
                    )

        raw_depth_val: Any = city.harbor_depth
        if not isinstance(raw_depth_val, HarborDepth):
            add(f"city {city.city_id!r}: 非法港口水深 {city.harbor_depth!r}")
        if city.lighterage is not None:
            lt = city.lighterage
            if lt.owner_account_type not in (
                AccountType.LIGHTERAGE,
                AccountType.CITY,
                AccountType.GOV,
                AccountType.PLAYER,
                AccountType.MARS_POOL,
            ):
                add(
                    f"city {city.city_id!r}.lighterage: 非法業主帳戶類型 {lt.owner_account_type!r}"
                )
            if not lt.owner_entity_id:
                add(f"city {city.city_id!r}.lighterage: owner_entity_id 不可為空")
            if rules.harbor_lighterage is not None:
                hl = rules.harbor_lighterage
                lt_ls = (
                    hl.default_lighterage_revenue_share
                    if lt.lighterage_revenue_share is None
                    else lt.lighterage_revenue_share
                )
                lt_cs = (
                    hl.default_city_revenue_share
                    if lt.city_revenue_share is None
                    else lt.city_revenue_share
                )
                lt_gs = (
                    hl.default_gov_revenue_share
                    if lt.gov_revenue_share is None
                    else lt.gov_revenue_share
                )
                lt_ms = (
                    hl.default_mars_revenue_share
                    if lt.mars_revenue_share is None
                    else lt.mars_revenue_share
                )
                if any(s < 0 or s > 1 for s in (lt_ls, lt_cs, lt_gs, lt_ms)) or (
                    lt_ls + lt_cs + lt_gs + lt_ms != Fraction(1, 1)
                ):
                    add(
                        f"city {city.city_id!r}.lighterage: 四方駁船分流比例須皆在 [0, 1] 且總和為 1"
                    )

        if not city.specialty_goods:
            add(f"city {city.city_id!r}: specialty_goods 不可為空")
        seen_specs: set[str] = set()
        for sg in city.specialty_goods:
            if sg in seen_specs:
                add(f"city {city.city_id!r}: 特產重複 {sg!r}")
            seen_specs.add(sg)
            if sg not in goods_map:
                add(f"city {city.city_id!r}: 未知特產貨物 {sg!r}")

        total_pop = 0
        for cls in RESIDENT_SUPPLY_PRIORITY:
            cnt = city.initial_populations.get(cls, 0)
            if cnt < 0:
                add(f"city {city.city_id!r}: 階層 {cls.value} 初始人口不可為負")
            total_pop += cnt

        if not city.housing_buildings:
            add(f"city {city.city_id!r}: 至少須有一棟住宅建築")
        total_beds = 0
        std_housing_beds = rules.city_expansion.housing_standard_beds
        for hb in city.housing_buildings:
            if hb.building_id in housing_ids_global:
                add(f"住宅建築重複編號：{hb.building_id!r}")
            housing_ids_global.add(hb.building_id)
            if hb.beds < 0:
                add(f"city {city.city_id!r} 住宅 {hb.building_id!r}: beds 不可為負")
            elif hb.beds != std_housing_beds:
                add(
                    f"city {city.city_id!r} 住宅 {hb.building_id!r}: "
                    f"beds={hb.beds} 必須等於標準床位 {std_housing_beds}"
                )
            total_beds += hb.beds
        if total_pop > total_beds:
            add(
                f"city {city.city_id!r}: 初始總人口 {total_pop} 超過總床位 {total_beds}"
            )

        total_employed = 0
        for ws in city.workshops:
            if ws.workshop_id in workshop_ids_global:
                add(f"工坊重複編號：{ws.workshop_id!r}")
            workshop_ids_global.add(ws.workshop_id)
            if ws.recipe_id not in recipes_map:
                add(f"city {city.city_id!r} 工坊 {ws.workshop_id!r}: 未知配方 {ws.recipe_id!r}")
                continue
            recipe = recipes_map[ws.recipe_id]
            ws_out_good = goods_map.get(recipe.output_good_id)
            if ws_out_good is not None:
                if not ws_out_good.active_in_simulation:
                    add(
                        f"city {city.city_id!r} 工坊 {ws.workshop_id!r}: "
                        f"不可啟用預留貨物 {ws_out_good.good_id!r} 之工坊"
                    )
                else:
                    produced_active_goods.add(ws_out_good.good_id)
            if ws.max_workers < 1:
                add(f"city {city.city_id!r} 工坊 {ws.workshop_id!r}: max_workers 須 >= 1")
            elif (
                ws_out_good is not None
                and ws_out_good.tier in rules.standard_workshop_max_workers_by_tier
            ):
                std_max = rules.standard_workshop_max_workers_by_tier[ws_out_good.tier]
                if ws.max_workers != std_max:
                    add(
                        f"city {city.city_id!r} 工坊 {ws.workshop_id!r}: "
                        f"第 {ws_out_good.tier} 級標準工坊滿編須為 {std_max} 人，實際為 {ws.max_workers}"
                    )
            if not (0 <= ws.active_workers <= ws.max_workers):
                add(
                    f"city {city.city_id!r} 工坊 {ws.workshop_id!r}: "
                    f"active_workers={ws.active_workers} 須介於 [0, {ws.max_workers}]"
                )
            total_employed += ws.active_workers

        total_employable = (
            city.initial_populations.get(ResidentClass.POOR, 0)
            + city.initial_populations.get(ResidentClass.MIDDLE, 0)
            + city.initial_populations.get(ResidentClass.ELITE, 0)
        )
        if total_employed > total_employable:
            add(
                f"city {city.city_id!r}: 統一勞力池在職人數 {total_employed} "
                f"超過可就業初始人口 {total_employable}"
            )

        for gid, amt in city.initial_stocks.items():
            if gid not in active_goods:
                add(f"city {city.city_id!r}: 初始庫存包含未知或未啟用貨物 {gid!r}")
            if amt < 0:
                add(f"city {city.city_id!r}: 初始庫存 {gid!r} 不可為負")

    port_ids = {
        nid for nid, node in node_map.items() if node.node_type is SeaNodeType.PORT
    }
    if city_ids != port_ids:
        missing_in_cities = sorted(port_ids - city_ids)
        missing_in_ports = sorted(city_ids - port_ids)
        if missing_in_cities:
            add(f"海圖 PORT 節點未在 cities 中定義：{missing_in_cities}")
        if missing_in_ports:
            add(f"cities 未在海圖中註冊為 PORT 節點：{missing_in_ports}")

    # 檢查所有港口是否強連通（任意兩港皆可互相到達）
    if len(port_ids) > 1:
        sorted_ports = sorted(port_ids)
        for origin in sorted_ports:
            visited: set[str] = {origin}
            q: deque[str] = deque([origin])
            while q:
                cur = q.popleft()
                for nxt in adj.get(cur, ()):
                    if nxt not in visited:
                        visited.add(nxt)
                        q.append(nxt)
            unreachable = sorted(port_ids - visited)
            if unreachable:
                add(f"海圖連通性失敗：港口 {origin!r} 無法航達 {unreachable}")

    unproduced = sorted(set(active_goods.keys()) - produced_active_goods)
    if unproduced:
        add(f"全海圖缺乏工坊生產以下啟用貨物：{unproduced}")

    # 8. 散商與船隊初始化檢驗
    trader_ids: set[str] = set()
    fleet_ids: set[str] = set()
    ship_ids: set[str] = set()
    for tr in wm.traders:
        if tr.trader_id in trader_ids:
            add(f"world_map.traders 重複編號：{tr.trader_id!r}")
        trader_ids.add(tr.trader_id)
        raw_arch_val: Any = tr.archetype
        if not isinstance(raw_arch_val, MerchantArchetype):
            add(f"trader {tr.trader_id!r}: 非法流派 {tr.archetype!r}")
        if tr.initial_cash < 0:
            add(f"trader {tr.trader_id!r}: initial_cash 不可為負")
        for fl in tr.fleets:
            if fl.fleet_id in fleet_ids:
                add(f"world_map.traders 重複船隊編號：{fl.fleet_id!r}")
            fleet_ids.add(fl.fleet_id)
            if fl.home_port_id not in port_ids:
                add(f"fleet {fl.fleet_id!r}: 未知母港 {fl.home_port_id!r}")
            if not fl.ships:
                add(f"fleet {fl.fleet_id!r}: 船隊至少須包含 1 艘船")
            for sh in fl.ships:
                if sh.ship_id in ship_ids:
                    add(f"world_map.traders 重複船隻編號：{sh.ship_id!r}")
                ship_ids.add(sh.ship_id)
                if sh.ship_type_id not in ship_type_ids:
                    add(f"ship {sh.ship_id!r}: 未知船型 {sh.ship_type_id!r}")
                else:
                    sh_spec = ship_types_by_id[sh.ship_type_id]
                    if not sh_spec.buildable or sh_spec.ship_role not in AI_MERCHANT_SHIP_ROLES:
                        add(
                            f"ship {sh.ship_id!r}: 散商初始船隊僅允許配置可建造商船／武裝商船，"
                            f"不可配置 {sh.ship_type_id!r} (role={sh_spec.ship_role.value}, buildable={sh_spec.buildable})"
                        )

    # 9. L4C 動態造船、造船廠三級錨點與戰船產地覆蓋檢驗
    sb_rules = bundle.rules.shipbuilding
    if sb_rules is not None:
        if set(sb_rules.shipyard_tiers.keys()) != set(ShipyardTier):
            add("shipbuilding.shipyard_tiers 須完整覆蓋 small / medium / large 三級")
        else:
            for sy_tier_key, t_spec in sb_rules.shipyard_tiers.items():
                if t_spec.slipways < 1:
                    add(
                        f"shipbuilding.shipyard_tiers.{sy_tier_key.value}.slipways 須 >= 1"
                    )
                if t_spec.max_active_orders < t_spec.slipways:
                    add(
                        f"shipbuilding.shipyard_tiers.{sy_tier_key.value}.max_active_orders "
                        f"({t_spec.max_active_orders}) 不可小於 slipways ({t_spec.slipways})"
                    )
        if sb_rules.unactivated_material_cost_multiplier < 0:
            add("shipbuilding.unactivated_material_cost_multiplier 須 >= 0")
        if sb_rules.city_safety_reserve_days < 0:
            add("shipbuilding.city_safety_reserve_days 須 >= 0")
        if sb_rules.buy_order_price_multiplier <= 0:
            add("shipbuilding.buy_order_price_multiplier 須 > 0")
        if sb_rules.buy_order_market_premium_multiplier < 1:
            add("shipbuilding.buy_order_market_premium_multiplier 須 >= 1")
        if sb_rules.buy_order_escalation_grace_days < 0:
            add("shipbuilding.buy_order_escalation_grace_days 須 >= 0")
        if sb_rules.buy_order_escalation_step_days < 1:
            add("shipbuilding.buy_order_escalation_step_days 須 >= 1")
        if sb_rules.buy_order_escalation_step_increment < 0:
            add("shipbuilding.buy_order_escalation_step_increment 須 >= 0")
        if sb_rules.buy_order_max_price_multiplier < sb_rules.buy_order_price_multiplier:
            add(
                "shipbuilding.buy_order_max_price_multiplier 須 >= buy_order_price_multiplier"
            )
        if sb_rules.buy_order_priority_rank < 0:
            add("shipbuilding.buy_order_priority_rank 須 >= 0")
        if sb_rules.max_concurrent_orders_per_trader < 1:
            add("shipbuilding.max_concurrent_orders_per_trader 須 >= 1")
        if sb_rules.max_concurrent_orders_per_fleet < 1:
            add("shipbuilding.max_concurrent_orders_per_fleet 須 >= 1")
        if sb_rules.order_seek_redirect_days < 1:
            add("shipbuilding.order_seek_redirect_days 須 >= 1")
        if sb_rules.pickup_overdue_redirect_days < 1:
            add("shipbuilding.pickup_overdue_redirect_days 須 >= 1")
        if sb_rules.long_gather_warning_days < 1:
            add("shipbuilding.long_gather_warning_days 須 >= 1")

        for city in wm.cities:
            if city.shipyard_tier is None:
                add(
                    f"city {city.city_id!r}: 缺少 shipyard_tier（須為 small / medium / large）"
                )
            if not city.shipyard_regions or any(
                not isinstance(reg, str) or not reg.strip()
                for reg in city.shipyard_regions
            ):
                add(
                    f"city {city.city_id!r}: shipyard_regions 不可為空且不可含空白字串"
                )
            if city.governor_account is not None and not city.governor_account.strip():
                add(f"city {city.city_id!r}: governor_account 不可為空白字串")

        for st in bundle.ship_types:
            if not st.buildable:
                continue
            if st.ship_role in AI_MERCHANT_SHIP_ROLES:
                continue
            if sb_rules.enforce_warship_origin_region:
                if not st.origin_region:
                    add(f"可建戰船 {st.ship_type_id!r}: 不可缺少 origin_region")
                    continue
                supported = any(
                    (
                        st.draft_class is DraftClass.SHALLOW
                        or city.harbor_depth is HarborDepth.DEEP
                    )
                    and st.origin_region in city.shipyard_regions
                    for city in wm.cities
                )
                if not supported:
                    add(
                        f"可建戰船 {st.ship_type_id!r} (draft={st.draft_class.value}, "
                        f"region={st.origin_region!r}) 在全海圖無合資格可造港口"
                    )

    return tuple(issues)


def _validate_official_staple_commercial_rules(
    os_raw: Mapping[str, Any], add_issue: Callable[[str], None]
) -> None:
    stock_days: Fraction | None = None
    target_days: Fraction | None = None
    if "commercial_emergency_stock_days" in os_raw:
        try:
            stock_days = parse_exact_fraction(
                os_raw["commercial_emergency_stock_days"],
                field_name="official_staple_service.commercial_emergency_stock_days",
            )
            if stock_days < 0:
                add_issue(
                    "rules.official_staple_service.commercial_emergency_stock_days 須 >= 0"
                )
        except ValueError as exc:
            add_issue(f"rules.{exc}")
    if "commercial_emergency_target_stock_days" in os_raw:
        try:
            target_days = parse_exact_fraction(
                os_raw["commercial_emergency_target_stock_days"],
                field_name="official_staple_service.commercial_emergency_target_stock_days",
            )
            if target_days < 0:
                add_issue(
                    "rules.official_staple_service.commercial_emergency_target_stock_days 須 >= 0"
                )
        except ValueError as exc:
            add_issue(f"rules.{exc}")
    if stock_days is not None and target_days is not None and target_days < stock_days:
        add_issue(
            "rules.official_staple_service.commercial_emergency_target_stock_days 須 >= commercial_emergency_stock_days"
        )
    if "commercial_origin_min_reserve_days" in os_raw:
        try:
            origin_min = parse_exact_fraction(
                os_raw["commercial_origin_min_reserve_days"],
                field_name="official_staple_service.commercial_origin_min_reserve_days",
            )
            if origin_min < 0:
                add_issue(
                    "rules.official_staple_service.commercial_origin_min_reserve_days 須 >= 0"
                )
        except ValueError as exc:
            add_issue(f"rules.{exc}")
    if "commercial_route_cooldown_ticks" in os_raw:
        cd_v = os_raw["commercial_route_cooldown_ticks"]
        if isinstance(cd_v, bool) or not isinstance(cd_v, int) or cd_v < 0:
            add_issue(
                "rules.official_staple_service.commercial_route_cooldown_ticks 須為 >= 0 整數"
            )


def _validate_rival_tycoon_w1a_int_bounds(
    d: Mapping[str, Any], prefix: str, add_issue: Callable[[str], None]
) -> None:
    if "max_tramp_fleets" in d:
        v = d["max_tramp_fleets"]
        if isinstance(v, bool) or not isinstance(v, int) or v < 0:
            add_issue(f"{prefix}.max_tramp_fleets 須為 >= 0 整數")
    if "max_goods_per_dispatch" in d:
        mg = d["max_goods_per_dispatch"]
        if isinstance(mg, bool) or not isinstance(mg, int) or mg < 0:
            add_issue(f"{prefix}.max_goods_per_dispatch 須為 >= 0 整數")
    for pos_k in (
        "liner_review_interval_days",
        "liner_empty_loop_replan_threshold",
        "max_concurrent_shipbuilding_orders_per_rival",
        "initial_fleet_review_min_day_min",
        "initial_fleet_review_min_day_max",
    ):
        if pos_k in d:
            pv = d[pos_k]
            if isinstance(pv, bool) or not isinstance(pv, int) or pv < 1:
                add_issue(f"{prefix}.{pos_k} 須為 >= 1 整數")
    if (
        "initial_fleet_review_min_day_min" in d
        and "initial_fleet_review_min_day_max" in d
    ):
        ir_min = d["initial_fleet_review_min_day_min"]
        ir_max = d["initial_fleet_review_min_day_max"]
        if (
            not isinstance(ir_min, bool)
            and isinstance(ir_min, int)
            and not isinstance(ir_max, bool)
            and isinstance(ir_max, int)
            and ir_min >= 1
            and ir_max < ir_min
        ):
            add_issue(
                f"{prefix} 須滿足 1 <= initial_fleet_review_min_day_min <= initial_fleet_review_min_day_max"
            )
    for nn_k in ("shipyard_queue_penalty_per_order", "shipyard_material_full_bonus"):
        if nn_k in d:
            nv = d[nn_k]
            if isinstance(nv, bool) or not isinstance(nv, int) or nv < 0:
                add_issue(f"{prefix}.{nn_k} 須為 >= 0 整數")
    if "shipyard_light_fallback_material_threshold_pct" in d:
        pct_v = d["shipyard_light_fallback_material_threshold_pct"]
        if (
            isinstance(pct_v, bool)
            or not isinstance(pct_v, int)
            or not (0 <= pct_v <= 100)
        ):
            add_issue(
                f"{prefix}.shipyard_light_fallback_material_threshold_pct 須為介於 [0, 100] 之整數"
            )


def _validate_rival_tycoon_profiles(
    rt_raw: Mapping[str, Any], add_issue: Callable[[str], None]
) -> None:
    if "property_acquisition_enabled" in rt_raw and not isinstance(
        rt_raw["property_acquisition_enabled"], bool
    ):
        add_issue("rules.rival_tycoon.property_acquisition_enabled 須為布林值")
    if "forbid_acquiring_player_properties" in rt_raw and not isinstance(
        rt_raw["forbid_acquiring_player_properties"], bool
    ):
        add_issue("rules.rival_tycoon.forbid_acquiring_player_properties 須為布林值")
    _validate_rival_tycoon_w1a_int_bounds(rt_raw, "rules.rival_tycoon", add_issue)

    diff_presets = rt_raw.get("difficulty_presets")
    tf_profiles = rt_raw.get("trade_fleet_profiles")
    ind_profiles = rt_raw.get("industry_profiles")
    pol_profiles = rt_raw.get("politics_profiles")

    if tf_profiles is not None:
        if not isinstance(tf_profiles, Mapping):
            add_issue("rules.rival_tycoon.trade_fleet_profiles 須為 JSON 物件")
        else:
            for pid, pval in tf_profiles.items():
                if not isinstance(pval, Mapping):
                    add_issue(f"rules.rival_tycoon.trade_fleet_profiles.{pid} 須為 JSON 物件")
                    continue
                d_min = pval.get("port_dwell_min_ticks", 0)
                d_max = pval.get("port_dwell_max_ticks", 0)
                if (
                    isinstance(d_min, bool)
                    or not isinstance(d_min, int)
                    or isinstance(d_max, bool)
                    or not isinstance(d_max, int)
                    or d_min < 0
                    or d_max < d_min
                ):
                    add_issue(
                        f"rules.rival_tycoon.trade_fleet_profiles.{pid} 須滿足 0 <= port_dwell_min_ticks <= port_dwell_max_ticks"
                    )
                for req_pos in (
                    "fleet_review_interval_days",
                    "max_orders_per_review",
                    "max_fleets_general",
                    "max_fleets_wealthy",
                    "max_ships_per_fleet",
                ):
                    if req_pos in pval:
                        v = pval[req_pos]
                        if isinstance(v, bool) or not isinstance(v, int) or v < 1:
                            add_issue(
                                f"rules.rival_tycoon.trade_fleet_profiles.{pid}.{req_pos} 須為 >= 1 整數"
                            )
                if (
                    isinstance(pval.get("max_fleets_general"), int)
                    and isinstance(pval.get("max_fleets_wealthy"), int)
                    and pval["max_fleets_wealthy"] < pval["max_fleets_general"]
                ):
                    add_issue(
                        f"rules.rival_tycoon.trade_fleet_profiles.{pid} max_fleets_wealthy 須 >= max_fleets_general"
                    )
                _validate_rival_tycoon_w1a_int_bounds(
                    pval, f"rules.rival_tycoon.trade_fleet_profiles.{pid}", add_issue
                )

    if ind_profiles is not None:
        if not isinstance(ind_profiles, Mapping):
            add_issue("rules.rival_tycoon.industry_profiles 須為 JSON 物件")
        else:
            for pid, pval in ind_profiles.items():
                if not isinstance(pval, Mapping):
                    add_issue(f"rules.rival_tycoon.industry_profiles.{pid} 須為 JSON 物件")
                    continue
                if "industrial_expansion_enabled" in pval and not isinstance(
                    pval["industrial_expansion_enabled"], bool
                ):
                    add_issue(
                        f"rules.rival_tycoon.industry_profiles.{pid}.industrial_expansion_enabled 須為布林值"
                    )
                for req_nn in (
                    "industrial_review_interval_days",
                    "max_warehouses_general",
                    "max_warehouses_wealthy",
                    "greenfield_max_workshops_per_city",
                    "max_industrial_liner_fleets_general",
                    "max_industrial_liner_fleets_wealthy",
                ):
                    if req_nn in pval:
                        v = pval[req_nn]
                        if isinstance(v, bool) or not isinstance(v, int) or v < 0:
                            add_issue(
                                f"rules.rival_tycoon.industry_profiles.{pid}.{req_nn} 須為 >= 0 整數"
                            )
                _validate_rival_tycoon_w1a_int_bounds(
                    pval, f"rules.rival_tycoon.industry_profiles.{pid}", add_issue
                )

    if pol_profiles is not None:
        if not isinstance(pol_profiles, Mapping):
            add_issue("rules.rival_tycoon.politics_profiles 須為 JSON 物件")
        else:
            for pid, pval in pol_profiles.items():
                if not isinstance(pval, Mapping):
                    add_issue(f"rules.rival_tycoon.politics_profiles.{pid} 須為 JSON 物件")
                    continue
                for bk in (
                    "ai_governor_allow_tariff_hike",
                    "ai_governor_anti_rival_defense_enabled",
                ):
                    if bk in pval and not isinstance(pval[bk], bool):
                        add_issue(
                            f"rules.rival_tycoon.politics_profiles.{pid}.{bk} 須為布林值"
                        )
                mult_raw = pval.get("ai_governor_max_workshop_land_rent_mult", "")
                if mult_raw not in (None, ""):
                    try:
                        mult_f = parse_exact_fraction(
                            mult_raw,
                            field_name=f"rival_tycoon.politics_profiles.{pid}.ai_governor_max_workshop_land_rent_mult",
                        )
                        if mult_f <= 0:
                            add_issue(
                                f"rules.rival_tycoon.politics_profiles.{pid}.ai_governor_max_workshop_land_rent_mult 須 > 0"
                            )
                    except ValueError as exc:
                        add_issue(f"rules.{exc}")

    if diff_presets is not None:
        if not isinstance(diff_presets, Mapping):
            add_issue("rules.rival_tycoon.difficulty_presets 須為 JSON 物件")
        else:
            def_dp = rt_raw.get("default_difficulty_preset")
            if def_dp is not None and (
                not isinstance(def_dp, str) or def_dp not in diff_presets
            ):
                add_issue(
                    f"rules.rival_tycoon.default_difficulty_preset {def_dp!r} 不在 difficulty_presets 中"
                )
            for dpid, dpval in diff_presets.items():
                if not isinstance(dpval, Mapping):
                    add_issue(f"rules.rival_tycoon.difficulty_presets.{dpid} 須為 JSON 物件")
                    continue
                if isinstance(tf_profiles, Mapping) and dpval.get("trade_fleet") not in tf_profiles:
                    add_issue(
                        f"rules.rival_tycoon.difficulty_presets.{dpid}.trade_fleet 無效"
                    )
                if isinstance(ind_profiles, Mapping) and dpval.get("industry") not in ind_profiles:
                    add_issue(
                        f"rules.rival_tycoon.difficulty_presets.{dpid}.industry 無效"
                    )
                if isinstance(pol_profiles, Mapping) and dpval.get("politics") not in pol_profiles:
                    add_issue(
                        f"rules.rival_tycoon.difficulty_presets.{dpid}.politics 無效"
                    )


def resolve_rival_3d_profile(
    rt_raw: Mapping[str, Any] | None,
    *,
    rival_difficulty_preset: str | None = None,
    rival_trade_fleet_profile: str | None = None,
    rival_industry_profile: str | None = None,
    rival_politics_profile: str | None = None,
    legacy_aggression_override: str | None = None,
) -> tuple[str, str, str, str, dict[str, Any]]:
    """解析宿敵總難度與三維度設定檔，回傳 (diff, tf, ind, pol, merged_rt_raw)。"""
    merged: dict[str, Any] = dict(rt_raw) if isinstance(rt_raw, Mapping) else {}
    diff_presets = merged.get("difficulty_presets")
    tf_profiles = merged.get("trade_fleet_profiles")
    ind_profiles = merged.get("industry_profiles")
    pol_profiles = merged.get("politics_profiles")

    if not isinstance(diff_presets, Mapping) or not diff_presets:
        return (
            rival_difficulty_preset or str(merged.get("default_difficulty_preset", "standard")),
            rival_trade_fleet_profile or "",
            rival_industry_profile or "",
            rival_politics_profile or "",
            merged,
        )

    def_diff = str(merged.get("default_difficulty_preset", "standard"))
    if def_diff not in diff_presets:
        def_diff = next(iter(diff_presets.keys()))

    has_3d_override = any(
        x is not None and str(x) != ""
        for x in (
            rival_difficulty_preset,
            rival_trade_fleet_profile,
            rival_industry_profile,
            rival_politics_profile,
        )
    )

    if rival_difficulty_preset and rival_difficulty_preset in diff_presets:
        base_diff = rival_difficulty_preset
    elif legacy_aggression_override and not has_3d_override:
        base_diff = def_diff
    else:
        base_diff = def_diff

    base_entry = diff_presets.get(base_diff, {})
    eff_tf = (
        rival_trade_fleet_profile
        if (
            rival_trade_fleet_profile
            and isinstance(tf_profiles, Mapping)
            and rival_trade_fleet_profile in tf_profiles
        )
        else str(base_entry.get("trade_fleet", ""))
    )
    eff_ind = (
        rival_industry_profile
        if (
            rival_industry_profile
            and isinstance(ind_profiles, Mapping)
            and rival_industry_profile in ind_profiles
        )
        else str(base_entry.get("industry", ""))
    )
    eff_pol = (
        rival_politics_profile
        if (
            rival_politics_profile
            and isinstance(pol_profiles, Mapping)
            and rival_politics_profile in pol_profiles
        )
        else str(base_entry.get("politics", ""))
    )

    eff_diff = "custom"
    for dpid, dpval in diff_presets.items():
        if (
            isinstance(dpval, Mapping)
            and str(dpval.get("trade_fleet", "")) == eff_tf
            and str(dpval.get("industry", "")) == eff_ind
            and str(dpval.get("politics", "")) == eff_pol
        ):
            eff_diff = str(dpid)
            break

    # 僅在未指定舊版 aggression 覆寫或有明確三維度覆寫時，將三維度數值攤平合併進 merged 供董事與演化器使用
    if has_3d_override or not legacy_aggression_override:
        if isinstance(tf_profiles, Mapping) and eff_tf in tf_profiles:
            tf_d = dict(tf_profiles[eff_tf])
            for k in (
                "port_dwell_min_ticks",
                "port_dwell_max_ticks",
                "max_goods_per_dispatch",
                "initial_fleet_review_min_day_min",
                "initial_fleet_review_min_day_max",
                "fleet_review_interval_days",
                "max_orders_per_review",
                "max_fleets_general",
                "max_fleets_wealthy",
                "max_ships_per_fleet",
                "max_tramp_fleets",
                "liner_review_interval_days",
                "liner_empty_loop_replan_threshold",
                "max_concurrent_shipbuilding_orders_per_rival",
                "shipyard_queue_penalty_per_order",
                "shipyard_material_full_bonus",
                "shipyard_light_fallback_material_threshold_pct",
            ):
                if k in tf_d:
                    merged[k] = tf_d[k]
        if isinstance(ind_profiles, Mapping) and eff_ind in ind_profiles:
            ind_d = dict(ind_profiles[eff_ind])
            for k in (
                "industrial_expansion_enabled",
                "industrial_review_interval_days",
                "max_warehouses_general",
                "max_warehouses_wealthy",
                "greenfield_max_workshops_per_city",
                "max_industrial_liner_fleets_general",
                "max_industrial_liner_fleets_wealthy",
                "liner_review_interval_days",
            ):
                if k in ind_d:
                    merged[k] = ind_d[k]
        if isinstance(pol_profiles, Mapping) and eff_pol in pol_profiles:
            pol_d = dict(pol_profiles[eff_pol])
            for k in (
                "ai_governor_allow_tariff_hike",
                "ai_governor_max_workshop_land_rent_mult",
                "ai_governor_anti_rival_defense_enabled",
            ):
                if k in pol_d:
                    merged[k] = pol_d[k]

    merged["difficulty_preset"] = eff_diff
    merged["trade_fleet_profile"] = eff_tf
    merged["industry_profile"] = eff_ind
    merged["politics_profile"] = eff_pol
    return eff_diff, eff_tf, eff_ind, eff_pol, merged


def assert_valid_world_data(bundle: WorldDataBundle) -> None:
    """驗證世界資料；若有任一違反即拋出 `WorldDataValidationError`。"""
    issues = validate_world_data(bundle)
    if issues:
        raise WorldDataValidationError(issues)


def build_world_from_data(
    bundle: WorldDataBundle,
    *,
    trader_allow_negative_buy_override: bool | None = None,
    initial_trader_cash_override: Fraction | None = None,
    seed_override: int | None = None,
    city_expansion_enabled_override: bool | None = None,
    broker_intel_enabled_override: bool | None = None,
    hull_wear_repair_enabled_override: bool | None = None,
    harbor_lighterage_enabled_override: bool | None = None,
    shipbuilding_enabled_override: bool | None = None,
    prefer_shallow_draft_override: bool | None = None,
    separate_city_treasury_override: bool | None = None,
    polity_governance_enabled_override: bool | None = None,
    official_procurement_enabled_override: bool | None = None,
    tavern_enabled_override: bool | None = None,
    naval_combat_enabled_override: bool | None = None,
    pirate_director_enabled_override: bool | None = None,
    rival_count: int | None = None,
    rival_starting_preset_id: str | None = None,
    rival_aggression: str | None = None,
    player_home_port_id: str | None = None,
    mirror_player_start: bool = False,
    player_starting_silver: Fraction | int | str | None = None,
    player_starting_ship_type_id: str | None = None,
    rival_difficulty_preset: str | None = None,
    rival_trade_fleet_profile: str | None = None,
    rival_industry_profile: str | None = None,
    rival_politics_profile: str | None = None,
) -> BuiltWorld:
    """依驗證過的世界資料組裝可直接執行的 `MultiCityWorld` 與全套模擬元件。"""
    assert_valid_world_data(bundle)
    rules = bundle.rules

    allow_neg_buy = (
        rules.trader_allow_negative_buy
        if trader_allow_negative_buy_override is None
        else trader_allow_negative_buy_override
    )
    effective_seed = (
        rules.trader_initial_stagger_seed if seed_override is None else seed_override
    )
    separate_treasury: bool = (
        rules.city_expansion.separate_city_treasury_enabled
        if separate_city_treasury_override is None
        else separate_city_treasury_override
    )
    eff_land_rent_enabled = bool(
        separate_treasury and rules.land_rent is not None and rules.land_rent.enabled
    )
    ce_cfg = rules.city_expansion.to_city_expansion_config(
        enabled_override=city_expansion_enabled_override,
        land_rent_enabled=eff_land_rent_enabled,
        workshop_land_rent_by_tier=(
            rules.land_rent.workshop_daily_by_tier
            if rules.land_rent is not None
            else {}
        ),
    )
    hull_cfg: HullRepairConfig | None = (
        rules.hull_wear_repair.to_hull_repair_config(
            hours_per_day=DEFAULT_HOURS_PER_DAY,
            enabled_override=hull_wear_repair_enabled_override,
        )
        if rules.hull_wear_repair is not None
        else None
    )
    lighterage_cfg: HarborLighterageConfig | None = (
        rules.harbor_lighterage.to_harbor_lighterage_config(
            enabled_override=harbor_lighterage_enabled_override,
        )
        if rules.harbor_lighterage is not None
        else None
    )
    sb_cfg: ShipbuildingConfig | None = (
        rules.shipbuilding.to_shipbuilding_config(
            enabled_override=shipbuilding_enabled_override,
        )
        if rules.shipbuilding is not None
        else None
    )
    construction_rules = rules.city_expansion.to_construction_rules_config()
    inner_zone_score = ce_cfg.housing_zone_scores[HousingZoneRing.INNER_CORE.value]
    outer_zone_score = ce_cfg.housing_zone_scores[HousingZoneRing.CITY_OUTER.value]
    suburb_zone_score = ce_cfg.housing_zone_scores[HousingZoneRing.SUBURB.value]
    inner_vacant_ratio = ce_cfg.housing_zone_vacant_ratios[HousingZoneRing.INNER_CORE.value]
    outer_vacant_ratio = ce_cfg.housing_zone_vacant_ratios[HousingZoneRing.CITY_OUTER.value]

    # 1. 建立 18 種啟用貨物之價格曲線與單位佔艙空間
    active_goods = bundle.active_goods()
    active_good_ids = tuple(sorted(g.good_id for g in active_goods))
    active_good_id_set = frozenset(active_good_ids)

    price_profiles: dict[str, GoodPriceProfile] = {}
    per_good_cargo_spaces: dict[str, Fraction] = {}
    base_prices: dict[str, Fraction] = {}
    good_tiers: dict[str, int] = {}
    goods_map = bundle.goods_by_id()
    recipes_by_out_raw = bundle.recipes_by_output_good()
    recipes_by_output: dict[str, WorkshopRecipeBlueprint] = {}
    for g in active_goods:
        price_profiles[g.good_id] = GoodPriceProfile.from_base_ratios(
            base_price=g.base_price,
            floor_ratio_of_base=rules.default_floor_ratio_of_base,
            ceiling_ratio_of_base=rules.default_ceiling_ratio_of_base,
            elasticity=g.elasticity,
            band0_width_days=rules.band0_width_days,
            band1_width_days=rules.band1_width_days,
            band2_base_width_days=rules.band2_base_width_days,
            specialty_band2_multiplier=rules.specialty_band2_multiplier,
            band2_half_swing_ratio=rules.band2_half_swing_ratio,
            band1_swing_ratio=rules.band1_swing_ratio,
            price_floor_override=g.price_floor_override,
            price_ceiling_override=g.price_ceiling_override,
        )
        per_good_cargo_spaces[g.good_id] = g.cargo_space
        base_prices[g.good_id] = g.base_price
        good_tiers[g.good_id] = g.tier
        recipe = recipes_by_out_raw[g.good_id]
        std_max_w = rules.standard_workshop_max_workers_by_tier[g.tier]
        bp_full_out = Quantity.from_fraction_floor(
            recipe.output_per_worker_per_day * Fraction(std_max_w, 1),
            rules.qty_scale,
        )
        bp_full_inputs = tuple(
            (
                inp_gid,
                Quantity.from_fraction_floor(
                    inp_qty * Fraction(std_max_w, 1),
                    rules.qty_scale,
                ),
            )
            for inp_gid, inp_qty in sorted(recipe.inputs_per_worker_per_day.items())
        )
        recipes_by_output[g.good_id] = WorkshopRecipeBlueprint(
            output_good_id=g.good_id,
            tier=g.tier,
            worker_class=recipe.worker_class,
            max_workers=std_max_w,
            full_output_qty=bp_full_out,
            full_input_demands=bp_full_inputs,
            recipe_id=recipe.recipe_id,
        )
    price_model = FiveBandPriceModel(price_profiles)

    # 2. 建立海圖
    sea_nodes = tuple(
        SeaNode(node_id=n.node_id, node_type=n.node_type, name_zh_tw=n.name_zh_tw)
        for n in bundle.world_map.nodes
    )
    sea_lanes: list[SeaLane] = []
    for lane in bundle.world_map.lanes:
        canon_id = lane.lane_id or f"{min(lane.from_node_id, lane.to_node_id)}__{max(lane.from_node_id, lane.to_node_id)}"
        fwd_pts = lane.track_points
        sea_lanes.append(
            SeaLane(
                from_node_id=lane.from_node_id,
                to_node_id=lane.to_node_id,
                distance_cells=lane.distance_cells,
                sea_condition_wear_mult=lane.sea_condition_wear_mult,
                lane_id=canon_id,
                lane_category=lane.lane_category,
                track_points=fwd_pts,
            )
        )
        if lane.bidirectional:
            sea_lanes.append(
                SeaLane(
                    from_node_id=lane.to_node_id,
                    to_node_id=lane.from_node_id,
                    distance_cells=lane.distance_cells,
                    sea_condition_wear_mult=lane.sea_condition_wear_mult,
                    lane_id=canon_id,
                    lane_category=lane.lane_category,
                    track_points=tuple(reversed(fwd_pts)),
                )
            )
    sea_chart = SeaChart(nodes=sea_nodes, lanes=tuple(sea_lanes))

    # 3. 建立分類帳、政權政府帳戶與獨立船塢業主專戶（DOCKYARD）
    ledger = Ledger(
        money_scale=rules.money_scale,
        trader_allow_negative_buy=allow_neg_buy,
    )
    gov_accounts: dict[str, AccountId] = {}
    for gov in bundle.world_map.governments:
        g_acct = AccountId(AccountType.GOV, gov.gov_id)
        ledger.register_account(g_acct, Money.zero(rules.money_scale))
        gov_accounts[gov.gov_id] = g_acct

    dockyard_accounts: dict[str, AccountId] = {}
    if hull_cfg is not None or sb_cfg is not None:
        default_dy = AccountId(AccountType.DOCKYARD, DEFAULT_DOCKYARD_ENTITY_ID)
        ledger.register_account(default_dy, Money.zero(rules.money_scale))
        dockyard_accounts[DEFAULT_DOCKYARD_ENTITY_ID] = default_dy
        for city in bundle.world_map.cities:
            if (
                city.shipyard is not None
                and city.shipyard.owner_account_type is AccountType.DOCKYARD
                and city.shipyard.owner_entity_id not in dockyard_accounts
            ):
                custom_dy = AccountId(
                    AccountType.DOCKYARD, city.shipyard.owner_entity_id
                )
                ledger.register_account(custom_dy, Money.zero(rules.money_scale))
                dockyard_accounts[city.shipyard.owner_entity_id] = custom_dy

    lighterage_accounts: dict[str, AccountId] = {}
    if lighterage_cfg is not None:
        default_lt = AccountId(AccountType.LIGHTERAGE, DEFAULT_LIGHTERAGE_ENTITY_ID)
        ledger.register_account(default_lt, Money.zero(rules.money_scale))
        lighterage_accounts[DEFAULT_LIGHTERAGE_ENTITY_ID] = default_lt
        for city in bundle.world_map.cities:
            if (
                city.lighterage is not None
                and city.lighterage.owner_account_type is AccountType.LIGHTERAGE
                and city.lighterage.owner_entity_id not in lighterage_accounts
            ):
                custom_lt = AccountId(
                    AccountType.LIGHTERAGE, city.lighterage.owner_entity_id
                )
                ledger.register_account(custom_lt, Money.zero(rules.money_scale))
                lighterage_accounts[city.lighterage.owner_entity_id] = custom_lt

    # 4. 共用滿意度、人口流動與消費資料轉型
    sat_cfg = SatisfactionConfig(
        sat_max=rules.sat_max,
        base_cap=rules.base_cap,
        migration_threshold=rules.migration_threshold,
        rise_step=rules.rise_step,
        fall_step=rules.fall_step,
        shortage_min_speed_ratio=rules.shortage_min_speed_ratio,
        rich_inherit_elite_consumer_quorum=rules.rich_inherit_elite_consumer_quorum,
        elite_t2_quorum_promote=rules.elite_t2_quorum_promote,
        elite_t2_quorum_hold=rules.elite_t2_quorum_hold,
        elite_t2_hold_cap=rules.elite_t2_hold_cap,
        rich_t2_quorum_promote=rules.rich_t2_quorum_promote,
        rich_t2_quorum_hold=rules.rich_t2_quorum_hold,
        rich_t3_quorum_promote=rules.rich_t3_quorum_promote,
        rich_t3_quorum_hold=rules.rich_t3_quorum_hold,
        rich_hold_cap=rules.rich_hold_cap,
        quorum_item_penalty=rules.quorum_item_penalty,
    )
    pop_cfg = PopulationFlowConfig(
        sat_max=rules.sat_max,
        migration_threshold=rules.migration_threshold,
        leave_threshold=rules.leave_threshold,
        rich_demote_threshold=rules.rich_demote_threshold,
        daily_upgrade_rate_cap=rules.daily_upgrade_rate_cap,
        daily_unemployed_demote_ratio=rules.daily_unemployed_demote_ratio,
        migration_speed_per_point=rules.migration_speed_per_point,
        unemployed_poor_migration_threshold=rules.unemployed_poor_migration_threshold,
        leave_speed_per_point=rules.leave_speed_per_point,
        rich_demote_speed_per_point=rules.rich_demote_speed_per_point,
        poor_floor_vacancy_ratio=rules.poor_floor_vacancy_ratio,
        mothballed_poor_floor_weight=rules.mothballed_poor_floor_weight,
        rich_can_leave_city_directly=rules.rich_can_leave_city_directly,
        upgrade_rate_poor_to_middle=rules.upgrade_rate_poor_to_middle,
        upgrade_rate_middle_to_elite=rules.upgrade_rate_middle_to_elite,
        upgrade_rate_elite_to_rich=rules.upgrade_rate_elite_to_rich,
        max_middle_ratio=rules.max_middle_ratio,
        max_non_poor_ratio=rules.max_non_poor_ratio,
        max_elite_ratio=rules.max_elite_ratio,
        max_elite_plus_rich_ratio=rules.max_elite_plus_rich_ratio,
        max_rich_ratio=rules.max_rich_ratio,
        rich_promotion_requires_labor_surplus=rules.rich_promotion_requires_labor_surplus,
    )
    per_capita_dict: dict[ResidentClass, dict[str, Fraction]] = {
        cls: dict(bundle.consumption.per_capita_daily.get(cls, {}))
        for cls in RESIDENT_SUPPLY_PRIORITY
    }
    penalties_dict: dict[ResidentClass, dict[str, Fraction]] = {
        cls: dict(bundle.consumption.necessity_shortage_penalties.get(cls, {}))
        for cls in RESIDENT_SUPPLY_PRIORITY
    }
    bonuses_dict: dict[ResidentClass, dict[str, Fraction]] = {
        cls: dict(bundle.consumption.consumer_good_bonuses.get(cls, {}))
        for cls in RESIDENT_SUPPLY_PRIORITY
    }
    wages_dict = dict(rules.wages_by_class)
    rents_dict = dict(rules.rents_by_class)
    recipes_map = bundle.recipes_by_id()

    # 5. 建立 16 座城市模擬器
    city_sims: dict[str, SingleCitySimulation] = {}
    city_configs: dict[str, CitySimulationConfig] = {}
    city_accounts: dict[str, AccountId] = {}
    city_lord_accounts: dict[str, AccountId] = {}
    city_treasury_accounts: dict[str, AccountId] = {}
    for city in bundle.world_map.cities:
        c_acct = AccountId(AccountType.CITY, city.city_id)
        city_init_cash = (
            rules.city_expansion.initial_city_cash
            if city.initial_cash is None
            else city.initial_cash
        )
        init_city_money = Money.from_fraction(
            city_init_cash,
            rules.money_scale,
            rounding=MoneyRounding.CITY_PAYS,
        )
        city_accounts[city.city_id] = c_acct
        if separate_treasury:
            ledger.register_account(c_acct, Money.zero(rules.money_scale))
            cl_acct = AccountId(AccountType.CITY_LORD, city.city_id)
            ledger.register_account(cl_acct, init_city_money)
            city_lord_accounts[city.city_id] = cl_acct
            lord_acct = cl_acct
            ct_acct = AccountId(AccountType.CITY_TREASURY, city.city_id)
            ledger.register_account(ct_acct, Money.zero(rules.money_scale))
            city_treasury_accounts[city.city_id] = ct_acct
            muni_acct = ct_acct
        else:
            ledger.register_account(c_acct, init_city_money)
            lord_acct = c_acct
            muni_acct = c_acct

        city_gov_acct: AccountId | None = None
        if city.governor_account is not None:
            raw_ga = city.governor_account.strip()
            if ":" in raw_ga:
                ga_type, ga_eid = raw_ga.split(":", 1)
                city_gov_acct = AccountId(AccountType(ga_type), ga_eid)
            else:
                city_gov_acct = AccountId(AccountType.PLAYER, raw_ga)

        wh_reg = WarehouseRegistry(
            qty_scale=rules.qty_scale, money_scale=rules.money_scale
        )
        c_wid = WarehouseId(WarehouseOwnerType.CITY, city.city_id, city.city_id)
        c_wh = wh_reg.create_warehouse(c_wid)
        for gid in active_good_ids:
            amt = city.initial_stocks.get(gid, Fraction(0))
            if amt > 0:
                c_wh.initialize_cold_start(
                    gid,
                    Quantity.from_fraction_floor(amt, rules.qty_scale),
                    Money.from_fraction(
                        goods_map[gid].base_price,
                        rules.money_scale,
                        rounding=MoneyRounding.CITY_PAYS,
                    ),
                )

        city_cfg_opt_kwargs: dict[str, Any] = {}
        city_cfg_fields = getattr(CitySimulationConfig, "__dataclass_fields__", {})
        if "min_reference_rates_by_good" in city_cfg_fields:
            active_good_set = set(active_good_ids)
            city_cfg_opt_kwargs["min_reference_rates_by_good"] = {
                gid: rate
                for gid, rate in rules.min_reference_rates_by_good.items()
                if gid in active_good_set
            }
        city_cfg = CitySimulationConfig(
            money_scale=rules.money_scale,
            qty_scale=rules.qty_scale,
            trade_tax_rate=city.trade_tax_rate,
            city_trade_tax_share=(
                rules.city_trade_tax_share
                if city.city_trade_tax_share is None
                else city.city_trade_tax_share
            ),
            inactive_city_workshop_weight=rules.inactive_city_workshop_demand_weight,
            local_production_reference_weight=rules.local_production_reference_weight,
            inactive_city_workshop_production_weight=(
                rules.inactive_city_workshop_production_weight
            ),
            active_city_workshop_min_reference_ratio=(
                rules.active_city_workshop_min_reference_ratio
            ),
            land_rent_enabled=eff_land_rent_enabled,
            housing_land_rent_by_zone=(
                dict(rules.land_rent.housing_daily_by_zone)
                if eff_land_rent_enabled and rules.land_rent is not None
                else {}
            ),
            workshop_land_rent_by_tier=(
                dict(rules.land_rent.workshop_daily_by_tier)
                if eff_land_rent_enabled and rules.land_rent is not None
                else {}
            ),
            housing_zone_scores=(
                dict(ce_cfg.housing_zone_scores) if separate_treasury else {}
            ),
            housing_standard_beds=(
                ce_cfg.housing_standard_beds if separate_treasury else None
            ),
            per_capita_consumption=per_capita_dict,
            necessity_shortage_penalties=penalties_dict,
            consumer_good_bonuses=bonuses_dict,
            wages_by_class=wages_dict,
            rents_by_class=rents_dict,
            satisfaction_config=sat_cfg,
            population_flow_config=pop_cfg,
            **city_cfg_opt_kwargs,
        )
        city_configs[city.city_id] = city_cfg

        housing_specs = tuple(
            HousingBuildingSpec(
                building_id=hb.building_id,
                owner_account=lord_acct,
                beds=hb.beds,
                location_score=hb.location_score,
                zone_ring=(
                    (
                        HousingZoneRing.INNER_CORE.value
                        if hb.location_score >= inner_zone_score
                        else (
                            HousingZoneRing.CITY_OUTER.value
                            if hb.location_score >= outer_zone_score
                            else HousingZoneRing.SUBURB.value
                        )
                    )
                    if separate_treasury
                    else None
                ),
            )
            for hb in city.housing_buildings
        )

        workshops: list[WorkshopState] = []
        for ws in city.workshops:
            recipe = recipes_map[ws.recipe_id]
            full_out = Quantity.from_fraction_floor(
                recipe.output_per_worker_per_day * Fraction(ws.max_workers, 1),
                rules.qty_scale,
            )
            full_inputs = tuple(
                (
                    inp_gid,
                    Quantity.from_fraction_floor(
                        inp_qty * Fraction(ws.max_workers, 1),
                        rules.qty_scale,
                    ),
                )
                for inp_gid, inp_qty in sorted(
                    recipe.inputs_per_worker_per_day.items()
                )
            )
            workshops.append(
                WorkshopState(
                    workshop_id=ws.workshop_id,
                    owner_account=lord_acct,
                    warehouse_id=c_wid,
                    worker_class=recipe.worker_class,
                    active_workers=ws.active_workers,
                    max_workers=ws.max_workers,
                    is_mothballed=False,
                    output_good_id=recipe.output_good_id,
                    full_output_qty=full_out,
                    full_input_demands=full_inputs,
                    recipe_id=recipe.recipe_id,
                    tier=goods_map[recipe.output_good_id].tier,
                )
            )

        active_specs = frozenset(
            sg for sg in city.specialty_goods if sg in active_good_id_set
        )
        init_pops = {
            cls: city.initial_populations.get(cls, 0)
            for cls in RESIDENT_SUPPLY_PRIORITY
        }

        inner_used = sum(
            hb.beds for hb in housing_specs if hb.location_score >= inner_zone_score
        )
        outer_used = sum(
            hb.beds
            for hb in housing_specs
            if outer_zone_score <= hb.location_score < inner_zone_score
        )
        suburb_used = sum(
            hb.beds for hb in housing_specs if hb.location_score < outer_zone_score
        )
        inner_extra_f = Fraction(inner_used, 1) * inner_vacant_ratio
        outer_extra_f = Fraction(outer_used, 1) * outer_vacant_ratio
        inner_cap = inner_used + (
            (inner_extra_f.numerator + inner_extra_f.denominator - 1)
            // inner_extra_f.denominator
            if inner_extra_f > 0
            else 0
        )
        outer_cap = outer_used + (
            (outer_extra_f.numerator + outer_extra_f.denominator - 1)
            // outer_extra_f.denominator
            if outer_extra_f > 0
            else 0
        )
        zone_quota = HousingZoneQuota(
            inner_core_score=inner_zone_score,
            city_outer_score=outer_zone_score,
            suburb_score=suburb_zone_score,
            inner_core_bed_capacity=inner_cap,
            city_outer_bed_capacity=outer_cap,
            initial_inner_used_beds=inner_used,
            initial_outer_used_beds=outer_used,
            initial_suburb_used_beds=suburb_used,
        )

        city_sims[city.city_id] = SingleCitySimulation(
            city_id=city.city_id,
            config=city_cfg,
            price_model=price_model,
            tracked_goods=active_good_ids,
            specialty_goods=active_specs,
            initial_populations=init_pops,
            initial_satisfactions=None,
            housing_buildings=housing_specs,
            workshops=tuple(workshops),
            ledger=ledger,
            warehouse_registry=wh_reg,
            city_account=c_acct,
            gov_account=gov_accounts[city.gov_id],
            city_warehouse=c_wh,
            housing_zone_quota=zone_quota,
            construction_rules=construction_rules,
            governor_account=city_gov_acct,
            municipal_treasury_account=muni_acct,
            city_lord_account=lord_acct,
        )

    # 6. 建立船型、散商帳戶、船隊與 AI 控制器
    ship_type_specs = {
        st.ship_type_id: st.to_spec(sailor_wage_per_day=rules.sailor_wage_per_day)
        for st in bundle.ship_types
    }
    fleet_registry = FleetRegistry(
        qty_scale=rules.qty_scale, money_scale=rules.money_scale
    )
    from silver_sim.official_staple_service import (
        OfficialStapleService,
        parse_official_staple_config,
    )
    from silver_sim.rival_fleet_evolver import (
        RivalFleetEvolver,
        parse_rival_tycoon_config,
        select_rivals_balanced,
    )

    os_cfg = parse_official_staple_config(rules.official_staple_service_raw)
    (
        eff_diff_id,
        eff_tf_profile,
        eff_ind_profile,
        eff_pol_profile,
        resolved_rt_raw,
    ) = resolve_rival_3d_profile(
        rules.rival_tycoon_raw,
        rival_difficulty_preset=rival_difficulty_preset,
        rival_trade_fleet_profile=rival_trade_fleet_profile,
        rival_industry_profile=rival_industry_profile,
        rival_politics_profile=rival_politics_profile,
        legacy_aggression_override=rival_aggression,
    )
    rt_cfg = parse_rival_tycoon_config(resolved_rt_raw if rules.rival_tycoon_raw is not None else None)
    eff_mirror_silver: Fraction | None = None
    if mirror_player_start and player_starting_silver is not None:
        eff_mirror_silver = (
            player_starting_silver
            if isinstance(player_starting_silver, Fraction)
            else parse_exact_fraction(
                player_starting_silver, field_name="player_starting_silver"
            )
        )
    eff_mirror_ship_type: str | None = (
        str(player_starting_ship_type_id).strip()
        if (
            mirror_player_start
            and player_starting_ship_type_id is not None
            and str(player_starting_ship_type_id).strip() in ship_type_specs
        )
        else None
    )
    city_to_circle_map = {
        c.city_id: (c.trade_circle_id or c.gov_id) for c in bundle.world_map.cities
    }
    official_traders = [
        tr for tr in bundle.world_map.traders if tr.actor_tier == "official_staple"
    ]
    rival_pool = [
        tr for tr in bundle.world_map.traders if tr.actor_tier != "official_staple"
    ]
    eff_rival_count = (
        rt_cfg.default_rival_count if rival_count is None else int(rival_count)
    )
    selected_rivals = select_rivals_balanced(
        rival_pool,
        rival_count=eff_rival_count,
        player_home_port_id=player_home_port_id,
        city_circles=city_to_circle_map,
    )
    active_traders = list(official_traders) + list(selected_rivals)

    eff_preset_id = (
        rt_cfg.default_rival_starting_preset_id
        if rival_starting_preset_id is None
        else str(rival_starting_preset_id)
    )
    eff_agg_id = (
        rt_cfg.default_rival_aggression
        if rival_aggression is None
        else str(rival_aggression)
    )
    chosen_preset = rt_cfg.starting_presets.get(eff_preset_id)

    official_routes: dict[str, tuple[str, str]] = {}
    official_names: dict[str, str] = {}
    rival_doctrines: dict[str, str] = {}
    rival_home_ports: dict[str, str] = {}
    rival_names: dict[str, str] = {}
    trader_display_names: dict[str, str] = {}
    initial_fleet_created_ticks: dict[str, int] = {}

    trader_accounts: dict[str, AccountId] = {}
    for tr in active_traders:
        is_official = tr.actor_tier == "official_staple"
        t_acct = AccountId(AccountType.TRADER, tr.trader_id)
        if initial_trader_cash_override is not None:
            cash_val = initial_trader_cash_override
        elif not is_official and mirror_player_start and eff_mirror_silver is not None:
            cash_val = eff_mirror_silver
        elif not is_official and chosen_preset is not None:
            cash_val = chosen_preset.starting_silver
        else:
            cash_val = tr.initial_cash
        ledger.register_account(
            t_acct,
            Money.from_fraction(
                cash_val, rules.money_scale, rounding=MoneyRounding.CITY_PAYS
            ),
        )
        trader_accounts[tr.trader_id] = t_acct
        disp_nm = tr.display_name_zh or tr.trader_id
        trader_display_names[tr.trader_id] = disp_nm
        if is_official:
            if len(tr.fixed_route_ports) == 2:
                official_routes[tr.trader_id] = (
                    tr.fixed_route_ports[0],
                    tr.fixed_route_ports[1],
                )
            elif tr.fleets:
                hp = tr.fleets[0].home_port_id
                official_routes[tr.trader_id] = (hp, hp)
            official_names[tr.trader_id] = disp_nm
        else:
            rival_doctrines[tr.trader_id] = tr.doctrine or "bulk_lifeline"
            rival_home_ports[tr.trader_id] = tr.fleets[0].home_port_id if tr.fleets else ""
            rival_names[tr.trader_id] = disp_nm

        ship_hull_scale = (
            hull_cfg.hull_scale if hull_cfg is not None else DEFAULT_HULL_SCALE
        )
        for fl in tr.fleets:
            ship_objs = tuple(
                Ship(
                    ship_id=sh.ship_id,
                    ship_type=ship_type_specs[
                        (
                            eff_mirror_ship_type
                            if (
                                not is_official
                                and mirror_player_start
                                and eff_mirror_ship_type is not None
                            )
                            else (
                                chosen_preset.ship_type_id
                                if (
                                    not is_official
                                    and chosen_preset is not None
                                    and rival_starting_preset_id is not None
                                    and chosen_preset.ship_type_id in ship_type_specs
                                )
                                else sh.ship_type_id
                            )
                        )
                    ],
                    hull_scale=ship_hull_scale,
                )
                for sh in fl.ships
            )
            fleet_registry.create_fleet(
                fl.fleet_id,
                owner_account=t_acct,
                port_id=fl.home_port_id,
                ships=ship_objs,
                sea_chart=sea_chart,
                home_port_id=(fl.home_port_id if fl.bound_to_home_port else None),
            )
            if not is_official:
                initial_fleet_created_ticks[fl.fleet_id] = 0

    official_staple_service = (
        OfficialStapleService(os_cfg, official_routes, official_names)
        if official_routes
        else None
    )
    rival_fleet_evolver = (
        RivalFleetEvolver(
            rt_cfg,
            rival_doctrines=rival_doctrines,
            rival_home_ports=rival_home_ports,
            rival_display_names=rival_names,
            rival_starting_preset_id=eff_preset_id,
            rival_aggression=eff_agg_id,
            initial_fleet_created_ticks=initial_fleet_created_ticks,
            difficulty_preset=eff_diff_id,
            trade_fleet_profile=eff_tf_profile,
            industry_profile=eff_ind_profile,
            politics_profile=eff_pol_profile,
        )
        if rival_doctrines and rules.rival_tycoon_raw is not None
        else None
    )

    poor_necessities = frozenset(
        bundle.consumption.necessity_shortage_penalties.get(
            ResidentClass.POOR, {}
        ).keys()
    )
    trader_ai_cfg = TraderAIConfig(
        min_dispatch_profit=rules.trader_min_dispatch_profit,
        min_dispatch_roi=rules.trader_min_dispatch_roi,
        idle_recheck_ticks=rules.trader_idle_recheck_ticks,
        hop_discount_step=rules.trader_hop_discount_step,
        min_discount_floor_ratio=rules.trader_min_discount_floor_ratio,
        max_cargo_hops=rules.trader_max_cargo_hops,
        max_cargo_hold_ticks=rules.trader_max_cargo_hold_ticks,
        initial_stagger_max_ticks=rules.trader_initial_stagger_max_ticks,
        initial_stagger_seed=effective_seed,
        include_port_stay_in_score=rules.trader_include_port_stay_in_score,
        compare_empty_reposition_against_local=(
            rules.trader_compare_empty_reposition_against_local
        ),
        in_transit_cargo_discount_ratio=(
            rules.trader_in_transit_cargo_discount_ratio
        ),
        planned_return_reservation_ratio=(
            rules.trader_planned_return_reservation_ratio
        ),
        home_port_return_priority_multiplier=(
            rules.trader_home_port_return_priority_multiplier
        ),
        home_port_max_away_hops=rules.trader_home_port_max_away_hops,
        allow_reposition_piggyback_cargo=(
            rules.trader_allow_reposition_piggyback_cargo
        ),
        empty_reposition_vs_local_min_ratio=(
            rules.trader_empty_reposition_vs_local_min_ratio
        ),
        reposition_origin_reservation_ratio=(
            rules.trader_reposition_origin_reservation_ratio
        ),
        voyage_consumption_projection_ratio=(
            rules.trader_voyage_consumption_projection_ratio
        ),
        fleet_expansion=(
            rules.trader_fleet_expansion.to_fleet_expansion_config()
            if rules.trader_fleet_expansion is not None
            else None
        ),
        same_owner_reservation_only=rules.trader_same_owner_reservation_only,
        enable_freshness_risk_discount=rules.trader_enable_freshness_risk_discount,
        freshness_discount_horizon_days=rules.trader_freshness_discount_horizon_days,
        freshness_min_confidence_ratio=rules.trader_freshness_min_confidence_ratio,
        enable_top_k_route_dispersion=rules.trader_enable_top_k_route_dispersion,
        dispersion_top_k=rules.trader_dispersion_top_k,
        dispersion_score_min_ratio=rules.trader_dispersion_score_min_ratio,
        enable_home_port_preventive_restock=rules.trader_enable_home_port_preventive_restock,
        preventive_restock_low_stock_days=rules.trader_preventive_restock_low_stock_days,
        preventive_restock_priority_multiplier=(
            rules.trader_preventive_restock_priority_multiplier
        ),
        preventive_restock_good_ids=poor_necessities,
        stop_loss_local_small_cargo_ratio=rules.trader_stop_loss_local_small_cargo_ratio,
        stop_loss_relocation_require_gain_above_wages=(
            rules.trader_stop_loss_relocation_require_gain_above_wages
        ),
        stop_loss_max_relocation_voyage_ticks=(
            rules.trader_stop_loss_max_relocation_voyage_ticks
        ),
        stop_loss_dust_clear_ratio=rules.trader_stop_loss_dust_clear_ratio,
        **{
            k: v
            for k, v in (
                (
                    "shipbuilding_ordnance_urgent_priority_mult",
                    rules.trader_shipbuilding_ordnance_urgent_priority_mult,
                ),
                (
                    "band4_glut_export_priority_mult",
                    rules.trader_band4_glut_export_priority_mult,
                ),
            )
            if k in getattr(TraderAIConfig, "__dataclass_fields__", {})
        },
        perf_enabled=(
            rules.trader_ai_perf.enabled if rules.trader_ai_perf is not None else False
        ),
        perf_idle_replan_cooldown_hours=(
            rules.trader_ai_perf.idle_replan_cooldown_hours
            if rules.trader_ai_perf is not None
            else 0
        ),
        perf_advisor_replan_interval_days=(
            rules.trader_ai_perf.advisor_replan_interval_days
            if rules.trader_ai_perf is not None
            else 0
        ),
        perf_max_fleet_evals_per_tick=(
            rules.trader_ai_perf.max_fleet_evals_per_tick
            if rules.trader_ai_perf is not None
            else 0
        ),
        perf_enable_tick_intel_cache=(
            rules.trader_ai_perf.enable_tick_intel_cache
            if rules.trader_ai_perf is not None
            else False
        ),
        perf_enable_fast_candidate_pruning=(
            rules.trader_ai_perf.enable_fast_candidate_pruning
            if rules.trader_ai_perf is not None
            else False
        ),
    )

    use_broker_intel = (
        (rules.broker_intel is not None and rules.broker_intel.enabled)
        if broker_intel_enabled_override is None
        else broker_intel_enabled_override
    )
    broker_intel_net: BrokerIntelNetwork | None = None
    intel_provider: MarketIntelProvider
    if use_broker_intel:
        broker_cfg = (
            rules.broker_intel.to_broker_intel_config()
            if rules.broker_intel is not None
            else BrokerIntelConfig(enabled=True)
        )
        broker_intel_net = BrokerIntelNetwork(config=broker_cfg)
        intel_provider = broker_intel_net
    else:
        intel_provider = RealtimeMarketIntelProvider()

    trader_advisor_cfg = (
        rules.trader_advisor.to_trader_advisor_config(
            ticks_per_day=rules.ticks_per_day,
            port_min_stay_ticks=rules.port_min_stay_ticks,
            min_voyage_ticks=rules.min_voyage_ticks,
            default_good_cargo_space=rules.default_good_cargo_space,
            per_good_cargo_spaces=per_good_cargo_spaces,
            staple_good_ids=poor_necessities,
            prefer_shallow_draft_override=prefer_shallow_draft_override,
        )
        if rules.trader_advisor is not None
        else None
    )
    trader_archetypes = {
        tr.trader_id: tr.archetype for tr in active_traders
    }

    trader_ai = TrampTraderAI(
        config=trader_ai_cfg,
        intel_provider=intel_provider,
        advisor_config=trader_advisor_cfg,
        trader_archetypes=trader_archetypes,
    )

    city_expansion_engine = CityExpansionEngine(
        config=ce_cfg,
        base_prices=base_prices,
        recipes_by_output=recipes_by_output,
        good_tiers=good_tiers,
        intel_provider=intel_provider,
        stagger_seed=effective_seed,
    )
    city_expansion_engine.initialize_phases(tuple(sorted(city_sims.keys())))

    world_cfg = WorldSimulationConfig(
        money_scale=rules.money_scale,
        qty_scale=rules.qty_scale,
        ticks_per_day=rules.ticks_per_day,
        port_min_stay_ticks=rules.port_min_stay_ticks,
        min_voyage_ticks=rules.min_voyage_ticks,
        default_good_cargo_space=rules.default_good_cargo_space,
        per_good_cargo_spaces=per_good_cargo_spaces,
        zero_port_stay_without_cargo=rules.zero_port_stay_without_cargo,
    )

    hull_repair_mgr: HullRepairManager | None = None
    if hull_cfg is not None:
        shipyards_by_port: dict[str, PortShipyard] = {}
        for city in bundle.world_map.cities:
            sy_ov = city.shipyard
            if sy_ov is None:
                owner_acct = dockyard_accounts[DEFAULT_DOCKYARD_ENTITY_ID]
                price_mult = hull_cfg.default_dockyard_price_multiplier
                speed_mult = hull_cfg.default_dockyard_speed_multiplier
                c_share = hull_cfg.default_city_revenue_share
                g_share = hull_cfg.default_gov_revenue_share
                m_share = hull_cfg.default_mars_revenue_share
                d_share = hull_cfg.default_dockyard_revenue_share
            else:
                if sy_ov.owner_account_type is AccountType.DOCKYARD:
                    owner_acct = dockyard_accounts[sy_ov.owner_entity_id]
                elif sy_ov.owner_account_type is AccountType.CITY:
                    owner_acct = city_accounts.get(
                        sy_ov.owner_entity_id,
                        AccountId(AccountType.CITY, sy_ov.owner_entity_id),
                    )
                elif sy_ov.owner_account_type is AccountType.GOV:
                    owner_acct = gov_accounts.get(
                        sy_ov.owner_entity_id,
                        AccountId(AccountType.GOV, sy_ov.owner_entity_id),
                    )
                elif sy_ov.owner_account_type is AccountType.MARS_POOL:
                    owner_acct = MARS_POOL_ACCOUNT
                else:
                    owner_acct = AccountId(
                        sy_ov.owner_account_type, sy_ov.owner_entity_id
                    )
                    if owner_acct not in ledger.list_accounts():
                        ledger.register_account(
                            owner_acct, Money.zero(rules.money_scale)
                        )
                price_mult = (
                    hull_cfg.default_dockyard_price_multiplier
                    if sy_ov.price_multiplier is None
                    else sy_ov.price_multiplier
                )
                speed_mult = (
                    hull_cfg.default_dockyard_speed_multiplier
                    if sy_ov.speed_multiplier is None
                    else sy_ov.speed_multiplier
                )
                c_share = (
                    hull_cfg.default_city_revenue_share
                    if sy_ov.city_revenue_share is None
                    else sy_ov.city_revenue_share
                )
                g_share = (
                    hull_cfg.default_gov_revenue_share
                    if sy_ov.gov_revenue_share is None
                    else sy_ov.gov_revenue_share
                )
                m_share = (
                    hull_cfg.default_mars_revenue_share
                    if sy_ov.mars_revenue_share is None
                    else sy_ov.mars_revenue_share
                )
                d_share = (
                    hull_cfg.default_dockyard_revenue_share
                    if sy_ov.dockyard_revenue_share is None
                    else sy_ov.dockyard_revenue_share
                )
            shipyards_by_port[city.city_id] = PortShipyard(
                port_id=city.city_id,
                owner_account=owner_acct,
                city_account=city_sims[city.city_id].municipal_treasury_account,
                gov_account=gov_accounts[city.gov_id],
                price_multiplier=price_mult,
                speed_multiplier=speed_mult,
                city_share=c_share,
                gov_share=g_share,
                mars_share=m_share,
                dockyard_share=d_share,
                consume_materials=hull_cfg.enable_consumable_materials,
            )
        hull_repair_mgr = HullRepairManager(
            config=hull_cfg,
            shipyards_by_port=shipyards_by_port,
            ticks_per_day=rules.ticks_per_day,
            money_scale=rules.money_scale,
        )

    harbor_lighterage_mgr: HarborLighterageManager | None = None
    if lighterage_cfg is not None:
        ports_by_id: dict[str, PortHarborSpec] = {}
        for city in bundle.world_map.cities:
            lt_ov = city.lighterage
            if lt_ov is None:
                lt_owner_acct = lighterage_accounts[DEFAULT_LIGHTERAGE_ENTITY_ID]
                lt_share = lighterage_cfg.default_lighterage_revenue_share
                lt_c_share = lighterage_cfg.default_city_revenue_share
                lt_g_share = lighterage_cfg.default_gov_revenue_share
                lt_m_share = lighterage_cfg.default_mars_revenue_share
            else:
                if lt_ov.owner_account_type is AccountType.LIGHTERAGE:
                    lt_owner_acct = lighterage_accounts[lt_ov.owner_entity_id]
                elif lt_ov.owner_account_type is AccountType.CITY:
                    lt_owner_acct = city_accounts.get(
                        lt_ov.owner_entity_id,
                        AccountId(AccountType.CITY, lt_ov.owner_entity_id),
                    )
                elif lt_ov.owner_account_type is AccountType.GOV:
                    lt_owner_acct = gov_accounts.get(
                        lt_ov.owner_entity_id,
                        AccountId(AccountType.GOV, lt_ov.owner_entity_id),
                    )
                elif lt_ov.owner_account_type is AccountType.MARS_POOL:
                    lt_owner_acct = MARS_POOL_ACCOUNT
                else:
                    lt_owner_acct = AccountId(
                        lt_ov.owner_account_type, lt_ov.owner_entity_id
                    )
                    if lt_owner_acct not in ledger.list_accounts():
                        ledger.register_account(
                            lt_owner_acct, Money.zero(rules.money_scale)
                        )
                lt_share = (
                    lighterage_cfg.default_lighterage_revenue_share
                    if lt_ov.lighterage_revenue_share is None
                    else lt_ov.lighterage_revenue_share
                )
                lt_c_share = (
                    lighterage_cfg.default_city_revenue_share
                    if lt_ov.city_revenue_share is None
                    else lt_ov.city_revenue_share
                )
                lt_g_share = (
                    lighterage_cfg.default_gov_revenue_share
                    if lt_ov.gov_revenue_share is None
                    else lt_ov.gov_revenue_share
                )
                lt_m_share = (
                    lighterage_cfg.default_mars_revenue_share
                    if lt_ov.mars_revenue_share is None
                    else lt_ov.mars_revenue_share
                )
            ports_by_id[city.city_id] = PortHarborSpec(
                port_id=city.city_id,
                harbor_depth=city.harbor_depth,
                owner_account=lt_owner_acct,
                city_account=city_sims[city.city_id].municipal_treasury_account,
                gov_account=gov_accounts[city.gov_id],
                lighterage_share=lt_share,
                city_share=lt_c_share,
                gov_share=lt_g_share,
                mars_share=lt_m_share,
            )
        harbor_lighterage_mgr = HarborLighterageManager(
            config=lighterage_cfg,
            ports=ports_by_id,
            money_scale=rules.money_scale,
        )

    shipbuilding_mgr: ShipbuildingManager | None = None
    if sb_cfg is not None:
        node_regions = {n.node_id: n.region for n in bundle.world_map.nodes}
        all_good_base_prices = {g.good_id: g.base_price for g in bundle.goods}
        build_materials_by_ship_type = {
            st.ship_type_id: st.build_materials for st in bundle.ship_types
        }
        sb_facilities: dict[str, PortShipyardFacility] = {}
        def_price_mult = (
            hull_cfg.default_dockyard_price_multiplier
            if hull_cfg is not None
            else Fraction(1, 1)
        )
        def_speed_mult = (
            hull_cfg.default_dockyard_speed_multiplier
            if hull_cfg is not None
            else Fraction(1, 1)
        )
        def_c_share = (
            hull_cfg.default_city_revenue_share
            if hull_cfg is not None
            else Fraction(0)
        )
        def_g_share = (
            hull_cfg.default_gov_revenue_share
            if hull_cfg is not None
            else Fraction(0)
        )
        def_m_share = (
            hull_cfg.default_mars_revenue_share
            if hull_cfg is not None
            else Fraction(0)
        )
        def_d_share = (
            hull_cfg.default_dockyard_revenue_share
            if hull_cfg is not None
            else Fraction(1, 1)
        )
        for city in bundle.world_map.cities:
            sy_ov = city.shipyard
            if sy_ov is None:
                sb_owner_acct = dockyard_accounts[DEFAULT_DOCKYARD_ENTITY_ID]
                sb_price_mult = def_price_mult
                sb_speed_mult = def_speed_mult
                sb_c_share = def_c_share
                sb_g_share = def_g_share
                sb_m_share = def_m_share
                sb_d_share = def_d_share
            else:
                if sy_ov.owner_account_type is AccountType.DOCKYARD:
                    sb_owner_acct = dockyard_accounts[sy_ov.owner_entity_id]
                elif sy_ov.owner_account_type is AccountType.CITY:
                    sb_owner_acct = city_accounts.get(
                        sy_ov.owner_entity_id,
                        AccountId(AccountType.CITY, sy_ov.owner_entity_id),
                    )
                elif sy_ov.owner_account_type is AccountType.GOV:
                    sb_owner_acct = gov_accounts.get(
                        sy_ov.owner_entity_id,
                        AccountId(AccountType.GOV, sy_ov.owner_entity_id),
                    )
                elif sy_ov.owner_account_type is AccountType.MARS_POOL:
                    sb_owner_acct = MARS_POOL_ACCOUNT
                else:
                    sb_owner_acct = AccountId(
                        sy_ov.owner_account_type, sy_ov.owner_entity_id
                    )
                    if sb_owner_acct not in ledger.list_accounts():
                        ledger.register_account(
                            sb_owner_acct, Money.zero(rules.money_scale)
                        )
                sb_price_mult = (
                    def_price_mult
                    if sy_ov.price_multiplier is None
                    else sy_ov.price_multiplier
                )
                sb_speed_mult = (
                    def_speed_mult
                    if sy_ov.speed_multiplier is None
                    else sy_ov.speed_multiplier
                )
                sb_c_share = (
                    def_c_share
                    if sy_ov.city_revenue_share is None
                    else sy_ov.city_revenue_share
                )
                sb_g_share = (
                    def_g_share
                    if sy_ov.gov_revenue_share is None
                    else sy_ov.gov_revenue_share
                )
                sb_m_share = (
                    def_m_share
                    if sy_ov.mars_revenue_share is None
                    else sy_ov.mars_revenue_share
                )
                sb_d_share = (
                    def_d_share
                    if sy_ov.dockyard_revenue_share is None
                    else sy_ov.dockyard_revenue_share
                )
            resolved_tier = city.shipyard_tier or (
                sb_cfg.default_deep_shipyard_tier
                if city.harbor_depth is HarborDepth.DEEP
                else sb_cfg.default_shallow_shipyard_tier
            )
            resolved_regions = (
                frozenset(city.shipyard_regions)
                if city.shipyard_regions
                else frozenset({node_regions[city.city_id]})
            )
            sb_facilities[city.city_id] = PortShipyardFacility(
                port_id=city.city_id,
                tier=resolved_tier,
                shipyard_regions=resolved_regions,
                owner_account=sb_owner_acct,
                city_treasury_account=city_sims[city.city_id].municipal_treasury_account,
                gov_account=gov_accounts[city.gov_id],
                price_multiplier=sb_price_mult,
                speed_multiplier=sb_speed_mult,
                city_share=sb_c_share,
                gov_share=sb_g_share,
                mars_share=sb_m_share,
                dockyard_share=sb_d_share,
            )
        shipbuilding_mgr = ShipbuildingManager(
            config=sb_cfg,
            facilities=sb_facilities,
            ship_types=ship_type_specs,
            build_materials_by_ship_type=build_materials_by_ship_type,
            active_goods=active_good_id_set,
            base_prices=all_good_base_prices,
            money_scale=rules.money_scale,
            qty_scale=rules.qty_scale,
            hull_scale=(
                hull_cfg.hull_scale if hull_cfg is not None else DEFAULT_HULL_SCALE
            ),
        )

    std_mat_base_prices = {g.good_id: g.base_price for g in bundle.goods}
    h_cash_ratio = (
        ce_cfg.housing_construction_cash_cost_ratio_of_materials
        if ce_cfg.housing_construction_cash_cost_ratio_of_materials is not None
        else ce_cfg.construction_cash_cost_ratio_of_materials
    )
    h_mat_base = Fraction(0)
    for gid, qty_f in ce_cfg.housing_build_materials.items():
        h_mat_base += (
            Quantity.from_fraction_ceil(qty_f, rules.qty_scale).to_fraction()
            * std_mat_base_prices[gid]
        )
    housing_std_capex_raw = (
        Money.from_fraction(
            h_mat_base, rules.money_scale, rounding=MoneyRounding.CITY_RECEIVES
        ).raw
        + Money.from_fraction(
            h_mat_base * h_cash_ratio,
            rules.money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw
    )
    workshop_std_capex_by_tier_raw: dict[int, int] = {}
    for t_lvl, mats_map in ce_cfg.workshop_build_materials_by_tier.items():
        w_mat_base = Fraction(0)
        for gid, qty_f in mats_map.items():
            w_mat_base += (
                Quantity.from_fraction_ceil(qty_f, rules.qty_scale).to_fraction()
                * std_mat_base_prices[gid]
            )
        workshop_std_capex_by_tier_raw[t_lvl] = (
            Money.from_fraction(
                w_mat_base, rules.money_scale, rounding=MoneyRounding.CITY_RECEIVES
            ).raw
            + Money.from_fraction(
                w_mat_base * ce_cfg.workshop_cash_cost_ratio_for_tier(t_lvl),
                rules.money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            ).raw
        )

    accounting_engine = AccountingEngine(
        money_scale=rules.money_scale,
        qty_scale=rules.qty_scale,
        housing_standard_capex_raw=housing_std_capex_raw,
        housing_standard_beds=ce_cfg.housing_standard_beds,
        workshop_standard_capex_by_tier_raw=workshop_std_capex_by_tier_raw,
        days_per_year=DEFAULT_DAYS_PER_YEAR,
    )

    from silver_sim.maritime_network import MaritimeNetwork, MaritimeNetworkConfig
    from silver_sim.official_procurement import (
        OfficialProcurementConfig,
        OfficialProcurementEngine,
    )
    from silver_sim.polity_governance import (
        PolityGovernanceConfig,
        PolityGovernanceSystem,
        PortProjectSpec,
    )

    mn_raw = rules.maritime_network_raw or {}
    mn_cfg = MaritimeNetworkConfig(
        cells_per_track_dot=parse_strict_int(
            mn_raw.get("cells_per_track_dot", 4),
            field_name="maritime_network.cells_per_track_dot",
        ),
        coastal_wear_multiplier=parse_exact_fraction(
            mn_raw.get("coastal_wear_multiplier", "1.0"),
            field_name="maritime_network.coastal_wear_multiplier",
        ),
        open_sea_wear_multiplier=parse_exact_fraction(
            mn_raw.get("open_sea_wear_multiplier", "1.20"),
            field_name="maritime_network.open_sea_wear_multiplier",
        ),
        chokepoint_strait_wear_multiplier=parse_exact_fraction(
            mn_raw.get("chokepoint_strait_wear_multiplier", "1.0"),
            field_name="maritime_network.chokepoint_strait_wear_multiplier",
        ),
        allow_shallow_ship_on_open_sea=parse_strict_bool(
            mn_raw.get("allow_shallow_ship_on_open_sea", True),
            field_name="maritime_network.allow_shallow_ship_on_open_sea",
        ),
    )
    node_coords = {n.node_id: (n.map_x, n.map_y) for n in bundle.world_map.nodes}
    maritime_network = MaritimeNetwork(
        sea_chart, config=mn_cfg, node_coords=node_coords
    )

    polity_governance: PolityGovernanceSystem | None = None
    if rules.polity_governance_raw is not None or polity_governance_enabled_override is True:
        pg_raw = rules.polity_governance_raw or {}
        pg_enabled = (
            parse_strict_bool(
                pg_raw.get("enabled", True), field_name="polity_governance.enabled"
            )
            if polity_governance_enabled_override is None
            else polity_governance_enabled_override
        )
        raw_tiers = pg_raw.get("tier_thresholds_points") or {"0": 0, "1": 50, "2": 350, "3": 1200}
        tier_thresholds = {int(k): parse_strict_int(v, field_name=f"polity_governance.tier_thresholds_points.{k}") for k, v in raw_tiers.items()}
        raw_tax_m = pg_raw.get("tax_multiplier_by_tier") or {"0": "1.00", "1": "0.80", "2": "0.50", "3": "0.30"}
        tax_mults = {int(k): parse_exact_fraction(v, field_name=f"polity_governance.tax_multiplier_by_tier.{k}") for k, v in raw_tax_m.items()}
        raw_lr_m = pg_raw.get("land_rent_multiplier_by_tier") or {"0": "1.00", "1": "1.00", "2": "1.00", "3": "1.00"}
        lr_mults = {int(k): parse_exact_fraction(v, field_name=f"polity_governance.land_rent_multiplier_by_tier.{k}") for k, v in raw_lr_m.items()}
        raw_cw = pg_raw.get("contribution_weights") or {
            "market_trade": "1.0",
            "buy_order_city_or_ship": "1.5",
            "buy_order_official_routine": "2.0",
            "buy_order_official_emergency": "4.0",
            "land_rent": "1.0",
        }
        c_weights = {str(k): parse_exact_fraction(v, field_name=f"polity_governance.contribution_weights.{k}") for k, v in raw_cw.items()}
        pp_raw = rules.port_projects_raw or {}
        pp_specs: dict[str, PortProjectSpec] = {}
        for pid, p_obj in (pp_raw.get("projects") or {}).items():
            mats = {
                str(mg): parse_exact_fraction(mv, field_name=f"port_projects.{pid}.{mg}")
                for mg, mv in (p_obj.get("required_materials") or {}).items()
            }
            pp_specs[str(pid)] = PortProjectSpec(
                project_id=str(pid),
                display_name_zh=str(p_obj.get("display_name_zh", pid)),
                cash_fee=parse_exact_fraction(p_obj.get("cash_fee", "0"), field_name=f"port_projects.{pid}.cash_fee"),
                build_days=parse_strict_int(p_obj.get("build_days", 1), field_name=f"port_projects.{pid}.build_days"),
                required_materials=mats,
                required_current_shipyard_tier=p_obj.get("required_current_shipyard_tier"),
                target_shipyard_tier=p_obj.get("target_shipyard_tier"),
                required_current_harbor_depth=p_obj.get("required_current_harbor_depth"),
                target_harbor_depth=p_obj.get("target_harbor_depth"),
                require_deep_harbor=bool(p_obj.get("require_deep_harbor", False)),
                required_current_wall_stage=(
                    parse_strict_int(p_obj["required_current_wall_stage"], field_name=f"port_projects.{pid}.required_current_wall_stage")
                    if p_obj.get("required_current_wall_stage") is not None
                    else None
                ),
                target_wall_stage=(
                    parse_strict_int(p_obj["target_wall_stage"], field_name=f"port_projects.{pid}.target_wall_stage")
                    if p_obj.get("target_wall_stage") is not None
                    else None
                ),
                min_population=parse_strict_int(p_obj.get("min_population", 0), field_name=f"port_projects.{pid}.min_population"),
            )
        pg_cfg = PolityGovernanceConfig(
            enabled=pg_enabled,
            standing_points_divisor_taels=parse_exact_fraction(
                pg_raw.get("standing_points_divisor_taels", "10"),
                field_name="polity_governance.standing_points_divisor_taels",
            ),
            starting_home_circle_tier=parse_strict_int(
                pg_raw.get("starting_home_circle_tier", 1),
                field_name="polity_governance.starting_home_circle_tier",
            ),
            tier_thresholds_points=tier_thresholds,
            tax_multiplier_by_tier=tax_mults,
            governor_local_tax_multiplier=parse_exact_fraction(
                pg_raw.get("governor_local_tax_multiplier", "0.00"),
                field_name="polity_governance.governor_local_tax_multiplier",
            ),
            land_rent_multiplier_by_tier=lr_mults,
            governor_local_land_rent_multiplier=parse_exact_fraction(
                pg_raw.get("governor_local_land_rent_multiplier", "1.00"),
                field_name="polity_governance.governor_local_land_rent_multiplier",
            ),
            governor_dividend_rate=parse_exact_fraction(
                pg_raw.get("governor_dividend_rate", "0.12"),
                field_name="polity_governance.governor_dividend_rate",
            ),
            governor_dividend_treasury_floor=parse_exact_fraction(
                pg_raw.get("governor_dividend_treasury_floor", "5000"),
                field_name="polity_governance.governor_dividend_treasury_floor",
            ),
            governor_shipyard_fee_multiplier=parse_exact_fraction(
                pg_raw.get("governor_shipyard_fee_multiplier", "0.85"),
                field_name="polity_governance.governor_shipyard_fee_multiplier",
            ),
            governor_self_land_rent_multiplier=parse_exact_fraction(
                pg_raw.get("governor_self_land_rent_multiplier", "0.50"),
                field_name="polity_governance.governor_self_land_rent_multiplier",
            ),
            governor_tariff_options=tuple(
                sorted(
                    parse_exact_fraction(
                        v, field_name=f"polity_governance.governor_tariff_options[{i}]"
                    )
                    for i, v in enumerate(
                        pg_raw.get("governor_tariff_options")
                        or ["0.01", "0.02", "0.04"]
                    )
                )
            ),
            governor_workshop_land_rent_options=tuple(
                sorted(
                    parse_exact_fraction(
                        v,
                        field_name=f"polity_governance.governor_workshop_land_rent_options[{i}]",
                    )
                    for i, v in enumerate(
                        pg_raw.get("governor_workshop_land_rent_options")
                        or ["0.80", "1.00", "3.00"]
                    )
                )
            ),
            governor_policy_review_interval_days=parse_strict_int(
                pg_raw.get("governor_policy_review_interval_days", 15),
                field_name="polity_governance.governor_policy_review_interval_days",
            ),
            contribution_weights=c_weights,
            min_tier_for_warehouse=parse_strict_int(
                pg_raw.get("min_tier_for_warehouse", 1),
                field_name="polity_governance.min_tier_for_warehouse",
            ),
            min_tier_for_property=parse_strict_int(
                pg_raw.get("min_tier_for_property", 2),
                field_name="polity_governance.min_tier_for_property",
            ),
            min_tier_for_warship=parse_strict_int(
                pg_raw.get("min_tier_for_warship", 2),
                field_name="polity_governance.min_tier_for_warship",
            ),
            min_tier_for_governor=parse_strict_int(
                pg_raw.get("min_tier_for_governor", 3),
                field_name="polity_governance.min_tier_for_governor",
            ),
            governor_review_interval_days=parse_strict_int(
                pg_raw.get("governor_review_interval_days", 180),
                field_name="polity_governance.governor_review_interval_days",
            ),
            contribution_decay_ratio=parse_exact_fraction(
                pg_raw.get("contribution_decay_ratio", "0.50"),
                field_name="polity_governance.contribution_decay_ratio",
            ),
            ai_governor_upgrade_safety_mult=parse_exact_fraction(
                pg_raw.get("ai_governor_upgrade_safety_mult", "1.25"),
                field_name="polity_governance.ai_governor_upgrade_safety_mult",
            ),
            require_player_warehouse_for_governor=parse_strict_bool(
                pg_raw.get("require_player_warehouse_for_governor", True),
                field_name="polity_governance.require_player_warehouse_for_governor",
            ),
            port_project_buy_order_priority_rank=parse_strict_int(
                pp_raw.get("buy_order_priority_rank", 2),
                field_name="port_projects.buy_order_priority_rank",
            ),
            port_project_buy_order_price_multiplier=parse_exact_fraction(
                pp_raw.get("buy_order_price_multiplier", "1.20"),
                field_name="port_projects.buy_order_price_multiplier",
            ),
            port_project_buy_order_market_premium_multiplier=parse_exact_fraction(
                pp_raw.get("buy_order_market_premium_multiplier", "1.08"),
                field_name="port_projects.buy_order_market_premium_multiplier",
            ),
            port_projects=pp_specs,
            famine_governor_daily_standing_penalty_points=parse_strict_int(
                pg_raw.get("famine_governor_daily_standing_penalty_points", 5),
                field_name="polity_governance.famine_governor_daily_standing_penalty_points",
            ),
            famine_mothball_daily_standing_penalty_points=parse_strict_int(
                pg_raw.get("famine_mothball_daily_standing_penalty_points", 8),
                field_name="polity_governance.famine_mothball_daily_standing_penalty_points",
            ),
        )
        city_to_circle = {
            c.city_id: (c.trade_circle_id or c.gov_id) for c in bundle.world_map.cities
        }
        polity_governance = PolityGovernanceSystem(
            config=pg_cfg,
            money_scale=rules.money_scale,
            qty_scale=rules.qty_scale,
            city_to_circle=city_to_circle,
            city_local_polity_label={
                c.city_id: (c.local_polity_label or c.name_zh_tw)
                for c in bundle.world_map.cities
            },
            city_governor_title={
                c.city_id: (c.governor_title or "甲必丹")
                for c in bundle.world_map.cities
            },
            city_base_tax_rate={
                c.city_id: c.trade_tax_rate for c in bundle.world_map.cities
            },
        )
        polity_governance.set_excluded_trader_ids(official_routes.keys())
        for tr in selected_rivals:
            if tr.fleets:
                polity_governance.initialize_starting_standing(
                    trader_accounts[tr.trader_id], tr.fleets[0].home_port_id
                )

    official_procurement_engine: OfficialProcurementEngine | None = None
    if rules.official_procurement_raw is not None or official_procurement_enabled_override is True:
        op_raw = rules.official_procurement_raw or {}
        op_enabled = (
            parse_strict_bool(
                op_raw.get("enabled", True), field_name="official_procurement.enabled"
            )
            if official_procurement_enabled_override is None
            else official_procurement_enabled_override
        )
        op_cfg = OfficialProcurementConfig(
            enabled=op_enabled,
            interval_days=parse_strict_int(
                op_raw.get("interval_days", 90),
                field_name="official_procurement.interval_days",
            ),
            treasury_reserve_floor=parse_exact_fraction(
                op_raw.get("treasury_reserve_floor", "50000"),
                field_name="official_procurement.treasury_reserve_floor",
            ),
            surplus_tribute_ratio=parse_exact_fraction(
                op_raw.get("surplus_tribute_ratio", "0.22"),
                field_name="official_procurement.surplus_tribute_ratio",
            ),
            spend_ratio=parse_exact_fraction(
                op_raw.get("spend_ratio", "0.32"),
                field_name="official_procurement.spend_ratio",
            ),
            max_quarterly_budget_per_circle=parse_exact_fraction(
                op_raw.get("max_quarterly_budget_per_circle", "80000"),
                field_name="official_procurement.max_quarterly_budget_per_circle",
            ),
            max_single_good_budget_per_order=parse_exact_fraction(
                op_raw.get("max_single_good_budget_per_order", "25000"),
                field_name="official_procurement.max_single_good_budget_per_order",
            ),
            ordnance_share=parse_exact_fraction(
                op_raw.get("ordnance_share", "0.40"),
                field_name="official_procurement.ordnance_share",
            ),
            weapons_share_of_ordnance=parse_exact_fraction(
                op_raw.get("weapons_share_of_ordnance", "0.50"),
                field_name="official_procurement.weapons_share_of_ordnance",
            ),
            cannons_share_of_ordnance=parse_exact_fraction(
                op_raw.get("cannons_share_of_ordnance", "0.50"),
                field_name="official_procurement.cannons_share_of_ordnance",
            ),
            routine_luxury_whitelist=tuple(
                str(g)
                for g in op_raw.get(
                    "routine_luxury_whitelist",
                    ("silk", "porcelain", "lacquerware", "spices", "tea", "liquor"),
                )
            ),
            routine_ordnance_goods=tuple(
                str(g)
                for g in op_raw.get("routine_ordnance_goods", ("weapons", "cannons"))
            ),
            local_direct_buy_safety_days=parse_exact_fraction(
                op_raw.get("local_direct_buy_safety_days", "15"),
                field_name="official_procurement.local_direct_buy_safety_days",
            ),
            ordnance_local_direct_buy_safety_days=parse_exact_fraction(
                op_raw.get("ordnance_local_direct_buy_safety_days", "5"),
                field_name="official_procurement.ordnance_local_direct_buy_safety_days",
            ),
            local_sweep_interval_days=parse_strict_int(
                op_raw.get("local_sweep_interval_days", 15),
                field_name="official_procurement.local_sweep_interval_days",
            ),
            order_duration_days=parse_strict_int(
                op_raw.get("order_duration_days", 90),
                field_name="official_procurement.order_duration_days",
            ),
            buy_order_priority_rank=parse_strict_int(
                op_raw.get("buy_order_priority_rank", 3),
                field_name="official_procurement.buy_order_priority_rank",
            ),
            buy_order_price_multiplier=parse_exact_fraction(
                op_raw.get("buy_order_price_multiplier", "1.12"),
                field_name="official_procurement.buy_order_price_multiplier",
            ),
            buy_order_market_premium_multiplier=parse_exact_fraction(
                op_raw.get("buy_order_market_premium_multiplier", "1.04"),
                field_name="official_procurement.buy_order_market_premium_multiplier",
            ),
            buy_order_max_price_multiplier=parse_exact_fraction(
                op_raw.get("buy_order_max_price_multiplier", "1.35"),
                field_name="official_procurement.buy_order_max_price_multiplier",
            ),
        )
        city_to_circle = {
            c.city_id: (c.trade_circle_id or c.gov_id) for c in bundle.world_map.cities
        }
        official_procurement_engine = OfficialProcurementEngine(
            config=op_cfg,
            money_scale=rules.money_scale,
            qty_scale=rules.qty_scale,
            city_to_circle=city_to_circle,
            good_tiers=good_tiers,
        )

    from silver_sim.naval_combat import (
        AmmoSpec,
        AmmoType,
        NavalCombatConfig,
        NavalCombatSystem,
    )
    from silver_sim.pirate_director import (
        PirateBandTemplate,
        PirateDirector,
        PirateDirectorConfig,
    )
    from silver_sim.tavern import TavernConfig, TavernManager

    tavern_manager: TavernManager | None = None
    if rules.tavern_raw is not None or tavern_enabled_override is True:
        tv_raw = rules.tavern_raw or {}
        tv_enabled = (
            parse_strict_bool(tv_raw.get("enabled", True), field_name="tavern.enabled")
            if tavern_enabled_override is None
            else tavern_enabled_override
        )
        tv_cfg = TavernConfig(
            enabled=tv_enabled,
            recruit_fee_per_sailor=parse_exact_fraction(
                tv_raw.get("recruit_fee_per_sailor", "15"),
                field_name="tavern.recruit_fee_per_sailor",
            ),
            pool_cap_min=parse_strict_int(
                tv_raw.get("pool_cap_min", 20),
                field_name="tavern.pool_cap_min",
            ),
            pool_cap_per_pop_ratio=parse_exact_fraction(
                tv_raw.get("pool_cap_per_pop_ratio", "0.18"),
                field_name="tavern.pool_cap_per_pop_ratio",
            ),
            daily_regen_min=parse_strict_int(
                tv_raw.get("daily_regen_min", 2),
                field_name="tavern.daily_regen_min",
            ),
            daily_regen_per_pop_ratio=parse_exact_fraction(
                tv_raw.get("daily_regen_per_pop_ratio", "0.025"),
                field_name="tavern.daily_regen_per_pop_ratio",
            ),
            undercrew_speed_floor_ratio=parse_exact_fraction(
                tv_raw.get("undercrew_speed_floor_ratio", "0.50"),
                field_name="tavern.undercrew_speed_floor_ratio",
            ),
            armory_pts_per_sailor_cap=parse_strict_int(
                tv_raw.get("armory_pts_per_sailor_cap", 100),
                field_name="tavern.armory_pts_per_sailor_cap",
            ),
            armory_pts_per_weapon_unit=parse_strict_int(
                tv_raw.get("armory_pts_per_weapon_unit", 300),
                field_name="tavern.armory_pts_per_weapon_unit",
            ),
            default_auto_armory_max_unit_price=parse_exact_fraction(
                tv_raw.get("default_auto_armory_max_unit_price", "120"),
                field_name="tavern.default_auto_armory_max_unit_price",
            ),
            ai_auto_recruit_enabled=parse_strict_bool(
                tv_raw.get("ai_auto_recruit_enabled", True),
                field_name="tavern.ai_auto_recruit_enabled",
            ),
            rumor_max_hops=parse_strict_int(
                tv_raw.get("rumor_max_hops", 2),
                field_name="tavern.rumor_max_hops",
            ),
        )
        tavern_manager = TavernManager(
            config=tv_cfg,
            money_scale=rules.money_scale,
            qty_scale=rules.qty_scale,
        )

    naval_combat: NavalCombatSystem | None = None
    if rules.naval_combat_raw is not None or naval_combat_enabled_override is True:
        nc_raw = rules.naval_combat_raw or {}
        nc_enabled = (
            parse_strict_bool(nc_raw.get("enabled", True), field_name="naval_combat.enabled")
            if naval_combat_enabled_override is None
            else naval_combat_enabled_override
        )
        raw_ammo = nc_raw.get("ammo_multipliers") or {}
        ammo_specs: dict[AmmoType, AmmoSpec] = {}
        for at in (AmmoType.SOLID, AmmoType.CHAIN, AmmoType.GRAPE):
            entry = raw_ammo.get(at.value)
            if isinstance(entry, Mapping):
                ammo_specs[at] = AmmoSpec(
                    hull_mult=parse_exact_fraction(
                        entry["hull"], field_name=f"naval_combat.ammo_multipliers.{at.value}.hull"
                    ),
                    sail_mult=parse_exact_fraction(
                        entry["sail"], field_name=f"naval_combat.ammo_multipliers.{at.value}.sail"
                    ),
                    crew_mult=parse_exact_fraction(
                        entry["crew"], field_name=f"naval_combat.ammo_multipliers.{at.value}.crew"
                    ),
                    max_range=parse_strict_int(
                        entry["max_range"],
                        field_name=f"naval_combat.ammo_multipliers.{at.value}.max_range",
                    ),
                )
        heavy_types = frozenset(
            str(x) for x in (nc_raw.get("heavy_cannon_ship_types") or ())
        )
        default_nc = NavalCombatConfig()
        def _parse_bps_or_frac(bps_key: str, frac_key: str, default_frac: Fraction) -> Fraction:
            if bps_key in nc_raw:
                return Fraction(parse_strict_int(nc_raw[bps_key], field_name=f"naval_combat.{bps_key}"), 10000)
            if frac_key in nc_raw:
                return parse_exact_fraction(nc_raw[frac_key], field_name=f"naval_combat.{frac_key}")
            return default_frac
        def _parse_milli_or_frac(milli_key: str, frac_key: str, default_frac: Fraction) -> Fraction:
            if milli_key in nc_raw:
                return Fraction(parse_strict_int(nc_raw[milli_key], field_name=f"naval_combat.{milli_key}"), 1000)
            if frac_key in nc_raw:
                return parse_exact_fraction(nc_raw[frac_key], field_name=f"naval_combat.{frac_key}")
            return default_frac
        nc_cfg = NavalCombatConfig(
            enabled=nc_enabled,
            axis_min=parse_strict_int(nc_raw.get("axis_min", default_nc.axis_min), field_name="naval_combat.axis_min"),
            axis_max=parse_strict_int(nc_raw.get("axis_max", default_nc.axis_max), field_name="naval_combat.axis_max"),
            defender_start_x=parse_strict_int(nc_raw.get("defender_start_x", default_nc.defender_start_x), field_name="naval_combat.defender_start_x"),
            attacker_start_x=parse_strict_int(nc_raw.get("attacker_start_x", default_nc.attacker_start_x), field_name="naval_combat.attacker_start_x"),
            boarding_range=parse_strict_int(nc_raw.get("boarding_range", default_nc.boarding_range), field_name="naval_combat.boarding_range"),
            open_dist_range_mult_bps=parse_strict_int(nc_raw.get("open_dist_range_mult_bps", default_nc.open_dist_range_mult_bps), field_name="naval_combat.open_dist_range_mult_bps"),
            raider_open_dist_range_mult_bps=parse_strict_int(nc_raw.get("raider_open_dist_range_mult_bps", default_nc.raider_open_dist_range_mult_bps), field_name="naval_combat.raider_open_dist_range_mult_bps"),
            open_dist_unarmed_fallback=parse_strict_int(nc_raw.get("open_dist_unarmed_fallback", default_nc.open_dist_unarmed_fallback), field_name="naval_combat.open_dist_unarmed_fallback"),
            retreat_axis_pad=parse_strict_int(nc_raw.get("retreat_axis_pad", default_nc.retreat_axis_pad), field_name="naval_combat.retreat_axis_pad"),
            mid_cannon_range=parse_strict_int(nc_raw.get("mid_cannon_range", default_nc.mid_cannon_range), field_name="naval_combat.mid_cannon_range"),
            long_cannon_range=parse_strict_int(nc_raw.get("long_cannon_range", default_nc.long_cannon_range), field_name="naval_combat.long_cannon_range"),
            heavy_cannon_ship_types=heavy_types,
            skirmish_heavy_min_range=parse_strict_int(nc_raw.get("skirmish_heavy_min_range", default_nc.skirmish_heavy_min_range), field_name="naval_combat.skirmish_heavy_min_range"),
            skirmish_heavy_max_range=parse_strict_int(nc_raw.get("skirmish_heavy_max_range", default_nc.skirmish_heavy_max_range), field_name="naval_combat.skirmish_heavy_max_range"),
            skirmish_light_min_range=parse_strict_int(nc_raw.get("skirmish_light_min_range", default_nc.skirmish_light_min_range), field_name="naval_combat.skirmish_light_min_range"),
            skirmish_light_max_range=parse_strict_int(nc_raw.get("skirmish_light_max_range", default_nc.skirmish_light_max_range), field_name="naval_combat.skirmish_light_max_range"),
            skirmish_retreat_trigger_heavy=parse_strict_int(nc_raw.get("skirmish_retreat_trigger_heavy", default_nc.skirmish_retreat_trigger_heavy), field_name="naval_combat.skirmish_retreat_trigger_heavy"),
            skirmish_retreat_trigger_light=parse_strict_int(nc_raw.get("skirmish_retreat_trigger_light", default_nc.skirmish_retreat_trigger_light), field_name="naval_combat.skirmish_retreat_trigger_light"),
            skirmish_fallback_speed_mult=_parse_bps_or_frac("skirmish_fallback_speed_mult_bps", "skirmish_fallback_speed_mult", default_nc.skirmish_fallback_speed_mult),
            skirmish_broadside_damage_mult=parse_exact_fraction(nc_raw.get("skirmish_broadside_damage_mult", "1.15"), field_name="naval_combat.skirmish_broadside_damage_mult"),
            move_cells_to_axis_scale=_parse_milli_or_frac("move_cells_to_axis_scale_milli", "move_cells_to_axis_scale", default_nc.move_cells_to_axis_scale),
            sail_max_hp=parse_strict_int(nc_raw.get("sail_max_hp", default_nc.sail_max_hp), field_name="naval_combat.sail_max_hp"),
            sail_speed_base_ratio=parse_exact_fraction(nc_raw.get("sail_speed_base_ratio", "0.25"), field_name="naval_combat.sail_speed_base_ratio"),
            sail_speed_variable_ratio=parse_exact_fraction(nc_raw.get("sail_speed_variable_ratio", "0.75"), field_name="naval_combat.sail_speed_variable_ratio"),
            ammo_specs=ammo_specs if len(ammo_specs) == 3 else default_nc.ammo_specs,
            base_hull_damage_per_cannon=_parse_milli_or_frac("base_hull_damage_per_cannon_milli", "base_hull_damage_per_cannon", default_nc.base_hull_damage_per_cannon),
            base_sail_damage_per_cannon=_parse_milli_or_frac("base_sail_damage_per_cannon_milli", "base_sail_damage_per_cannon", default_nc.base_sail_damage_per_cannon),
            base_crew_shrapnel_per_cannon=_parse_milli_or_frac("base_crew_shrapnel_per_cannon_milli", "base_crew_shrapnel_per_cannon", default_nc.base_crew_shrapnel_per_cannon),
            hull_yellow_firepower_mult=parse_exact_fraction(nc_raw.get("hull_yellow_firepower_mult", "0.70"), field_name="naval_combat.hull_yellow_firepower_mult"),
            hull_red_firepower_mult=parse_exact_fraction(nc_raw.get("hull_red_firepower_mult", "0.40"), field_name="naval_combat.hull_red_firepower_mult"),
            anti_boarding_shrapnel_mult=parse_exact_fraction(nc_raw.get("anti_boarding_shrapnel_mult", "0.50"), field_name="naval_combat.anti_boarding_shrapnel_mult"),
            anti_boarding_melee_mult=parse_exact_fraction(nc_raw.get("anti_boarding_melee_mult", "0.15"), field_name="naval_combat.anti_boarding_melee_mult"),
            unarmed_boarding_power_mult=parse_exact_fraction(nc_raw.get("unarmed_boarding_power_mult", "0.35"), field_name="naval_combat.unarmed_boarding_power_mult"),
            unarmed_casualty_mult=parse_exact_fraction(nc_raw.get("unarmed_casualty_mult", "1.50"), field_name="naval_combat.unarmed_casualty_mult"),
            boarding_base_casualty_rate=_parse_bps_or_frac("melee_base_rate_bps", "boarding_base_casualty_rate", default_nc.boarding_base_casualty_rate),
            first_round_boarding_defense_mult_bps=parse_strict_int(nc_raw.get("first_round_boarding_defense_mult_bps", default_nc.first_round_boarding_defense_mult_bps), field_name="naval_combat.first_round_boarding_defense_mult_bps"),
            ally_cover_fire_mult_bps=parse_strict_int(nc_raw.get("ally_cover_fire_mult_bps", default_nc.ally_cover_fire_mult_bps), field_name="naval_combat.ally_cover_fire_mult_bps"),
            disengage_base_bps=parse_strict_int(nc_raw.get("disengage_base_bps", default_nc.disengage_base_bps), field_name="naval_combat.disengage_base_bps"),
            disengage_retreat_bonus_bps=parse_strict_int(nc_raw.get("disengage_retreat_bonus_bps", default_nc.disengage_retreat_bonus_bps), field_name="naval_combat.disengage_retreat_bonus_bps"),
            disengage_min_bps=parse_strict_int(nc_raw.get("disengage_min_bps", default_nc.disengage_min_bps), field_name="naval_combat.disengage_min_bps"),
            disengage_max_bps=parse_strict_int(nc_raw.get("disengage_max_bps", default_nc.disengage_max_bps), field_name="naval_combat.disengage_max_bps"),
            disengage_fail_pity_threshold=parse_strict_int(nc_raw.get("disengage_fail_pity_threshold", default_nc.disengage_fail_pity_threshold), field_name="naval_combat.disengage_fail_pity_threshold"),
            disengage_fail_pity_bonus_bps=parse_strict_int(nc_raw.get("disengage_fail_pity_bonus_bps", default_nc.disengage_fail_pity_bonus_bps), field_name="naval_combat.disengage_fail_pity_bonus_bps"),
            disengage_reboard_immunity_ticks=parse_strict_int(nc_raw.get("disengage_reboard_immunity_ticks", default_nc.disengage_reboard_immunity_ticks), field_name="naval_combat.disengage_reboard_immunity_ticks"),
            disengage_base_chance_pct=parse_strict_int(nc_raw.get("disengage_base_chance_pct", default_nc.disengage_base_chance_pct), field_name="naval_combat.disengage_base_chance_pct"),
            disengage_min_chance_pct=parse_strict_int(nc_raw.get("disengage_min_chance_pct", default_nc.disengage_min_chance_pct), field_name="naval_combat.disengage_min_chance_pct"),
            disengage_max_chance_pct=parse_strict_int(nc_raw.get("disengage_max_chance_pct", default_nc.disengage_max_chance_pct), field_name="naval_combat.disengage_max_chance_pct"),
            armory_cost_per_armed_tick=parse_strict_int(nc_raw.get("armory_cost_per_armed_tick", default_nc.armory_cost_per_armed_tick), field_name="naval_combat.armory_cost_per_armed_tick"),
            armory_cost_per_armed_death=parse_strict_int(nc_raw.get("armory_cost_per_armed_death", default_nc.armory_cost_per_armed_death), field_name="naval_combat.armory_cost_per_armed_death"),
            surrender_crew_ratio=parse_exact_fraction(nc_raw.get("surrender_crew_ratio", "0.25"), field_name="naval_combat.surrender_crew_ratio"),
            surrender_crew_low_pct=parse_strict_int(nc_raw.get("surrender_crew_low_pct", default_nc.surrender_crew_low_pct), field_name="naval_combat.surrender_crew_low_pct"),
            surrender_hull_pct=parse_strict_int(nc_raw.get("surrender_hull_pct", default_nc.surrender_hull_pct), field_name="naval_combat.surrender_hull_pct"),
            surrender_melee_disadvantage_bps=parse_strict_int(nc_raw.get("surrender_melee_disadvantage_bps", default_nc.surrender_melee_disadvantage_bps), field_name="naval_combat.surrender_melee_disadvantage_bps"),
            raider_chain_sail_threshold_pct=parse_strict_int(nc_raw.get("raider_chain_sail_threshold_pct", default_nc.raider_chain_sail_threshold_pct), field_name="naval_combat.raider_chain_sail_threshold_pct"),
            raider_hold_solid_hull_pct=parse_strict_int(nc_raw.get("raider_hold_solid_hull_pct", default_nc.raider_hold_solid_hull_pct), field_name="naval_combat.raider_hold_solid_hull_pct"),
            raider_boarding_power_ratio_bps=parse_strict_int(nc_raw.get("raider_boarding_power_ratio_bps", default_nc.raider_boarding_power_ratio_bps), field_name="naval_combat.raider_boarding_power_ratio_bps"),
            raider_retreat_hull_pct=parse_strict_int(nc_raw.get("raider_retreat_hull_pct", default_nc.raider_retreat_hull_pct), field_name="naval_combat.raider_retreat_hull_pct"),
            max_ships_per_fleet=parse_strict_int(nc_raw.get("max_ships_per_fleet", default_nc.max_ships_per_fleet), field_name="naval_combat.max_ships_per_fleet"),
            ransom_cargo_share=parse_exact_fraction(nc_raw.get("ransom_cargo_share", "0.40"), field_name="naval_combat.ransom_cargo_share"),
            ransom_cash_ratio_of_cargo_value=parse_exact_fraction(nc_raw.get("ransom_cash_ratio_of_cargo_value", "0.25"), field_name="naval_combat.ransom_cash_ratio_of_cargo_value"),
            ransom_cash_min_taels=parse_exact_fraction(nc_raw.get("ransom_cash_min_taels", "200"), field_name="naval_combat.ransom_cash_min_taels"),
            ransom_cash_max_taels=parse_exact_fraction(nc_raw.get("ransom_cash_max_taels", "5000"), field_name="naval_combat.ransom_cash_max_taels"),
            post_battle_immunity_ticks=parse_strict_int(nc_raw.get("post_battle_immunity_ticks", default_nc.post_battle_immunity_ticks), field_name="naval_combat.post_battle_immunity_ticks"),
            convoy_outgunned_retreat_enabled=parse_strict_bool(nc_raw.get("convoy_outgunned_retreat_enabled", default_nc.convoy_outgunned_retreat_enabled), field_name="naval_combat.convoy_outgunned_retreat_enabled"),
            bounty_per_pirate_ship_taels=parse_exact_fraction(nc_raw.get("bounty_per_pirate_ship_taels", "1200"), field_name="naval_combat.bounty_per_pirate_ship_taels"),
            scuttle_prize_per_ship_taels=parse_exact_fraction(nc_raw.get("scuttle_prize_per_ship_taels", "600"), field_name="naval_combat.scuttle_prize_per_ship_taels"),
            bounty_standing_points_per_ship=parse_strict_int(nc_raw.get("bounty_standing_points_per_ship", default_nc.bounty_standing_points_per_ship), field_name="naval_combat.bounty_standing_points_per_ship"),
            max_battle_ticks=parse_strict_int(nc_raw.get("max_battle_ticks", default_nc.max_battle_ticks), field_name="naval_combat.max_battle_ticks"),
            max_battle_reports_kept=parse_strict_int(nc_raw.get("max_battle_reports_kept", default_nc.max_battle_reports_kept), field_name="naval_combat.max_battle_reports_kept"),
            ai_ransom_hull_ratio=parse_exact_fraction(nc_raw.get("ai_ransom_hull_ratio", "0.40"), field_name="naval_combat.ai_ransom_hull_ratio"),
            ai_ransom_crew_ratio=parse_exact_fraction(nc_raw.get("ai_ransom_crew_ratio", "0.55"), field_name="naval_combat.ai_ransom_crew_ratio"),
            ai_ransom_unarmed_boarding_margin=parse_strict_int(nc_raw.get("ai_ransom_unarmed_boarding_margin", default_nc.ai_ransom_unarmed_boarding_margin), field_name="naval_combat.ai_ransom_unarmed_boarding_margin"),
            pirate_chain_shot_target_sail_threshold=parse_strict_int(nc_raw.get("pirate_chain_shot_target_sail_threshold", default_nc.pirate_chain_shot_target_sail_threshold), field_name="naval_combat.pirate_chain_shot_target_sail_threshold"),
            pirate_grape_shot_crew_ratio=parse_exact_fraction(nc_raw.get("pirate_grape_shot_crew_ratio", "0.40"), field_name="naval_combat.pirate_grape_shot_crew_ratio"),
            hit_base_pct=parse_strict_int(nc_raw.get("hit_base_pct", default_nc.hit_base_pct), field_name="naval_combat.hit_base_pct"),
            hit_min_pct=parse_strict_int(nc_raw.get("hit_min_pct", default_nc.hit_min_pct), field_name="naval_combat.hit_min_pct"),
            hit_max_pct=parse_strict_int(nc_raw.get("hit_max_pct", default_nc.hit_max_pct), field_name="naval_combat.hit_max_pct"),
            hit_ref_range=parse_strict_int(nc_raw.get("hit_ref_range", default_nc.hit_ref_range), field_name="naval_combat.hit_ref_range"),
            hit_range_slope=parse_exact_fraction(nc_raw.get("hit_range_slope", "0.50"), field_name="naval_combat.hit_range_slope"),
            evade_speed_mult=parse_strict_int(nc_raw.get("evade_speed_mult", default_nc.evade_speed_mult), field_name="naval_combat.evade_speed_mult"),
            evade_boarding_stance_mult=parse_exact_fraction(nc_raw.get("evade_boarding_stance_mult", "0.50"), field_name="naval_combat.evade_boarding_stance_mult"),
            grape_hit_bonus_pct=parse_strict_int(nc_raw.get("grape_hit_bonus_pct", default_nc.grape_hit_bonus_pct), field_name="naval_combat.grape_hit_bonus_pct"),
            captain_hit_stat_slope=parse_exact_fraction(nc_raw.get("captain_hit_stat_slope", "0.25"), field_name="naval_combat.captain_hit_stat_slope"),
        )
        naval_combat = NavalCombatSystem(
            config=nc_cfg,
            money_scale=rules.money_scale,
            qty_scale=rules.qty_scale,
            ship_types=ship_type_specs,
            rng_seed=effective_seed,
        )

    pirate_director: PirateDirector | None = None
    if rules.pirate_director_raw is not None or pirate_director_enabled_override is True:
        pd_raw = rules.pirate_director_raw or {}
        pd_enabled = (
            parse_strict_bool(pd_raw.get("enabled", True), field_name="pirate_director.enabled")
            if pirate_director_enabled_override is None
            else pirate_director_enabled_override
        )
        templates: list[PirateBandTemplate] = []
        for idx, t_item in enumerate(pd_raw.get("band_templates") or []):
            templates.append(
                PirateBandTemplate(
                    band_id=str(t_item["band_id"]),
                    name_zh_tw=str(t_item["name_zh_tw"]),
                    circle_gov_id=str(t_item["circle_gov_id"]),
                    chokepoint_id=str(t_item["chokepoint_id"]),
                    ship_types=tuple(str(st_id) for st_id in t_item["ship_types"]),
                    armory_ratio=parse_exact_fraction(
                        t_item.get("armory_ratio", "0.50"),
                        field_name=f"pirate_director.band_templates[{idx}].armory_ratio",
                    ),
                )
            )
        pd_cfg = PirateDirectorConfig(
            enabled=pd_enabled,
            target_active_bands=parse_strict_int(pd_raw.get("target_active_bands", 5), field_name="pirate_director.target_active_bands"),
            max_active_bands=parse_strict_int(pd_raw.get("max_active_bands", 6), field_name="pirate_director.max_active_bands"),
            respawn_cooldown_ticks=parse_strict_int(pd_raw.get("respawn_cooldown_ticks", 480), field_name="pirate_director.respawn_cooldown_ticks"),
            post_engagement_cooldown_ticks=parse_strict_int(pd_raw.get("post_engagement_cooldown_ticks", 336), field_name="pirate_director.post_engagement_cooldown_ticks"),
            fleet_intercept_cooldown_ticks=parse_strict_int(pd_raw.get("fleet_intercept_cooldown_ticks", 48), field_name="pirate_director.fleet_intercept_cooldown_ticks"),
            deterrence_avoid_multiplier=parse_exact_fraction(pd_raw.get("deterrence_avoid_multiplier", "1.35"), field_name="pirate_director.deterrence_avoid_multiplier"),
            patrol_speed_cells_per_tick=parse_exact_fraction(pd_raw.get("patrol_speed_cells_per_tick", "1.20"), field_name="pirate_director.patrol_speed_cells_per_tick"),
            ai_merchant_auto_ransom_enabled=parse_strict_bool(pd_raw.get("ai_merchant_auto_ransom_enabled", True), field_name="pirate_director.ai_merchant_auto_ransom_enabled"),
            band_templates=tuple(templates),
        )
        pirate_director = PirateDirector(
            config=pd_cfg,
            ship_types=ship_type_specs,
            hull_scale=(hull_cfg.hull_scale if hull_cfg is not None else DEFAULT_HULL_SCALE),
        )

    from silver_sim.broker_macro_stats import (
        BrokerMacroStatsEngine,
        DEFAULT_LONG_WINDOW_DAYS,
        DEFAULT_SHORT_WINDOW_DAYS,
        DEFAULT_STALE_AGE_DAYS,
    )

    bms_short = (
        rules.broker_intel.macro_stats_short_window_days
        if rules.broker_intel is not None
        else DEFAULT_SHORT_WINDOW_DAYS
    )
    bms_long = (
        rules.broker_intel.macro_stats_long_window_days
        if rules.broker_intel is not None
        else DEFAULT_LONG_WINDOW_DAYS
    )
    bms_stale = (
        rules.broker_intel.macro_stats_stale_age_days
        if rules.broker_intel is not None
        else DEFAULT_STALE_AGE_DAYS
    )
    broker_macro_stats = BrokerMacroStatsEngine(
        city_ids=city_sims.keys(),
        active_goods=[g.good_id for g in bundle.active_goods()],
        short_window_days=bms_short,
        long_window_days=bms_long,
        stale_age_days=bms_stale,
    )

    from silver_sim.rival_tycoon_director import (
        RivalBuildCatalog,
        RivalRecipeEntry,
        RivalTycoonDirector,
    )

    _r_h_mats = {
        gid: Quantity.from_fraction_ceil(qty_f, rules.qty_scale)
        for gid, qty_f in ce_cfg.housing_build_materials.items()
    }
    _r_h_mat_base = sum(
        (q.to_fraction() * std_mat_base_prices[g] for g, q in _r_h_mats.items()),
        Fraction(0, 1),
    )
    _r_h_cash = Money.from_fraction(
        _r_h_mat_base * h_cash_ratio, rules.money_scale, rounding=MoneyRounding.CITY_PAYS
    )
    _r_ws_mats: dict[int, dict[str, Quantity]] = {}
    _r_ws_cash: dict[int, Money] = {}
    for _tl, _mm in ce_cfg.workshop_build_materials_by_tier.items():
        _mq = {g: Quantity.from_fraction_ceil(qf, rules.qty_scale) for g, qf in _mm.items()}
        _r_ws_mats[_tl] = _mq
        _mb = sum(
            (q.to_fraction() * std_mat_base_prices[g] for g, q in _mq.items()),
            Fraction(0, 1),
        )
        _r_ws_cash[_tl] = Money.from_fraction(
            _mb * ce_cfg.workshop_cash_cost_ratio_for_tier(_tl),
            rules.money_scale,
            rounding=MoneyRounding.CITY_PAYS,
        )
    _r_recipes: dict[str, RivalRecipeEntry] = {}
    _active_gids = {g.good_id for g in bundle.active_goods()}
    _r_good_tiers = {g.good_id: getattr(g, "tier", 1) for g in bundle.goods}
    _r_max_w_by_tier = rules.standard_workshop_max_workers_by_tier
    for _rec in bundle.recipes:
        if _rec.output_good_id not in _active_gids:
            continue
        if _rec.output_good_id in _r_recipes:
            continue
        _tier = int(_r_good_tiers.get(_rec.output_good_id, 1))
        _max_w = int(_r_max_w_by_tier.get(_tier, 20))
        _inps = tuple(
            (ig, Quantity.from_fraction_ceil(iq * _max_w, rules.qty_scale))
            for ig, iq in sorted(_rec.inputs_per_worker_per_day.items())
            if ig in _active_gids and iq > 0
        )
        _r_recipes[_rec.output_good_id] = RivalRecipeEntry(
            recipe_id=_rec.recipe_id,
            output_good_id=_rec.output_good_id,
            tier=_tier,
            worker_class=_rec.worker_class,
            max_workers=_max_w,
            full_output_qty=Quantity.from_fraction_ceil(
                _rec.output_per_worker_per_day * _max_w, rules.qty_scale
            ),
            full_input_demands=_inps,
        )
    _r_city_circles = {
        c.city_id: (c.trade_circle_id or c.gov_id) for c in bundle.world_map.cities
    }
    rival_build_catalog = RivalBuildCatalog(
        housing_standard_beds=ce_cfg.housing_standard_beds,
        housing_build_days=ce_cfg.housing_build_days,
        housing_required_materials=_r_h_mats,
        housing_cash_cost=_r_h_cash,
        workshop_build_days=ce_cfg.workshop_build_days,
        workshop_required_materials_by_tier=_r_ws_mats,
        workshop_cash_cost_by_tier=_r_ws_cash,
        recipes_by_output=_r_recipes,
        base_prices=std_mat_base_prices,
        city_circles=_r_city_circles,
        good_tiers=_r_good_tiers,
    )
    rival_tycoon_director = (
        RivalTycoonDirector(
            rt_cfg,
            rival_doctrines=rival_doctrines,
            rival_home_ports=rival_home_ports,
            rival_starting_preset_id=eff_preset_id,
            build_catalog=rival_build_catalog,
            difficulty_preset=eff_diff_id,
            trade_fleet_profile=eff_tf_profile,
            industry_profile=eff_ind_profile,
            politics_profile=eff_pol_profile,
        )
        if rival_doctrines and rules.rival_tycoon_raw is not None and rt_cfg.director_enabled
        else None
    )

    from silver_sim.property_acquisition import parse_property_acquisition_config
    from silver_sim.warehouse_keeper import (
        WarehouseKeeper,
        parse_warehouse_keeper_config,
    )

    property_acq_cfg = parse_property_acquisition_config(rules.property_acquisition_raw)
    warehouse_keeper_cfg = parse_warehouse_keeper_config(rules.warehouse_keeper_raw)
    warehouse_keeper = WarehouseKeeper(
        warehouse_keeper_cfg, money_scale=rules.money_scale
    )

    market_share_engine: MarketShareEngine | None = None
    if rules.market_share_titles is not None:
        ms_circle_ports: dict[str, list[str]] = {}
        for cid_k, cir_k in city_to_circle_map.items():
            ms_circle_ports.setdefault(cir_k, []).append(cid_k)
        market_share_engine = MarketShareEngine(
            rules.market_share_titles,
            good_tiers={g.good_id: g.tier for g in active_goods},
            good_names_zh={g.good_id: g.name_zh_tw for g in active_goods},
            city_to_circle=city_to_circle_map,
            circle_ports=ms_circle_ports,
            circle_names_zh={
                gov.gov_id: gov.name_zh_tw for gov in bundle.world_map.governments
            },
            city_names_zh={c.city_id: c.name_zh_tw for c in bundle.world_map.cities},
            official_staple_trader_ids=official_routes.keys(),
        )

    world = MultiCityWorld(
        config=world_cfg,
        sea_chart=sea_chart,
        ledger=ledger,
        cities=city_sims,
        fleet_registry=fleet_registry,
        trader_ai_handler=trader_ai,
        city_expansion_handler=city_expansion_engine,
        intel_sync_hook=broker_intel_net,
        hull_repair_manager=hull_repair_mgr,
        harbor_lighterage_manager=harbor_lighterage_mgr,
        shipbuilding_manager=shipbuilding_mgr,
        accounting_engine=accounting_engine,
        maritime_network=maritime_network,
        polity_governance=polity_governance,
        official_procurement_engine=official_procurement_engine,
        tavern_manager=tavern_manager,
        naval_combat=naval_combat,
        pirate_director=pirate_director,
        broker_macro_stats=broker_macro_stats,
        auto_route_rules=(
            rules.auto_route.to_config_dict() if rules.auto_route is not None else None
        ),
        official_staple_service=official_staple_service,
        rival_fleet_evolver=rival_fleet_evolver,
        rival_tycoon_director=rival_tycoon_director,
        rival_build_catalog=rival_build_catalog,
        warehouse_keeper=warehouse_keeper,
        trader_display_names=trader_display_names,
        property_acquisition_config=property_acq_cfg,
        emergency_relief_raw=rules.emergency_relief_raw,
        housing_cash_cost_ratio=h_cash_ratio,
        workshop_cash_cost_ratio=ce_cfg.construction_cash_cost_ratio_of_materials,
        workshop_cash_cost_ratio_by_tier=(
            dict(ce_cfg.workshop_construction_cash_cost_ratio_of_materials_by_tier)
            if ce_cfg.workshop_construction_cash_cost_ratio_of_materials_by_tier
            is not None
            else None
        ),
        world_seed=effective_seed,
    )
    if market_share_engine is not None and hasattr(world, "set_market_share_engine"):
        world.set_market_share_engine(market_share_engine)
    if broker_intel_net is not None:
        broker_intel_net.initialize_world(world, current_tick=0)
    if trader_advisor_cfg is not None and trader_advisor_cfg.enabled:
        trader_ai.initialize_advisor_mandates(world, current_tick=0)

    return BuiltWorld(
        bundle=bundle,
        world=world,
        ledger=ledger,
        sea_chart=sea_chart,
        price_model=price_model,
        city_configs=city_configs,
        world_config=world_cfg,
        trader_ai_config=trader_ai_cfg,
        trader_ai=trader_ai,
        ship_types=ship_type_specs,
        gov_accounts=gov_accounts,
        city_accounts=city_accounts,
        trader_accounts=trader_accounts,
        city_expansion_config=ce_cfg,
        city_expansion_engine=city_expansion_engine,
        broker_intel=broker_intel_net,
        broker_macro_stats=broker_macro_stats,
        trader_advisor_config=trader_advisor_cfg,
        dockyard_accounts=dockyard_accounts,
        hull_repair_config=hull_cfg,
        hull_repair_manager=hull_repair_mgr,
        lighterage_accounts=lighterage_accounts,
        harbor_lighterage_config=lighterage_cfg,
        harbor_lighterage_manager=harbor_lighterage_mgr,
        accounting_engine=accounting_engine,
        shipbuilding_config=sb_cfg,
        shipbuilding_manager=shipbuilding_mgr,
        city_treasury_accounts=city_treasury_accounts,
        city_lord_accounts=city_lord_accounts,
        maritime_network=maritime_network,
        polity_governance=polity_governance,
        official_procurement_engine=official_procurement_engine,
        tavern_manager=tavern_manager,
        naval_combat=naval_combat,
        pirate_director=pirate_director,
        rival_tycoon_director=rival_tycoon_director,
        warehouse_keeper=warehouse_keeper,
        market_share=market_share_engine,
        mirror_player_start=bool(mirror_player_start),
        rival_difficulty_preset=eff_diff_id,
        rival_trade_fleet_profile=eff_tf_profile,
        rival_industry_profile=eff_ind_profile,
        rival_politics_profile=eff_pol_profile,
    )
