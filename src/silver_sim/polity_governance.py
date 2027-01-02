"""五大通商圈雙層制度、三階商引特權與特許商首委任制（Stage 1 / G9A）。

設計原則：
1. 熱路徑 0 per-tick 開銷：商引與單港貢獻僅於事件發生（市場納稅、交急單、繳地租）時做無損 raw 累加。
2. 雙層政體模型：每港具備史實地方名號 `local_polity_label`（顯示用）與五大通商圈 `trade_circle_id`（機制用）。
3. 零浮點精確整數累積：以「無折扣基礎稅額等值（trade_amount_raw * base_tax_rate）」為統一基準，
   再乘以活動權重（1.0x / 1.5x / 2.0x / 4.0x），永不因單筆小額交易被截斷歸零。
4. 嚴格公私分離：商首授權擴建官辦船廠或疏浚深水航道一律動用該港 `CITY_TREASURY`，絕不觸碰商首私庫。
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING, Any

from silver_sim.buy_orders import BuyOrderPurpose, PortBuyOrder
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.harbor_lighterage import HarborDepth
from silver_sim.ledger import (
    MARS_POOL_ACCOUNT,
    AccountId,
    AccountType,
    ExpenseNature,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.shipbuilding import ShipyardTier

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld


@dataclass(frozen=True)
class PortProjectSpec:
    """官辦港務工程規格（鏡像 `godot/config/m7_port_projects.json` / `economy_rules.json`）。"""

    project_id: str
    display_name_zh: str
    cash_fee: Fraction
    build_days: int
    required_materials: Mapping[str, Fraction]
    required_current_shipyard_tier: str | None = None
    target_shipyard_tier: str | None = None
    required_current_harbor_depth: str | None = None
    target_harbor_depth: str | None = None
    require_deep_harbor: bool = False
    required_current_wall_stage: int | None = None
    target_wall_stage: int | None = None
    min_population: int = 0


@dataclass(frozen=True)
class ActivePortProject:
    """單港進行中之官辦工程（先籌料後施工，公庫出資）。"""

    project_id: str
    city_id: str
    started_day: int
    build_days_remaining: int
    status: str  # "gathering" | "building" | "completed"
    required_raw: dict[str, int]
    delivered_raw: dict[str, int]
    order_ids: dict[str, str]
    cash_paid_raw: int
    target_id: str = ""
    completed_day: int | None = None


@dataclass(frozen=True)
class PolityGovernanceConfig:
    """五大通商圈治理與商引規則設定（全部源自 `data/economy_rules.json`）。"""

    enabled: bool = True
    standing_points_divisor_taels: Fraction = Fraction(10, 1)
    starting_home_circle_tier: int = 1
    tier_thresholds_points: Mapping[int, int] = field(
        default_factory=lambda: {0: 0, 1: 50, 2: 350, 3: 700}
    )
    tax_multiplier_by_tier: Mapping[int, Fraction] = field(
        default_factory=lambda: {
            0: Fraction(1, 1),
            1: Fraction(4, 5),
            2: Fraction(1, 2),
            3: Fraction(3, 10),
        }
    )
    governor_local_tax_multiplier: Fraction = Fraction(0, 1)
    land_rent_multiplier_by_tier: Mapping[int, Fraction] = field(
        default_factory=lambda: {
            0: Fraction(1, 1),
            1: Fraction(1, 1),
            2: Fraction(1, 1),
            3: Fraction(1, 1),
        }
    )
    governor_local_land_rent_multiplier: Fraction = Fraction(1, 1)
    governor_dividend_rate: Fraction = Fraction(3, 25)
    governor_dividend_treasury_floor: Fraction = Fraction(5000, 1)
    governor_shipyard_fee_multiplier: Fraction = Fraction(17, 20)
    governor_self_land_rent_multiplier: Fraction = Fraction(1, 2)
    governor_tariff_options: tuple[Fraction, ...] = (
        Fraction(1, 100),
        Fraction(1, 50),
        Fraction(1, 25),
    )
    governor_workshop_land_rent_options: tuple[Fraction, ...] = (
        Fraction(4, 5),
        Fraction(1, 1),
        Fraction(3, 1),
    )
    governor_policy_review_interval_days: int = 15
    contribution_weights: Mapping[str, Fraction] = field(
        default_factory=lambda: {
            "market_trade": Fraction(1, 1),
            "buy_order_city_or_ship": Fraction(3, 2),
            "buy_order_official_routine": Fraction(2, 1),
            "buy_order_official_emergency": Fraction(4, 1),
            "land_rent": Fraction(1, 1),
        }
    )
    min_tier_for_warehouse: int = 1
    min_tier_for_property: int = 2
    min_tier_for_warship: int = 2
    min_tier_for_governor: int = 3
    governor_review_interval_days: int = 180
    contribution_decay_ratio: Fraction = Fraction(1, 2)
    ai_governor_upgrade_safety_mult: Fraction = Fraction(5, 4)
    require_player_warehouse_for_governor: bool = True
    port_project_buy_order_priority_rank: int = 2
    port_project_buy_order_price_multiplier: Fraction = Fraction(6, 5)
    port_project_buy_order_market_premium_multiplier: Fraction = Fraction(27, 25)
    port_projects: Mapping[str, PortProjectSpec] = field(default_factory=dict)
    famine_governor_daily_standing_penalty_points: int = 5
    famine_mothball_daily_standing_penalty_points: int = 8


@dataclass(frozen=True)
class GovernorReviewRecord:
    """單期單港商首委任評定結果。"""

    day_index: int
    city_id: str
    previous_governor: AccountId | None
    appointed_governor: AccountId | None
    winning_contribution_raw: int
    candidate_count: int


class PolityGovernanceSystem:
    """五大通商圈商引、税率折扣、建築／戰艦守門、特許商首委任與官辦港務工程控制器。"""

    def __init__(
        self,
        *,
        config: PolityGovernanceConfig,
        money_scale: int,
        qty_scale: int,
        city_to_circle: Mapping[str, str],
        city_local_polity_label: Mapping[str, str] | None = None,
        city_governor_title: Mapping[str, str] | None = None,
        city_base_tax_rate: Mapping[str, Fraction] | None = None,
    ) -> None:
        if config.governor_dividend_rate < 0 or config.governor_dividend_rate > 1:
            raise ValueError(
                f"governor_dividend_rate must be in [0, 1], got {config.governor_dividend_rate}"
            )
        if config.governor_dividend_treasury_floor < 0:
            raise ValueError(
                f"governor_dividend_treasury_floor must be >= 0, got {config.governor_dividend_treasury_floor}"
            )
        if config.governor_shipyard_fee_multiplier <= 0:
            raise ValueError(
                f"governor_shipyard_fee_multiplier must be > 0, got {config.governor_shipyard_fee_multiplier}"
            )
        if config.governor_self_land_rent_multiplier < 0:
            raise ValueError(
                f"governor_self_land_rent_multiplier must be >= 0, got {config.governor_self_land_rent_multiplier}"
            )
        if not config.governor_tariff_options:
            raise ValueError("governor_tariff_options must be non-empty")
        for opt in config.governor_tariff_options:
            if opt < 0 or opt > Fraction(1, 5):
                raise ValueError(
                    f"governor_tariff_options entry must be in [0, 1/5], got {opt}"
                )
        if not config.governor_workshop_land_rent_options:
            raise ValueError("governor_workshop_land_rent_options must be non-empty")
        for opt in config.governor_workshop_land_rent_options:
            if opt < 0:
                raise ValueError(
                    f"governor_workshop_land_rent_options entry must be >= 0, got {opt}"
                )
        if config.governor_policy_review_interval_days < 1:
            raise ValueError(
                f"governor_policy_review_interval_days must be >= 1, got {config.governor_policy_review_interval_days}"
            )
        self._config = config
        self._money_scale = money_scale
        self._qty_scale = qty_scale
        self._divisor_raw = max(
            1,
            Money.from_fraction(
                config.standing_points_divisor_taels,
                money_scale,
                rounding=MoneyRounding.CITY_RECEIVES,
            ).raw,
        )
        self._city_to_circle: dict[str, str] = dict(city_to_circle)
        self._circle_ids: tuple[str, ...] = tuple(sorted(set(self._city_to_circle.values())))
        self._city_local_label: dict[str, str] = dict(city_local_polity_label or {})
        self._city_governor_title: dict[str, str] = dict(city_governor_title or {})
        self._city_base_tax_rate: dict[str, Fraction] = dict(city_base_tax_rate or {})

        # 無損 raw 累加：circle_standing[(account_id, circle_id)] = raw
        self._circle_standing_raw: dict[tuple[AccountId, str], int] = {}
        # 單港滾動貢獻：port_contribution[(account_id, city_id)] = raw
        self._port_contribution_raw: dict[tuple[AccountId, str], int] = {}
        # 各港現任特許商首
        self._governors: dict[str, AccountId | None] = {cid: None for cid in self._city_to_circle}
        self._review_history: list[GovernorReviewRecord] = []
        # 單港官辦港務工程（進行中與已完成歷史）
        self._active_port_projects: dict[str, ActivePortProject] = {}
        self._completed_port_projects: dict[str, list[ActivePortProject]] = {}
        self._port_project_seq: int = 0
        # G28：每日公庫商稅／地租、商首分紅與政令冷卻
        self._today_city_tax_raw: dict[str, int] = {}
        self._today_land_rent_raw: dict[str, int] = {}
        self._governor_term_dividend_raw: dict[str, int] = {}
        self._city_total_dividend_raw: dict[str, int] = {}
        self._city_last_day_dividend_raw: dict[str, int] = {}
        self._account_total_dividend_raw: dict[AccountId, int] = {}
        self._last_policy_change_day: dict[str, int] = {}
        self._policy_cooldown_exempt: dict[str, bool] = {}
        # G28 Slice 2：拉弗曲線與連任安全不等式視窗追蹤
        self._window_city_tax_raw: dict[str, int] = {}
        self._prev_window_city_tax_raw: dict[str, int] = {}
        self._prev_tariff_rate: dict[str, Fraction] = {}
        self._laffer_cooldown_windows: dict[str, int] = {}
        self._window_days_elapsed: dict[str, int] = {}
        self._window_contrib_delta_raw: dict[tuple[AccountId, str], int] = {}
        self._ai_policy_history: list[dict[str, object]] = []

    @property
    def config(self) -> PolityGovernanceConfig:
        return self._config

    @property
    def enabled(self) -> bool:
        return self._config.enabled

    @property
    def divisor_raw(self) -> int:
        return self._divisor_raw

    @property
    def circle_ids(self) -> tuple[str, ...]:
        return self._circle_ids

    @property
    def review_history(self) -> tuple[GovernorReviewRecord, ...]:
        return tuple(self._review_history)

    def circle_of_city(self, city_id: str) -> str:
        return self._city_to_circle[city_id]

    def local_polity_label(self, city_id: str) -> str:
        return self._city_local_label.get(city_id, city_id)

    def governor_title(self, city_id: str) -> str:
        return self._city_governor_title.get(city_id, "甲必丹")

    def governor_of_city(self, city_id: str) -> AccountId | None:
        return self._governors.get(city_id)

    def set_governor(self, city_id: str, account_id: AccountId | None) -> None:
        self._governors[city_id] = account_id

    def initialize_starting_standing(self, account_id: AccountId, home_port_id: str) -> None:
        """開局母港所屬通商圈直接給予 Tier 1 起始聲望門檻；其餘 4 圈從 0 起步。"""
        home_circle = self._city_to_circle.get(home_port_id)
        if home_circle is None:
            return
        start_tier = max(0, self._config.starting_home_circle_tier)
        threshold_pts = self._config.tier_thresholds_points.get(start_tier, 0)
        start_raw = threshold_pts * self._divisor_raw
        key = (account_id, home_circle)
        if self._circle_standing_raw.get(key, 0) < start_raw:
            self._circle_standing_raw[key] = start_raw

    def standing_raw(self, account_id: AccountId, circle_id: str) -> int:
        return self._circle_standing_raw.get((account_id, circle_id), 0)

    def standing_points(self, account_id: AccountId, circle_id: str) -> int:
        return self.standing_raw(account_id, circle_id) // self._divisor_raw

    def standing_tier(self, account_id: AccountId, circle_id: str) -> int:
        pts = self.standing_points(account_id, circle_id)
        tier = 0
        for t in sorted(self._config.tier_thresholds_points.keys()):
            if pts >= self._config.tier_thresholds_points[t]:
                tier = t
        return tier

    def standing_tier_for_city(self, account_id: AccountId, city_id: str) -> int:
        circle_id = self._city_to_circle.get(city_id)
        if circle_id is None:
            return 0
        return self.standing_tier(account_id, circle_id)

    def port_contribution_raw(self, account_id: AccountId, city_id: str) -> int:
        return self._port_contribution_raw.get((account_id, city_id), 0)

    def port_contribution_points(self, account_id: AccountId, city_id: str) -> int:
        return self.port_contribution_raw(account_id, city_id) // self._divisor_raw

    def set_excluded_trader_ids(self, trader_ids: Any) -> None:
        self._excluded_trader_ids: frozenset[str] = frozenset(
            str(tid) for tid in trader_ids
        )

    def is_excluded_trader(self, trader_id: str) -> bool:
        return trader_id in getattr(self, "_excluded_trader_ids", ())

    def record_contribution(
        self,
        city_id: str,
        account_id: AccountId,
        base_tax_equiv_raw: int,
        weight_key: str,
    ) -> int:
        """事件驅動無損 raw 累加：依無折扣基礎稅額等值 × 權重同步累加商圈聲望與單港商首貢獻。"""
        if not self._config.enabled or base_tax_equiv_raw <= 0:
            return 0
        if account_id.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            return 0
        if (
            account_id.account_type is AccountType.TRADER
            and account_id.entity_id in getattr(self, "_excluded_trader_ids", ())
        ):
            return 0
        circle_id = self._city_to_circle.get(city_id)
        if circle_id is None:
            return 0
        weight = self._config.contribution_weights.get(weight_key, Fraction(1, 1))
        delta_raw = (base_tax_equiv_raw * weight.numerator) // weight.denominator
        if delta_raw <= 0:
            return 0
        c_key = (account_id, circle_id)
        self._circle_standing_raw[c_key] = self._circle_standing_raw.get(c_key, 0) + delta_raw
        p_key = (account_id, city_id)
        self._port_contribution_raw[p_key] = self._port_contribution_raw.get(p_key, 0) + delta_raw
        self._window_contrib_delta_raw[p_key] = self._window_contrib_delta_raw.get(p_key, 0) + delta_raw
        return delta_raw

    def penalize_standing_points(
        self,
        city_id: str,
        account_id: AccountId,
        penalty_points: int,
    ) -> int:
        """扣除商號於該港所屬通商圈商引積分與單港貢獻度（扣至 0 為止不變負）。"""
        if not self._config.enabled or penalty_points <= 0:
            return 0
        if account_id.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            return 0
        circle_id = self._city_to_circle.get(city_id)
        if circle_id is None:
            return 0
        deduct_raw = int(penalty_points) * self._divisor_raw
        c_key = (account_id, circle_id)
        cur_c = self._circle_standing_raw.get(c_key, 0)
        new_c = cur_c - deduct_raw if cur_c > deduct_raw else 0
        self._circle_standing_raw[c_key] = new_c
        p_key = (account_id, city_id)
        cur_p = self._port_contribution_raw.get(p_key, 0)
        new_p = cur_p - deduct_raw if cur_p > deduct_raw else 0
        self._port_contribution_raw[p_key] = new_p
        return cur_c - new_c

    def run_famine_accountability_check(
        self,
        world: MultiCityWorld,
        day_index: int,
    ) -> list[dict[str, object]]:
        """餓死城市問責：平民滿意度 < leave_threshold 且 rice/salt 處於嚴重缺貨時，
        扣減現任商首聲望及該港惡意封存糧鹽坊業主之商引與貢獻。"""
        if not self._config.enabled:
            return []
        from silver_sim.pricing import PriceBand
        from silver_sim.settlement import ResidentClass

        gov_pen = max(0, int(self._config.famine_governor_daily_standing_penalty_points))
        moth_pen = max(0, int(self._config.famine_mothball_daily_standing_penalty_points))
        events: list[dict[str, object]] = []
        if gov_pen <= 0 and moth_pen <= 0:
            return events

        for cid in sorted(world.list_city_ids()):
            sim = world.get_city(cid)
            leave_thr = sim.config.population_flow_config.leave_threshold
            com_sat = sim.satisfactions.get(ResidentClass.POOR, leave_thr)
            if com_sat >= leave_thr:
                continue
            mkt = sim.market
            staple_crisis = False
            for sg in ("rice", "salt"):
                if sg in mkt.price_model._profiles and mkt.current_band(sg) is PriceBand.BAND_0_CRITICAL:  # noqa: SLF001
                    staple_crisis = True
                    break
            if not staple_crisis:
                continue

            # 1) 在任主政商首失職扣分
            gov = self._governors.get(cid)
            if gov is not None and gov_pen > 0 and gov.account_type in (AccountType.PLAYER, AccountType.TRADER):
                actual_raw = self.penalize_standing_points(cid, gov, gov_pen)
                events.append(
                    {
                        "day_index": day_index,
                        "city_id": cid,
                        "reason": "famine_governor",
                        "account": gov,
                        "penalty_points": gov_pen,
                        "deducted_raw": actual_raw,
                    }
                )

            # 2) 饑荒封存糧鹽坊惡意斷供扣分
            if moth_pen > 0:
                for ws in sim.workshops:
                    if (
                        ws.is_mothballed
                        and ws.output_good_id in ("rice", "salt")
                        and ws.owner_account.account_type in (AccountType.PLAYER, AccountType.TRADER)
                    ):
                        actual_raw = self.penalize_standing_points(cid, ws.owner_account, moth_pen)
                        events.append(
                            {
                                "day_index": day_index,
                                "city_id": cid,
                                "reason": "famine_mothballed_staple_workshop",
                                "workshop_id": ws.workshop_id,
                                "good_id": ws.output_good_id,
                                "account": ws.owner_account,
                                "penalty_points": moth_pen,
                                "deducted_raw": actual_raw,
                            }
                        )
        return events

    def tax_multiplier(self, city_id: str, account_id: AccountId) -> Fraction:
        """回傳該帳戶於本港之商稅折扣乘數（主政單港商首 0.10；否則按通商圈 Tier 0..3）。"""
        if not self._config.enabled:
            return Fraction(1, 1)
        if account_id.account_type not in (AccountType.PLAYER, AccountType.TRADER):
            return Fraction(1, 1)
        if self._governors.get(city_id) == account_id:
            return self._config.governor_local_tax_multiplier
        tier = self.standing_tier_for_city(account_id, city_id)
        return self._config.tax_multiplier_by_tier.get(tier, Fraction(1, 1))

    def effective_trade_tax_rate(self, city_id: str, account_id: AccountId) -> Fraction:
        base_rate = self._city_base_tax_rate.get(city_id, Fraction(1, 50))
        return base_rate * self.tax_multiplier(city_id, account_id)

    def land_rent_multiplier(self, city_id: str, account_id: AccountId) -> Fraction:
        """預留地租折扣乘數接口（Stage 1 預設全為 1.00）。"""
        if not self._config.enabled:
            return Fraction(1, 1)
        if self._governors.get(city_id) == account_id:
            return self._config.governor_local_land_rent_multiplier
        tier = self.standing_tier_for_city(account_id, city_id)
        return self._config.land_rent_multiplier_by_tier.get(tier, Fraction(1, 1))

    def can_build_warehouse(
        self,
        city_id: str,
        account_id: AccountId,
        *,
        has_docked_fleet: bool,
    ) -> tuple[bool, str]:
        """《大航海家》式設棧前置：須有本號船隊停泊 ＋ 所屬通商圈 >= Tier 1。"""
        if not has_docked_fleet:
            return False, "須有本號船隊停泊於本港方可設立商棧"
        if not self._config.enabled:
            return True, ""
        tier = self.standing_tier_for_city(account_id, city_id)
        req = self._config.min_tier_for_warehouse
        if tier < req:
            return False, f"所屬通商圈商引未達 {req} 階（目前 {tier} 階）"
        return True, ""

    def can_build_property(
        self,
        city_id: str,
        account_id: AccountId,
        *,
        has_warehouse: bool,
    ) -> tuple[bool, str]:
        """工坊／民宅硬前置：商棧必為首棟建築 ＋ 所屬通商圈 >= Tier 2。"""
        if not has_warehouse:
            return False, "須先於本港設立自家商棧（商棧為首棟建築）"
        if not self._config.enabled:
            return True, ""
        tier = self.standing_tier_for_city(account_id, city_id)
        req = self._config.min_tier_for_property
        if tier < req:
            return False, f"所屬通商圈商引未達 {req} 階（目前 {tier} 階）"
        return True, ""

    def can_commission_warship(
        self,
        city_id: str,
        account_id: AccountId,
    ) -> tuple[bool, str]:
        """專屬戰艦訂造守門：買方於本港所屬通商圈須達 Tier 2 以上。"""
        if not self._config.enabled:
            return True, ""
        tier = self.standing_tier_for_city(account_id, city_id)
        req = self._config.min_tier_for_warship
        if tier < req:
            return False, f"訂造專屬戰艦須本港通商圈達 {req} 階（目前 {tier} 階）"
        return True, ""

    def active_port_project(self, city_id: str) -> ActivePortProject | None:
        return self._active_port_projects.get(city_id)

    def completed_port_projects(self, city_id: str) -> tuple[ActivePortProject, ...]:
        return tuple(self._completed_port_projects.get(city_id, ()))

    def port_candidates(
        self,
        world: MultiCityWorld,
        city_id: str,
    ) -> tuple[tuple[AccountId, int, int], ...]:
        """回傳符合本港商首候選資格者：(account_id, contribution_raw, standing_tier)，按貢獻降序。"""
        req_tier = self._config.min_tier_for_governor
        rows: list[tuple[AccountId, int, int]] = []
        seen: set[AccountId] = set()
        for acct, cid in self._port_contribution_raw:
            if cid != city_id or acct in seen:
                continue
            seen.add(acct)
            tier = self.standing_tier_for_city(acct, city_id)
            if tier < req_tier:
                continue
            if (
                acct.account_type is AccountType.PLAYER
                and self._config.require_player_warehouse_for_governor
                and not world.has_player_warehouse(city_id, acct.entity_id)
            ):
                continue
            contrib = self._port_contribution_raw.get((acct, city_id), 0)
            if contrib <= 0:
                continue
            rows.append((acct, contrib, tier))
        rows.sort(key=lambda r: (-r[1], r[0].account_type.value, r[0].entity_id))
        return tuple(rows)

    def governor_shipyard_terms(
        self, city_id: str, buyer_account: AccountId | None
    ) -> tuple[bool, Fraction]:
        """回傳 (is_governor_priority, cash_fee_multiplier)：僅在任本港商首享插隊與折扣。"""
        if not self._config.enabled or buyer_account is None:
            return False, Fraction(1, 1)
        incumbent = self._governors.get(city_id)
        if incumbent is not None and incumbent == buyer_account:
            return True, self._config.governor_shipyard_fee_multiplier
        return False, Fraction(1, 1)

    def record_daily_city_tax(self, city_id: str, amount_raw: int) -> None:
        if not self._config.enabled or amount_raw <= 0:
            return
        self._today_city_tax_raw[city_id] = self._today_city_tax_raw.get(city_id, 0) + amount_raw
        self._window_city_tax_raw[city_id] = self._window_city_tax_raw.get(city_id, 0) + amount_raw

    def record_daily_land_rent(self, city_id: str, amount_raw: int) -> None:
        if not self._config.enabled or amount_raw <= 0:
            return
        self._today_land_rent_raw[city_id] = self._today_land_rent_raw.get(city_id, 0) + amount_raw

    def governor_dividend_stats(
        self, city_id: str, account_id: AccountId | None = None
    ) -> dict[str, int]:
        return {
            "term_dividend_raw": self._governor_term_dividend_raw.get(city_id, 0),
            "city_total_dividend_raw": self._city_total_dividend_raw.get(city_id, 0),
            "last_day_dividend_raw": self._city_last_day_dividend_raw.get(city_id, 0),
            "account_total_dividend_raw": (
                self._account_total_dividend_raw.get(account_id, 0)
                if account_id is not None
                else 0
            ),
        }

    def policy_cooldown_remaining_days(self, city_id: str, current_day: int) -> int:
        if self._policy_cooldown_exempt.get(city_id, False):
            return 0
        last_day = self._last_policy_change_day.get(city_id)
        if last_day is None:
            return 0
        interval = max(1, self._config.governor_policy_review_interval_days)
        elapsed = current_day - last_day
        return max(0, interval - elapsed)

    def set_governor_port_policy(
        self,
        world: MultiCityWorld,
        actor_account: AccountId,
        city_id: str,
        tariff_rate: Fraction,
        non_gov_workshop_land_rent_mult: Fraction,
        current_day: int,
    ) -> dict[str, object]:
        """玩家與 AI 共用之商首轄港關稅與差別行規地租施政入口。"""
        if not self._config.enabled:
            raise ValueError("Polity governance is disabled")
        incumbent = self._governors.get(city_id)
        if incumbent is None or incumbent != actor_account:
            raise PermissionError(
                f"Account {actor_account} is not incumbent governor of {city_id!r}"
            )
        if tariff_rate not in self._config.governor_tariff_options:
            raise ValueError(
                f"tariff_rate {tariff_rate} not in allowed options {self._config.governor_tariff_options}"
            )
        if non_gov_workshop_land_rent_mult not in self._config.governor_workshop_land_rent_options:
            raise ValueError(
                f"non_gov_workshop_land_rent_mult {non_gov_workshop_land_rent_mult} "
                f"not in allowed options {self._config.governor_workshop_land_rent_options}"
            )
        cd_rem = self.policy_cooldown_remaining_days(city_id, current_day)
        if cd_rem > 0:
            raise ValueError(
                f"Governor policy cooldown active for {city_id!r}: {cd_rem} days remaining"
            )
        city = world.get_city(city_id)
        city.market.set_trade_tax_rate(tariff_rate)
        city.set_governor_land_rent_policy(
            actor_account,
            self._config.governor_self_land_rent_multiplier,
            non_gov_workshop_land_rent_mult,
        )
        self._last_policy_change_day[city_id] = current_day
        self._policy_cooldown_exempt[city_id] = False
        return {
            "city_id": city_id,
            "actor_account": actor_account,
            "tariff_rate": tariff_rate,
            "non_gov_workshop_land_rent_mult": non_gov_workshop_land_rent_mult,
            "governor_self_land_rent_mult": self._config.governor_self_land_rent_multiplier,
            "day_index": current_day,
        }

    def settle_daily_governor_dividends(
        self, world: MultiCityWorld, day_index: int
    ) -> tuple[dict[str, object], ...]:
        """特權①：每日結算轄港公庫當日實收商稅＋地租之 12% 商首分紅（受公庫安全底線截斷）。"""
        if not self._config.enabled:
            return ()
        rate = self._config.governor_dividend_rate
        reserve_floor_raw = Money.from_fraction(
            self._config.governor_dividend_treasury_floor,
            self._money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw

        payouts: list[dict[str, object]] = []
        for city_id in world.list_city_ids():
            tax_today = self._today_city_tax_raw.pop(city_id, 0)
            rent_today = self._today_land_rent_raw.pop(city_id, 0)
            self._city_last_day_dividend_raw[city_id] = 0
            gov_acct = self._governors.get(city_id)
            if (
                gov_acct is None
                or gov_acct.account_type not in (AccountType.PLAYER, AccountType.TRADER)
                or rate <= 0
            ):
                continue
            today_inflow_raw = tax_today + rent_today
            if today_inflow_raw <= 0:
                continue
            city = world.get_city(city_id)
            treasury = city.municipal_treasury_account
            treasury_bal_raw = world.ledger.balance_of(treasury).raw
            if treasury_bal_raw <= reserve_floor_raw:
                continue
            raw_div = (today_inflow_raw * rate.numerator) // rate.denominator
            payout_raw = min(raw_div, treasury_bal_raw - reserve_floor_raw)
            if payout_raw <= 0:
                continue
            world.ledger.transfer(
                day_index,
                TransferSpec(
                    category=MoneyFlowCategory.GOVERNOR_DIVIDEND,
                    from_account=treasury,
                    to_account=gov_acct,
                    amount=Money(raw=payout_raw, scale=self._money_scale),
                    nature=ExpenseNature.PASSIVE,
                    memo=f"governor_dividend:{city_id}:d{day_index}",
                ),
            )
            if world.accounting_engine is not None:
                world.accounting_engine.record_governor_dividend(
                    treasury_account=treasury,
                    governor_account=gov_acct,
                    amount_raw=payout_raw,
                )
            self._governor_term_dividend_raw[city_id] = (
                self._governor_term_dividend_raw.get(city_id, 0) + payout_raw
            )
            self._city_total_dividend_raw[city_id] = (
                self._city_total_dividend_raw.get(city_id, 0) + payout_raw
            )
            self._city_last_day_dividend_raw[city_id] = payout_raw
            self._account_total_dividend_raw[gov_acct] = (
                self._account_total_dividend_raw.get(gov_acct, 0) + payout_raw
            )
            payouts.append(
                {
                    "day_index": day_index,
                    "city_id": city_id,
                    "governor_account": gov_acct,
                    "today_inflow_raw": today_inflow_raw,
                    "payout_raw": payout_raw,
                }
            )
        return tuple(payouts)

    def run_governor_review(
        self,
        world: MultiCityWorld,
        day_index: int,
    ) -> tuple[GovernorReviewRecord, ...]:
        """每 `governor_review_interval_days` 天日終評定各港商首，並將舊單港貢獻乘 `0.50` 衰減留存。"""
        if not self._config.enabled:
            return ()
        interval = self._config.governor_review_interval_days
        if interval <= 0 or day_index <= 0 or day_index % interval != 0:
            return ()

        records: list[GovernorReviewRecord] = []
        for city_id in world.list_city_ids():
            if city_id not in self._city_to_circle:
                continue
            prev_gov = self._governors.get(city_id)
            candidates = self.port_candidates(world, city_id)
            if candidates:
                winner, win_score, _win_tier = candidates[0]
            else:
                winner, win_score = None, 0
            self._governors[city_id] = winner
            city = world.get_city(city_id)
            if winner is None:
                base_tax = self._city_base_tax_rate.get(city_id, city.market.trade_tax_rate)
                city.market.set_trade_tax_rate(base_tax)
                city.set_governor_land_rent_policy(None, Fraction(1, 1), Fraction(1, 1))
                self._governor_term_dividend_raw[city_id] = 0
                self._last_policy_change_day.pop(city_id, None)
                self._policy_cooldown_exempt[city_id] = False
                self._prev_tariff_rate.pop(city_id, None)
                self._prev_window_city_tax_raw.pop(city_id, None)
                self._laffer_cooldown_windows.pop(city_id, None)
            else:
                city.set_governor_land_rent_policy(
                    winner,
                    self._config.governor_self_land_rent_multiplier,
                    city.non_governor_workshop_land_rent_mult,
                )
                if winner != prev_gov:
                    self._governor_term_dividend_raw[city_id] = 0
                    self._policy_cooldown_exempt[city_id] = True
                    self._prev_tariff_rate.pop(city_id, None)
                    self._prev_window_city_tax_raw.pop(city_id, None)
                    self._laffer_cooldown_windows.pop(city_id, None)
            rec = GovernorReviewRecord(
                day_index=day_index,
                city_id=city_id,
                previous_governor=prev_gov,
                appointed_governor=winner,
                winning_contribution_raw=win_score,
                candidate_count=len(candidates),
            )
            records.append(rec)
            self._review_history.append(rec)

        # 所有單港貢獻按比例衰減（如 0.50），保留長期經營動能
        decay = self._config.contribution_decay_ratio
        new_contrib: dict[tuple[AccountId, str], int] = {}
        for key, raw_val in self._port_contribution_raw.items():
            decayed = (raw_val * decay.numerator) // decay.denominator
            if decayed > 0:
                new_contrib[key] = decayed
        self._port_contribution_raw = new_contrib

        return tuple(records)

    def authorize_governor_port_project(
        self,
        world: MultiCityWorld,
        city_id: str,
        actor_account: AccountId,
        project_id: str,
        day_index: int,
    ) -> ActivePortProject:
        """在任商首授權動用 `CITY_TREASURY` 公庫興建官辦船廠擴建或航道疏浚（嚴禁動用商首私庫）。"""
        if not self._config.enabled:
            raise ValueError("Polity governance is disabled")
        incumbent = self._governors.get(city_id)
        if incumbent is None or incumbent != actor_account:
            raise PermissionError(
                f"Account {actor_account} is not incumbent governor of {city_id!r}"
            )
        if city_id in self._active_port_projects:
            raise ValueError(f"Port {city_id!r} already has an active public project")
        spec = self._config.port_projects.get(project_id)
        if spec is None:
            raise KeyError(f"Unknown port project: {project_id!r}")

        city = world.get_city(city_id)
        sb_mgr = world.shipbuilding_manager
        lt_mgr = world.harbor_lighterage_manager
        if spec.required_current_shipyard_tier is not None:
            if sb_mgr is None:
                raise ValueError("ShipbuildingManager is required for shipyard upgrade")
            cur_tier = sb_mgr.facility_of(city_id).tier.value
            if cur_tier != spec.required_current_shipyard_tier:
                raise ValueError(
                    f"Project {project_id!r} requires shipyard tier {spec.required_current_shipyard_tier!r}, got {cur_tier!r}"
                )
        if spec.require_deep_harbor or spec.required_current_harbor_depth is not None:
            if lt_mgr is None:
                raise ValueError("HarborLighterageManager is required for harbor depth check")
            cur_depth = lt_mgr.harbor_depth_of(city_id).value
            if spec.require_deep_harbor and cur_depth != HarborDepth.DEEP.value:
                raise ValueError(f"Project {project_id!r} requires deep harbor")
            if (
                spec.required_current_harbor_depth is not None
                and cur_depth != spec.required_current_harbor_depth
            ):
                raise ValueError(
                    f"Project {project_id!r} requires depth {spec.required_current_harbor_depth!r}, got {cur_depth!r}"
                )
        if spec.required_current_wall_stage is not None and hasattr(world, "city_wall_stage_of"):
            cur_ws = world.city_wall_stage_of(city_id)
            if cur_ws != spec.required_current_wall_stage:
                raise ValueError(
                    f"Project {project_id!r} requires wall_stage {spec.required_current_wall_stage}, got {cur_ws}"
                )
        if spec.min_population > 0:
            pop = sum(city.populations.values())
            if pop < spec.min_population:
                raise ValueError(
                    f"Project {project_id!r} requires population >= {spec.min_population}, got {pop}"
                )

        treasury = city.municipal_treasury_account
        fee_money = Money.from_fraction(
            spec.cash_fee,
            self._money_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        )
        if world.ledger.balance_of(treasury).raw < fee_money.raw:
            raise ValueError(
                f"City treasury {treasury} insufficient for {project_id!r}: "
                f"bal={world.ledger.balance_of(treasury).raw} < fee={fee_money.raw}"
            )

        # 僅扣減市政公庫 CITY_TREASURY（絕不動用商首私庫 actor_account）
        world.ledger.transfer(
            day_index,
            TransferSpec(
                category=MoneyFlowCategory.CONSTRUCTION_COST,
                from_account=treasury,
                to_account=MARS_POOL_ACCOUNT,
                amount=fee_money,
                nature=ExpenseNature.PASSIVE,
                memo=f"port_project:{city_id}:{project_id}",
            ),
        )
        if world.accounting_engine is not None:
            world.accounting_engine.record_construction_cash(
                owner_account=treasury,
                cash_cost_raw=fee_money.raw,
                is_housing_construction=False,
            )

        self._port_project_seq += 1
        target_id = f"pp_{city_id}_{project_id}_{self._port_project_seq}"
        required_raw: dict[str, int] = {}
        delivered_raw: dict[str, int] = {}
        order_ids: dict[str, str] = {}
        for gid, qty_frac in sorted(spec.required_materials.items()):
            q = Quantity.from_fraction_ceil(qty_frac, self._qty_scale)
            required_raw[gid] = q.raw
            delivered_raw[gid] = 0
            base_price = city.market.price_model.profile_of(gid).base_price
            max_price = base_price * self._config.port_project_buy_order_price_multiplier
            oid = f"{target_id}_{gid}"
            order_ids[gid] = oid
            city.buy_order_book.add_order(
                PortBuyOrder(
                    order_id=oid,
                    city_id=city_id,
                    owner_account=treasury,
                    purpose=BuyOrderPurpose.CONSTRUCTION,
                    target_id=target_id,
                    good_id=gid,
                    remaining_qty=q,
                    max_unit_price=max_price,
                    priority_rank=self._config.port_project_buy_order_priority_rank,
                    created_day=day_index,
                    market_premium_multiplier=self._config.port_project_buy_order_market_premium_multiplier,
                    construction_kind="workshop",
                )
            )

        proj = ActivePortProject(
            project_id=project_id,
            city_id=city_id,
            started_day=day_index,
            build_days_remaining=spec.build_days,
            status="gathering" if required_raw else "building",
            required_raw=required_raw,
            delivered_raw=delivered_raw,
            order_ids=order_ids,
            cash_paid_raw=fee_money.raw,
            target_id=target_id,
        )
        self._active_port_projects[city_id] = proj
        return proj

    def on_construction_delivery(self, city_id: str, target_id: str, good_id: str, quantity: Quantity) -> bool:
        """若交貨對象為進行中港務工程，記錄到料並於齊料時轉入施工倒數；回傳是否命中。"""
        proj = self._active_port_projects.get(city_id)
        if proj is None or proj.target_id != target_id:
            return False
        proj.delivered_raw[good_id] = min(
            proj.required_raw[good_id],
            proj.delivered_raw.get(good_id, 0) + quantity.raw,
        )
        all_ready = all(
            proj.delivered_raw.get(g, 0) >= req for g, req in proj.required_raw.items()
        )
        if all_ready and proj.status == "gathering":
            self._active_port_projects[city_id] = ActivePortProject(
                project_id=proj.project_id,
                city_id=proj.city_id,
                started_day=proj.started_day,
                build_days_remaining=proj.build_days_remaining,
                status="building",
                required_raw=proj.required_raw,
                delivered_raw=proj.delivered_raw,
                order_ids=proj.order_ids,
                cash_paid_raw=proj.cash_paid_raw,
                target_id=proj.target_id,
            )
        return True

    def advance_port_projects_day(self, world: MultiCityWorld, day_index: int) -> tuple[ActivePortProject, ...]:
        """日終推進進行中官辦港務工程工期，竣工時升級船廠等級或疏浚深水港。"""
        if not self._active_port_projects:
            return ()
        finished: list[ActivePortProject] = []
        for cid in sorted(list(self._active_port_projects.keys())):
            proj = self._active_port_projects[cid]
            if proj.status != "building":
                continue
            rem = proj.build_days_remaining - 1
            if rem > 0:
                self._active_port_projects[cid] = ActivePortProject(
                    project_id=proj.project_id,
                    city_id=proj.city_id,
                    started_day=proj.started_day,
                    build_days_remaining=rem,
                    status="building",
                    required_raw=proj.required_raw,
                    delivered_raw=proj.delivered_raw,
                    order_ids=proj.order_ids,
                    cash_paid_raw=proj.cash_paid_raw,
                    target_id=proj.target_id,
                )
                continue
            spec = self._config.port_projects[proj.project_id]
            if spec.target_shipyard_tier is not None and world.shipbuilding_manager is not None:
                world.shipbuilding_manager.upgrade_tier(cid, ShipyardTier(spec.target_shipyard_tier))
            if (
                spec.target_harbor_depth == HarborDepth.DEEP.value
                and world.harbor_lighterage_manager is not None
            ):
                world.harbor_lighterage_manager.upgrade_harbor_to_deep(cid)
            if spec.target_wall_stage is not None and hasattr(world, "upgrade_city_wall_stage"):
                world.upgrade_city_wall_stage(cid, spec.target_wall_stage)
            done = ActivePortProject(
                project_id=proj.project_id,
                city_id=proj.city_id,
                started_day=proj.started_day,
                build_days_remaining=0,
                status="completed",
                required_raw=proj.required_raw,
                delivered_raw=proj.delivered_raw,
                order_ids=proj.order_ids,
                cash_paid_raw=proj.cash_paid_raw,
                target_id=proj.target_id,
                completed_day=day_index,
            )
            del self._active_port_projects[cid]
            self._completed_port_projects.setdefault(cid, []).append(done)
            finished.append(done)
        return tuple(finished)

    def run_ai_governor_upgrades(self, world: MultiCityWorld, day_index: int) -> tuple[ActivePortProject, ...]:
        """AI 受封商首在公庫達升級成本 safety_mult 倍安全線時，按「疏浚 → 船塢 → 城牆」順序立項。"""
        if not self._config.enabled:
            return ()
        started: list[ActivePortProject] = []
        safety_mult = self._config.ai_governor_upgrade_safety_mult
        sb_mgr = world.shipbuilding_manager
        lt_mgr = world.harbor_lighterage_manager
        priority_order = (
            "harbor_dredge",
            "shipyard_to_medium",
            "shipyard_to_large",
            "wall_to_inner",
            "wall_to_outer",
        )
        for cid in world.list_city_ids():
            gov = self._governors.get(cid)
            if gov is None or gov.account_type is not AccountType.TRADER:
                continue
            if cid in self._active_port_projects:
                continue
            city = world.get_city(cid)
            treasury_raw = world.ledger.balance_of(city.municipal_treasury_account).raw
            pop = sum(city.populations.values())
            cur_tier = sb_mgr.facility_of(cid).tier.value if sb_mgr is not None else None
            cur_depth = lt_mgr.harbor_depth_of(cid).value if lt_mgr is not None else None
            cur_ws = world.city_wall_stage_of(cid) if hasattr(world, "city_wall_stage_of") else None
            candidate_pid: str | None = None
            for pid in priority_order:
                spec_c = self._config.port_projects.get(pid)
                if spec_c is None:
                    continue
                if spec_c.required_current_shipyard_tier is not None and cur_tier != spec_c.required_current_shipyard_tier:
                    continue
                if spec_c.require_deep_harbor and cur_depth != HarborDepth.DEEP.value:
                    continue
                if spec_c.required_current_harbor_depth is not None and cur_depth != spec_c.required_current_harbor_depth:
                    continue
                if spec_c.required_current_wall_stage is not None and cur_ws != spec_c.required_current_wall_stage:
                    continue
                if spec_c.min_population > 0 and pop < spec_c.min_population:
                    continue
                candidate_pid = pid
                break
            if candidate_pid is None:
                continue
            spec = self._config.port_projects[candidate_pid]
            fee_raw = Money.from_fraction(
                spec.cash_fee, self._money_scale, rounding=MoneyRounding.CITY_RECEIVES
            ).raw
            required_bal_raw = (fee_raw * safety_mult.numerator) // safety_mult.denominator
            if treasury_raw >= required_bal_raw:
                started.append(
                    self.authorize_governor_port_project(world, cid, gov, candidate_pid, day_index)
                )
        return tuple(started)

    def _is_policy_reelection_safe(
        self,
        *,
        gov_contrib_raw: int,
        gov_vel: Fraction,
        d_rem: int,
        rivals: list[AccountId],
        contrib_by_acct: Mapping[AccountId, int],
        vel_by_acct: Mapping[AccountId, Fraction],
        base_lr: Mapping[AccountId, tuple[int, int]],
        cur_ws_mult: Fraction,
        cur_tau: Fraction,
        cand_ws_mult: Fraction,
        cand_tau: Fraction,
        w_lr: Fraction,
    ) -> bool:
        """第 1 關 — 內生政治連任安全不等式（純 Fraction 零浮點、零魔術數字）。"""
        gov_proj = Fraction(gov_contrib_raw, 1) + gov_vel * d_rem
        for rival in rivals:
            r_contrib = Fraction(contrib_by_acct.get(rival, 0), 1)
            r_vel = vel_by_acct.get(rival, Fraction(0, 1))
            ws_b, h_b = base_lr.get(rival, (0, 0))
            ws_lr_cur = Fraction(ws_b, 1) * cur_ws_mult * w_lr
            h_lr_cur = Fraction(h_b, 1) * w_lr
            non_lr_cur = max(Fraction(0, 1), r_vel - ws_lr_cur - h_lr_cur)
            ws_lr_new = Fraction(ws_b, 1) * cand_ws_mult * w_lr
            non_lr_new = (non_lr_cur * cand_tau / cur_tau) if cur_tau > 0 else non_lr_cur
            r_vel_new = h_lr_cur + ws_lr_new + non_lr_new
            r_proj = r_contrib + r_vel_new * d_rem
            if gov_proj <= r_proj:
                return False
        return True

    def _clear_window_contrib_for_city(self, city_id: str) -> None:
        to_del = [k for k in self._window_contrib_delta_raw if k[1] == city_id]
        for k in to_del:
            del self._window_contrib_delta_raw[k]

    @staticmethod
    def _resolve_politics_policy(
        world: MultiCityWorld,
        politics_profile: Any = None,
    ) -> tuple[bool, Fraction | None, bool]:
        src = politics_profile
        if src is None:
            director = getattr(world, "rival_tycoon_director", None)
            fn = getattr(director, "resolved_politics_profile", None) if director is not None else None
            if callable(fn):
                src = fn()
        if src is None:
            return (True, None, True)
        if isinstance(src, Mapping):
            allow_hike = bool(src.get("ai_governor_allow_tariff_hike", True))
            raw_cap = src.get("ai_governor_max_workshop_land_rent_mult", "")
            anti_rival = bool(src.get("ai_governor_anti_rival_defense_enabled", True))
        else:
            allow_hike = bool(getattr(src, "ai_governor_allow_tariff_hike", True))
            raw_cap = getattr(src, "ai_governor_max_workshop_land_rent_mult", None)
            anti_rival = bool(getattr(src, "ai_governor_anti_rival_defense_enabled", True))
        max_mult: Fraction | None
        if raw_cap is None:
            max_mult = None
        elif isinstance(raw_cap, Fraction):
            max_mult = raw_cap
        else:
            s = str(raw_cap).strip()
            max_mult = Fraction(s) if s else None
        return (allow_hike, max_mult, anti_rival)

    def run_ai_governor_policy_review(
        self,
        world: MultiCityWorld,
        day_index: int,
        politics_profile: Any = None,
    ) -> tuple[dict[str, object], ...]:
        """G28 Slice 2 + G32A 政商風氣三檔：零魔術數字 AI 商首施政決策樹（連任不等式 ＋ 缺糧救市 ＋ 養套殺地租 ＋ 實績拉弗曲線）。"""
        if not self._config.enabled:
            return ()
        from silver_sim.pricing import PriceBand
        from silver_sim.settlement import ResidentClass
        from silver_sim.warehouse import WarehouseOwnerType

        allow_tariff_hike, max_ws_lr_mult, anti_rival_defense = self._resolve_politics_policy(
            world, politics_profile
        )

        pol_interval = max(1, self._config.governor_policy_review_interval_days)
        rev_interval = max(1, self._config.governor_review_interval_days)
        rem_mod = day_index % rev_interval
        d_rem = rev_interval if rem_mod == 0 else (rev_interval - rem_mod)
        tariff_opts = tuple(sorted(self._config.governor_tariff_options))
        base_ws_lr_opts = tuple(sorted(self._config.governor_workshop_land_rent_options))
        if max_ws_lr_mult is not None:
            filtered_ws = tuple(m for m in base_ws_lr_opts if m <= max_ws_lr_mult)
            ws_lr_opts = filtered_ws if filtered_ws else (base_ws_lr_opts[0],)
        else:
            ws_lr_opts = base_ws_lr_opts
        w_lr = self._config.contribution_weights.get("land_rent", Fraction(1, 1))
        div_rate = self._config.governor_dividend_rate
        decisions: list[dict[str, object]] = []

        for cid in world.list_city_ids():
            if cid not in self._city_to_circle:
                continue
            self._window_days_elapsed[cid] = self._window_days_elapsed.get(cid, 0) + 1
            gov = self._governors.get(cid)
            if gov is None or gov.account_type is not AccountType.TRADER:
                continue
            is_new_exempt = self._policy_cooldown_exempt.get(cid, False)
            is_due = is_new_exempt or (day_index > 0 and day_index % pol_interval == 0)
            if not is_due:
                continue
            if self.policy_cooldown_remaining_days(cid, day_index) > 0:
                continue

            city = world.get_city(cid)
            cur_tau = city.market.trade_tax_rate
            cur_ws_mult = city.non_governor_workshop_land_rent_mult
            cur_window_tax = self._window_city_tax_raw.get(cid, 0)
            prev_window_tax = self._prev_window_city_tax_raw.get(cid)
            prev_tariff = self._prev_tariff_rate.get(cid)
            win_days = self._window_days_elapsed.get(cid, 0)

            base_lr = city.merchant_base_land_rent_breakdown()
            rivals_set: set[AccountId] = set()
            for cand_acct, _c_raw, _c_tier in self.port_candidates(world, cid):
                if cand_acct != gov:
                    rivals_set.add(cand_acct)
            for wid in city.warehouse_registry.list_warehouse_ids():
                if wid.owner_type is WarehouseOwnerType.PLAYER:
                    acct = AccountId(AccountType.PLAYER, wid.owner_id)
                elif wid.owner_type is WarehouseOwnerType.TRADER:
                    acct = AccountId(AccountType.TRADER, wid.owner_id)
                else:
                    continue
                if acct != gov:
                    rivals_set.add(acct)
            rivals = sorted(rivals_set, key=lambda a: (a.account_type.value, a.entity_id))

            contrib_by_acct: dict[AccountId, int] = {
                gov: self._port_contribution_raw.get((gov, cid), 0)
            }
            for r in rivals:
                contrib_by_acct[r] = self._port_contribution_raw.get((r, cid), 0)

            has_win_delta = any(
                k[1] == cid and v > 0 for k, v in self._window_contrib_delta_raw.items()
            )
            vel_by_acct: dict[AccountId, Fraction] = {}
            all_accts = [gov, *rivals]
            for acct in all_accts:
                if has_win_delta and win_days > 0:
                    vel_by_acct[acct] = Fraction(
                        self._window_contrib_delta_raw.get((acct, cid), 0), win_days
                    )
                else:
                    ws_b, h_b = base_lr.get(acct, (0, 0))
                    if acct == gov:
                        self_m = self._config.governor_self_land_rent_multiplier
                        vel_by_acct[acct] = (
                            Fraction(ws_b + h_b, 1) * self_m * w_lr
                        )
                    else:
                        vel_by_acct[acct] = (
                            Fraction(ws_b, 1) * cur_ws_mult + Fraction(h_b, 1)
                        ) * w_lr

            # 第 2 關 — 民生與缺糧救市關
            mkt = city.market
            mig_thr = city.config.satisfaction_config.migration_threshold
            poor_sat = city.satisfactions.get(ResidentClass.POOR, mig_thr)
            force_min_tariff = poor_sat < mig_thr
            if not force_min_tariff:
                for sg in ("rice", "salt"):
                    if sg in mkt.price_model._profiles:  # noqa: SLF001
                        band = mkt.current_band(sg)
                        if band in (PriceBand.BAND_0_CRITICAL, PriceBand.BAND_1_SHORTAGE):
                            force_min_tariff = True
                            break
            if force_min_tariff:
                allowed_tariffs = (tariff_opts[0],)
            elif not allow_tariff_hike:
                no_hike_opts = tuple(t for t in tariff_opts if t <= cur_tau)
                allowed_tariffs = no_hike_opts if no_hike_opts else (tariff_opts[0],)
            else:
                allowed_tariffs = tariff_opts

            # 第 3 關 (A) — 外商工坊地租「養・套・殺」（受政商風氣約束）
            lr_others_base = sum(
                ws_b for owner, (ws_b, _h_b) in base_lr.items() if owner != gov
            )
            gov_contrib_raw = contrib_by_acct[gov]
            gov_vel = vel_by_acct[gov]

            if lr_others_base == 0:
                chosen_ws_mult = ws_lr_opts[0]
            elif not anti_rival_defense:
                non_punitive = [m for m in ws_lr_opts if m <= Fraction(1, 1)]
                chosen_ws_mult = non_punitive[-1] if non_punitive else ws_lr_opts[0]
            else:
                safe_ws_opts: list[Fraction] = []
                for cand_m in ws_lr_opts:
                    if any(
                        self._is_policy_reelection_safe(
                            gov_contrib_raw=gov_contrib_raw,
                            gov_vel=gov_vel,
                            d_rem=d_rem,
                            rivals=rivals,
                            contrib_by_acct=contrib_by_acct,
                            vel_by_acct=vel_by_acct,
                            base_lr=base_lr,
                            cur_ws_mult=cur_ws_mult,
                            cur_tau=cur_tau,
                            cand_ws_mult=cand_m,
                            cand_tau=cand_t,
                            w_lr=w_lr,
                        )
                        for cand_t in allowed_tariffs
                    ):
                        safe_ws_opts.append(cand_m)
                if safe_ws_opts:
                    chosen_ws_mult = max(
                        safe_ws_opts,
                        key=lambda m: (div_rate * m * lr_others_base, -m),
                    )
                else:
                    chosen_ws_mult = ws_lr_opts[0]

            # 第 3 關 (B) — 外商關稅「實績拉弗曲線自適應校準」（受允許加稅與反對手防禦約束）
            laffer_rollback = False
            if force_min_tariff:
                chosen_tau = tariff_opts[0]
            elif (
                not is_new_exempt
                and prev_tariff is not None
                and cur_tau > prev_tariff
                and prev_window_tax is not None
                and cur_window_tax < prev_window_tax
            ):
                lower_opts = [t for t in tariff_opts if t < cur_tau]
                chosen_tau = lower_opts[-1] if lower_opts else tariff_opts[0]
                self._laffer_cooldown_windows[cid] = 1
                laffer_rollback = True
            elif self._laffer_cooldown_windows.get(cid, 0) > 0:
                self._laffer_cooldown_windows[cid] = (
                    self._laffer_cooldown_windows[cid] - 1
                )
                le_opts = [t for t in allowed_tariffs if t <= cur_tau]
                target_tau = le_opts[-1] if le_opts else allowed_tariffs[0]
                if not anti_rival_defense:
                    chosen_tau = target_tau
                else:
                    chosen_tau = allowed_tariffs[0]
                    for cand_t in reversed([t for t in allowed_tariffs if t <= target_tau]):
                        if self._is_policy_reelection_safe(
                            gov_contrib_raw=gov_contrib_raw,
                            gov_vel=gov_vel,
                            d_rem=d_rem,
                            rivals=rivals,
                            contrib_by_acct=contrib_by_acct,
                            vel_by_acct=vel_by_acct,
                            base_lr=base_lr,
                            cur_ws_mult=cur_ws_mult,
                            cur_tau=cur_tau,
                            cand_ws_mult=chosen_ws_mult,
                            cand_tau=cand_t,
                            w_lr=w_lr,
                        ):
                            chosen_tau = cand_t
                            break
            else:
                has_non_gov_activity = (
                    cur_window_tax > 0 or lr_others_base > 0 or len(rivals) > 0
                )
                if not anti_rival_defense:
                    safe_tariffs = list(allowed_tariffs)
                else:
                    safe_tariffs = [
                        t
                        for t in allowed_tariffs
                        if self._is_policy_reelection_safe(
                            gov_contrib_raw=gov_contrib_raw,
                            gov_vel=gov_vel,
                            d_rem=d_rem,
                            rivals=rivals,
                            contrib_by_acct=contrib_by_acct,
                            vel_by_acct=vel_by_acct,
                            base_lr=base_lr,
                            cur_ws_mult=cur_ws_mult,
                            cur_tau=cur_tau,
                            cand_ws_mult=chosen_ws_mult,
                            cand_tau=t,
                            w_lr=w_lr,
                        )
                    ]
                if not safe_tariffs:
                    chosen_tau = allowed_tariffs[0]
                elif has_non_gov_activity:
                    higher_safe = [t for t in safe_tariffs if t > cur_tau]
                    if higher_safe and allow_tariff_hike:
                        chosen_tau = higher_safe[0]
                    elif cur_tau in safe_tariffs:
                        chosen_tau = cur_tau
                    else:
                        le_safe = [t for t in safe_tariffs if t <= cur_tau]
                        chosen_tau = le_safe[-1] if le_safe else safe_tariffs[0]
                else:
                    if cur_tau in allowed_tariffs:
                        chosen_tau = cur_tau
                    else:
                        chosen_tau = allowed_tariffs[len(allowed_tariffs) // 2]

            self.set_governor_port_policy(
                world, gov, cid, chosen_tau, chosen_ws_mult, day_index
            )
            if is_new_exempt:
                self._prev_tariff_rate.pop(cid, None)
                self._prev_window_city_tax_raw.pop(cid, None)
            else:
                self._prev_tariff_rate[cid] = cur_tau
                self._prev_window_city_tax_raw[cid] = cur_window_tax
            self._window_city_tax_raw[cid] = 0
            self._window_days_elapsed[cid] = 0
            self._clear_window_contrib_for_city(cid)

            rec: dict[str, object] = {
                "day_index": day_index,
                "city_id": cid,
                "governor_account": gov,
                "tariff_rate": chosen_tau,
                "non_gov_workshop_land_rent_mult": chosen_ws_mult,
                "force_min_tariff": force_min_tariff,
                "laffer_rollback": laffer_rollback,
                "lr_others_base_raw": lr_others_base,
                "cur_window_tax_raw": cur_window_tax,
                "prev_window_tax_raw": prev_window_tax,
                "politics_allow_tariff_hike": allow_tariff_hike,
                "politics_max_workshop_land_rent_mult": (
                    "" if max_ws_lr_mult is None else str(max_ws_lr_mult)
                ),
                "politics_anti_rival_defense_enabled": anti_rival_defense,
            }
            decisions.append(rec)
            self._ai_policy_history.append(rec)

        return tuple(decisions)

    @property
    def ai_policy_history(self) -> tuple[dict[str, object], ...]:
        return tuple(self._ai_policy_history)

    def export_save_state(self) -> dict[str, object]:
        return {
            "enabled": self._config.enabled,
            "governors": {
                cid: ([a.account_type.value, a.entity_id] if a is not None else None)
                for cid, a in self._governors.items()
            },
            "today_city_tax_raw": dict(self._today_city_tax_raw),
            "today_land_rent_raw": dict(self._today_land_rent_raw),
            "governor_term_dividend_raw": dict(self._governor_term_dividend_raw),
            "city_total_dividend_raw": dict(self._city_total_dividend_raw),
            "city_last_day_dividend_raw": dict(self._city_last_day_dividend_raw),
            "account_total_dividend_raw": {
                f"{a.account_type.value}:{a.entity_id}": v
                for a, v in self._account_total_dividend_raw.items()
            },
            "last_policy_change_day": dict(self._last_policy_change_day),
            "policy_cooldown_exempt": dict(self._policy_cooldown_exempt),
            "window_city_tax_raw": dict(self._window_city_tax_raw),
            "prev_window_city_tax_raw": dict(self._prev_window_city_tax_raw),
            "prev_tariff_rate": {
                cid: f"{f.numerator}/{f.denominator}"
                for cid, f in self._prev_tariff_rate.items()
            },
            "laffer_cooldown_windows": dict(self._laffer_cooldown_windows),
            "window_days_elapsed": dict(self._window_days_elapsed),
            "window_contrib_delta_raw": {
                f"{a.account_type.value}:{a.entity_id}|{cid}": v
                for (a, cid), v in self._window_contrib_delta_raw.items()
            },
        }

    def restore_save_state(self, state: Mapping[str, object]) -> None:
        if "enabled" in state:
            object.__setattr__(self._config, "enabled", bool(state["enabled"]))
        self._today_city_tax_raw = dict(state.get("today_city_tax_raw", {}))  # type: ignore[arg-type]
        self._today_land_rent_raw = dict(state.get("today_land_rent_raw", {}))  # type: ignore[arg-type]
        self._governor_term_dividend_raw = dict(state.get("governor_term_dividend_raw", {}))  # type: ignore[arg-type]
        self._city_total_dividend_raw = dict(state.get("city_total_dividend_raw", {}))  # type: ignore[arg-type]
        self._city_last_day_dividend_raw = dict(state.get("city_last_day_dividend_raw", {}))  # type: ignore[arg-type]
        self._last_policy_change_day = dict(state.get("last_policy_change_day", {}))  # type: ignore[arg-type]
        self._policy_cooldown_exempt = dict(state.get("policy_cooldown_exempt", {}))  # type: ignore[arg-type]
        self._window_city_tax_raw = dict(state.get("window_city_tax_raw", {}))  # type: ignore[arg-type]
        self._prev_window_city_tax_raw = dict(state.get("prev_window_city_tax_raw", {}))  # type: ignore[arg-type]
        self._prev_tariff_rate = {
            str(cid): Fraction(str(v))
            for cid, v in dict(state.get("prev_tariff_rate", {})).items()  # type: ignore[arg-type]
        }
        self._laffer_cooldown_windows = dict(state.get("laffer_cooldown_windows", {}))  # type: ignore[arg-type]
        self._window_days_elapsed = dict(state.get("window_days_elapsed", {}))  # type: ignore[arg-type]
        raw_wc: dict[str, int] = dict(state.get("window_contrib_delta_raw", {}))  # type: ignore[arg-type]
        self._window_contrib_delta_raw = {}
        for k, v in raw_wc.items():
            acct_s, cid_s = k.split("|", 1)
            at_s, eid_s = acct_s.split(":", 1)
            self._window_contrib_delta_raw[(AccountId(AccountType(at_s), eid_s), cid_s)] = int(v)
        raw_ad: dict[str, int] = dict(state.get("account_total_dividend_raw", {}))  # type: ignore[arg-type]
        self._account_total_dividend_raw = {}
        for k, v in raw_ad.items():
            at_s, eid_s = k.split(":", 1)
            self._account_total_dividend_raw[AccountId(AccountType(at_s), eid_s)] = int(v)
