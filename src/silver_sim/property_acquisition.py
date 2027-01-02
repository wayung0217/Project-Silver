"""G27BA 雙軌 M&A 估值與產權收購引擎（純整數／Fraction 零浮點）。

核心公式（雙軌孰高）：
    final_price = ceil(max(NAV_floor, earnings_multiple_value) * control_premium)

其中：
- 方法 A（NAV 重置地價底線 — 不良資產抄底價）：
  eff_mat_val = max(Σ qty * base_price, Σ qty * live_market_price)
  replacement_cost = eff_mat_val * (1 + cash_cost_ratio)
  民宅 NAV = replacement_cost * zone_multiplier[zone_ring]
  工坊 NAV = replacement_cost * workshop_shell_multipliers_by_tier[tier] * zone_multiplier[zone_ring]
- 方法 B（近 30 日滾動年化收益估值 — Arm's-Length Mark-to-Market）：
  recorded_days > 0: annualized = (sum_profit / recorded_days) * days_per_year
  recorded_days == 0: annualized = 1 日備考（pro-forma）淨利 * days_per_year
  annualized <= 0 -> earnings_value = 0（自動跌回 NAV 不良資產底線）
  工坊 earnings_value = annualized * workshop_ebitda_years_multiple (預設 1.00 年)
  民宅 earnings_value = annualized * housing_noi_years_multiple (預設 3.00 年)
- 控制權溢價：
  公產（CITY / CITY_LORD / CITY_TREASURY）：1.00x（不設保留最後 1 座官坊限制）
  同行宿敵（TRADER）：1.30x（敵意併購 +30% 溢價）
- 安全護欄：
  嚴禁收購 PLAYER 資產、禁止自買自賣、90 天新建／併購產權保護冷卻鎖、
  現任主政商首轄港私產保護、買方在該城須已有私家商棧、買方餘額須充足。
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from fractions import Fraction
from typing import TYPE_CHECKING

from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    InsufficientFundsError,
    InvalidMoneyFlowError,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.simulation import (
    HousingBuildingSpec,
    SingleCitySimulation,
    WorkshopState,
    _resolve_housing_zone_ring,
)
from silver_sim.warehouse import WarehouseId, WarehouseOwnerType

if TYPE_CHECKING:
    from silver_sim.accounting import AccountingEngine


# ---------------------------------------------------------------- 預設常數（來源：G27BA 核定規格，零浮點十進位字串）
DEFAULT_DAYS_PER_YEAR: int = 360  # 一年結算日數（單位：日；規格已定）
DEFAULT_ROLLING_WINDOW_DAYS: int = 30  # 滾動營業利益視窗（單位：日；規格已定）
DEFAULT_PROTECTION_COOLDOWN_DAYS: int = 90  # 新建或併購產權保護冷卻鎖（單位：日；規格已定）
DEFAULT_WORKSHOP_ZONE_RING: str = "city_outer"  # 工坊無明確圈層時預設地段圈（規格已定）

DEFAULT_ZONE_MULTIPLIERS: dict[str, Fraction] = {
    "inner_core": Fraction("1.50"),  # 內城核心圈地價乘數（規格已定）
    "city_outer": Fraction("1.25"),  # 外城圈地價乘數（規格已定）
    "suburb": Fraction("1.10"),  # 郊區圈地價乘數（規格已定）
}
DEFAULT_WORKSHOP_SHELL_MULTIPLIERS_BY_TIER: dict[int, Fraction] = {
    1: Fraction("2.50"),  # 一級工坊殼重置乘數（規格已定）
    2: Fraction("3.00"),  # 二級工坊殼重置乘數（規格已定）
    3: Fraction("3.50"),  # 三級工坊殼重置乘數（規格已定）
}
DEFAULT_WORKSHOP_EBITDA_YEARS_MULTIPLE: Fraction = Fraction("1.00")  # 工坊年化 EBITDA 倍數（單位：年；規格已定）
DEFAULT_HOUSING_NOI_YEARS_MULTIPLE: Fraction = Fraction("3.00")  # 民宅年化 NOI 倍數（單位：年；規格已定）
DEFAULT_PUBLIC_CONTROL_PREMIUM: Fraction = Fraction("1.00")  # 公產收購控制權倍數（規格已定）
DEFAULT_HOSTILE_RIVAL_CONTROL_PREMIUM: Fraction = Fraction("1.30")  # 同行敵意併購控制權溢價倍數（規格已定）
DEFAULT_PROTECT_INCUMBENT_GOVERNOR_ASSETS: bool = True  # 現任主政商首轄港私產保護開關（規格已定）

# 拒絕原因常數（Python / Godot 1:1 對齊）
REJECT_TARGET_NOT_FOUND: str = "target_not_found"
REJECT_INVALID_BUYER: str = "invalid_buyer"
REJECT_TARGET_OWNED_BY_PLAYER: str = "target_owned_by_player"
REJECT_SELF_ACQUISITION: str = "self_acquisition"
REJECT_GOVERNOR_ASSET_PROTECTED: str = "governor_asset_protected"
REJECT_PROTECTION_COOLDOWN: str = "protection_cooldown"
REJECT_BUYER_WAREHOUSE_MISSING: str = "buyer_warehouse_missing"
REJECT_STANDING_TIER_TOO_LOW: str = "standing_tier_too_low"
REJECT_INSUFFICIENT_FUNDS: str = "insufficient_funds"

VALUATION_BASIS_NAV_FLOOR: str = "nav_floor"
VALUATION_BASIS_EARNINGS_MULTIPLE: str = "earnings_multiple"

_PUBLIC_SELLER_TYPES: frozenset[AccountType] = frozenset(
    {AccountType.CITY, AccountType.CITY_LORD, AccountType.CITY_TREASURY}
)


def _ceil_div_int(num: int, den: int) -> int:
    """精確正分母向上取整（與 MoneyRounding.CITY_RECEIVES 完全一致）。"""
    if den <= 0:
        raise ValueError(f"Denominator must be positive, got {den}")
    if num >= 0:
        return (num + den - 1) // den
    return -((-num) // den)


def _frac_to_raw_ceil(frac_raw: Fraction) -> int:
    return _ceil_div_int(frac_raw.numerator, frac_raw.denominator)


def _frac_to_raw_floor(frac_raw: Fraction) -> int:
    return frac_raw.numerator // frac_raw.denominator


@dataclass(frozen=True, slots=True)
class PropertyAcquisitionConfig:
    """產權收購與雙軌 M&A 估值參數組（純 Fraction／int，零浮點）。"""

    days_per_year: int = DEFAULT_DAYS_PER_YEAR
    rolling_window_days: int = DEFAULT_ROLLING_WINDOW_DAYS
    protection_cooldown_days: int = DEFAULT_PROTECTION_COOLDOWN_DAYS
    zone_multipliers: Mapping[str, Fraction] = field(
        default_factory=lambda: dict(DEFAULT_ZONE_MULTIPLIERS)
    )
    workshop_shell_multipliers_by_tier: Mapping[int, Fraction] = field(
        default_factory=lambda: dict(DEFAULT_WORKSHOP_SHELL_MULTIPLIERS_BY_TIER)
    )
    workshop_ebitda_years_multiple: Fraction = DEFAULT_WORKSHOP_EBITDA_YEARS_MULTIPLE
    housing_noi_years_multiple: Fraction = DEFAULT_HOUSING_NOI_YEARS_MULTIPLE
    public_control_premium: Fraction = DEFAULT_PUBLIC_CONTROL_PREMIUM
    hostile_rival_control_premium: Fraction = DEFAULT_HOSTILE_RIVAL_CONTROL_PREMIUM
    protect_incumbent_governor_assets: bool = DEFAULT_PROTECT_INCUMBENT_GOVERNOR_ASSETS
    default_workshop_zone_ring: str = DEFAULT_WORKSHOP_ZONE_RING


def _parse_strict_fraction_val(val: object, default: Fraction, field_name: str) -> Fraction:
    if val is None:
        return default
    if isinstance(val, bool):
        raise ValueError(f"{field_name} must not be bool")
    if isinstance(val, float):
        raise ValueError(f"{field_name} must not be float (zero-float rule)")
    if isinstance(val, Fraction):
        return val
    if isinstance(val, int):
        return Fraction(val, 1)
    if isinstance(val, str):
        return Fraction(val.strip())
    raise ValueError(f"{field_name} unsupported value: {val!r}")


def _parse_strict_int_val(val: object, default: int, field_name: str) -> int:
    if val is None:
        return default
    if isinstance(val, bool) or not isinstance(val, int):
        raise ValueError(f"{field_name} must be strict int, got {val!r}")
    return val


def parse_property_acquisition_config(
    raw: Mapping[str, object] | None,
) -> PropertyAcquisitionConfig:
    """從 economy_rules.json 之 property_acquisition 區塊解析零浮點設定。"""
    if not raw:
        return PropertyAcquisitionConfig()
    z_in = raw.get("zone_multipliers")
    zone_mults = dict(DEFAULT_ZONE_MULTIPLIERS)
    if isinstance(z_in, Mapping):
        for k, v in z_in.items():
            zone_mults[str(k)] = _parse_strict_fraction_val(
                v, DEFAULT_ZONE_MULTIPLIERS.get(str(k), Fraction(1, 1)), f"property_acquisition.zone_multipliers.{k}"
            )
    sh_in = raw.get("workshop_shell_multipliers_by_tier")
    shell_mults = dict(DEFAULT_WORKSHOP_SHELL_MULTIPLIERS_BY_TIER)
    if isinstance(sh_in, Mapping):
        for k, v in sh_in.items():
            tk = int(str(k))
            shell_mults[tk] = _parse_strict_fraction_val(
                v, DEFAULT_WORKSHOP_SHELL_MULTIPLIERS_BY_TIER.get(tk, Fraction("2.50")), f"property_acquisition.workshop_shell_multipliers_by_tier.{k}"
            )
    prot_raw = raw.get("protect_incumbent_governor_assets", DEFAULT_PROTECT_INCUMBENT_GOVERNOR_ASSETS)
    if not isinstance(prot_raw, bool):
        raise ValueError(f"property_acquisition.protect_incumbent_governor_assets must be bool, got {prot_raw!r}")
    return PropertyAcquisitionConfig(
        days_per_year=_parse_strict_int_val(raw.get("days_per_year"), DEFAULT_DAYS_PER_YEAR, "property_acquisition.days_per_year"),
        rolling_window_days=_parse_strict_int_val(raw.get("rolling_window_days"), DEFAULT_ROLLING_WINDOW_DAYS, "property_acquisition.rolling_window_days"),
        protection_cooldown_days=_parse_strict_int_val(raw.get("protection_cooldown_days"), DEFAULT_PROTECTION_COOLDOWN_DAYS, "property_acquisition.protection_cooldown_days"),
        zone_multipliers=zone_mults,
        workshop_shell_multipliers_by_tier=shell_mults,
        workshop_ebitda_years_multiple=_parse_strict_fraction_val(
            raw.get("workshop_ebitda_years_multiple"), DEFAULT_WORKSHOP_EBITDA_YEARS_MULTIPLE, "property_acquisition.workshop_ebitda_years_multiple"
        ),
        housing_noi_years_multiple=_parse_strict_fraction_val(
            raw.get("housing_noi_years_multiple"), DEFAULT_HOUSING_NOI_YEARS_MULTIPLE, "property_acquisition.housing_noi_years_multiple"
        ),
        public_control_premium=_parse_strict_fraction_val(
            raw.get("public_control_premium"), DEFAULT_PUBLIC_CONTROL_PREMIUM, "property_acquisition.public_control_premium"
        ),
        hostile_rival_control_premium=_parse_strict_fraction_val(
            raw.get("hostile_rival_control_premium"), DEFAULT_HOSTILE_RIVAL_CONTROL_PREMIUM, "property_acquisition.hostile_rival_control_premium"
        ),
        protect_incumbent_governor_assets=prot_raw,
        default_workshop_zone_ring=str(raw.get("default_workshop_zone_ring", DEFAULT_WORKSHOP_ZONE_RING)),
    )


@dataclass(frozen=True, slots=True)
class PropertyAcquisitionQuote:
    """產權收購雙軌報價單與資格檢核結果（金額一律 raw 整數）。"""

    property_kind: str  # "workshop" | "housing"
    city_id: str
    target_id: str
    buyer_account: AccountId
    seller_account: AccountId | None
    payee_account: AccountId | None
    money_scale: int
    nav_value_raw: int
    earnings_value_raw: int
    annualized_profit_raw: int
    recorded_days: int
    valuation_basis: str  # "nav_floor" | "earnings_multiple"
    control_premium_applied: Fraction
    final_price_raw: int
    can_acquire: bool
    reject_reason: str = ""
    cooldown_remaining_days: int = 0
    zone_ring: str = ""

    @property
    def final_price_money(self) -> Money:
        return Money._from_trusted_raw(self.final_price_raw, self.money_scale)  # noqa: SLF001


@dataclass(frozen=True, slots=True)
class PropertyAcquisitionResult:
    """原子產權交割結果。"""

    ok: bool
    error: str
    quote: PropertyAcquisitionQuote
    payee_account: AccountId | None = None
    final_price_raw: int = 0
    memo: str = ""


def _resolve_payee_account(
    city: SingleCitySimulation,
    seller_account: AccountId,
) -> AccountId:
    """公產（CITY / CITY_LORD / CITY_TREASURY）收購價款匯入市政公庫；宿敵 TRADER 全額匯入本人帳戶。"""
    if seller_account.account_type in _PUBLIC_SELLER_TYPES:
        return city.municipal_treasury_account
    return seller_account


def _default_buyer_warehouse_id(
    city_id: str, buyer_account: AccountId
) -> WarehouseId | None:
    if buyer_account.account_type is AccountType.PLAYER:
        return WarehouseId(WarehouseOwnerType.PLAYER, city_id, buyer_account.entity_id)
    if buyer_account.account_type is AccountType.TRADER:
        return WarehouseId(WarehouseOwnerType.TRADER, city_id, buyer_account.entity_id)
    return None


def _buyer_has_warehouse(
    city: SingleCitySimulation,
    buyer_account: AccountId,
    buyer_warehouse_id: WarehouseId | None = None,
) -> WarehouseId | None:
    wh_id = (
        buyer_warehouse_id
        if buyer_warehouse_id is not None
        else _default_buyer_warehouse_id(city.city_id, buyer_account)
    )
    if wh_id is None:
        return None
    if wh_id.city_id != city.city_id:
        return None
    if buyer_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
        return None
    if (
        wh_id.owner_type.value != buyer_account.account_type.value
        or wh_id.owner_id != buyer_account.entity_id
    ):
        return None
    if wh_id not in city._all_warehouses_map():  # noqa: SLF001
        return None
    return wh_id


def _compute_cooldown_remaining(
    *,
    current_day: int,
    completed_day: int,
    last_acquired_day: int | None,
    cooldown_days: int,
) -> int:
    new_build_rem = (
        cooldown_days - (current_day - completed_day)
        if completed_day > 0
        else 0
    )
    acq_rem = (
        cooldown_days - (current_day - last_acquired_day)
        if last_acquired_day is not None
        else 0
    )
    rem = new_build_rem if new_build_rem > acq_rem else acq_rem
    return rem if rem > 0 else 0


def _compute_effective_materials_value_raw_frac(
    *,
    city: SingleCitySimulation,
    materials: Mapping[str, Quantity],
    base_prices: Mapping[str, Fraction],
    money_scale: int,
) -> Fraction:
    """分別以世界基準價與該城當下即時市價計算建材價值，取兩者較高者（raw 單位精確 Fraction）。"""
    base_total = Fraction(0)
    live_total = Fraction(0)
    mkt = city.market
    for gid, qty in materials.items():
        if qty.raw <= 0:
            continue
        q_frac = Fraction(qty.raw, qty.scale)
        base_px = base_prices[gid]
        live_px = mkt.current_price(gid)
        base_total += q_frac * base_px
        live_total += q_frac * live_px
    eff_val = base_total if base_total >= live_total else live_total
    return eff_val * money_scale


def _estimate_workshop_pro_forma_daily_ebitda_raw(
    *,
    city: SingleCitySimulation,
    ws: WorkshopState,
) -> int:
    """開局第 0 日尚無滾動歷史時，按當下在職勞力與即時市價精算 1 日備考（pro-forma）EBITDA。"""
    cfg = city.config
    m_scale = cfg.money_scale
    q_scale = cfg.qty_scale

    # 地租（若啟用且非市政公庫自有）
    ws_lr_raw = 0
    if cfg.land_rent_enabled and ws.owner_account != city.municipal_treasury_account:
        lr_mult = (
            city._polity_governance.land_rent_multiplier(city.city_id, ws.owner_account)  # noqa: SLF001
            if city._polity_governance is not None and city._polity_governance.enabled  # noqa: SLF001
            else Fraction(1, 1)
        )
        ws_lr_raw = Money.from_fraction(
            cfg.workshop_land_rent_by_tier.get(ws.tier, Fraction(0)) * lr_mult,
            m_scale,
            rounding=MoneyRounding.CITY_RECEIVES,
        ).raw

    if ws.is_mothballed or ws.active_workers <= 0 or ws.max_workers <= 0:
        return -ws_lr_raw

    ratio = Fraction(ws.active_workers, ws.max_workers)
    out_scaled = Fraction(ws.full_output_qty.raw, 1) * ratio
    act_out_raw = out_scaled.numerator // out_scaled.denominator
    mkt = city.market
    if act_out_raw > 0:
        px_out = mkt.current_price(ws.output_good_id)
        out_val_raw = (act_out_raw * px_out.numerator * m_scale) // (
            px_out.denominator * q_scale
        )
    else:
        out_val_raw = 0

    in_val_raw = 0
    for inp_gid, inp_qty in ws.full_input_demands:
        if inp_qty.raw <= 0:
            continue
        in_scaled = Fraction(inp_qty.raw, 1) * ratio
        iq_raw = in_scaled.numerator // in_scaled.denominator
        if iq_raw <= 0:
            continue
        px_in = mkt.current_price(inp_gid)
        den_in = px_in.denominator * q_scale
        in_val_raw += (iq_raw * px_in.numerator * m_scale + den_in - 1) // den_in

    wage_raw = Money.from_fraction(
        Fraction(ws.active_workers, 1) * cfg.wages_by_class[ws.worker_class],
        m_scale,
        rounding=MoneyRounding.CITY_PAYS,
    ).raw
    return out_val_raw - in_val_raw - wage_raw - ws_lr_raw


def _check_common_eligibility(
    *,
    city: SingleCitySimulation,
    config: PropertyAcquisitionConfig,
    buyer_account: AccountId,
    seller_account: AccountId,
    completed_day: int,
    last_acquired_day: int | None,
    current_day: int,
    governor_account: AccountId | None,
    buyer_warehouse_id: WarehouseId | None,
    final_price_raw: int,
) -> tuple[bool, str, int]:
    """回傳 (can_acquire, reject_reason, cooldown_remaining_days)。"""
    cd_rem = _compute_cooldown_remaining(
        current_day=current_day,
        completed_day=completed_day,
        last_acquired_day=last_acquired_day,
        cooldown_days=config.protection_cooldown_days,
    )
    if buyer_account.account_type not in (AccountType.PLAYER, AccountType.TRADER):
        return (False, REJECT_INVALID_BUYER, cd_rem)
    if seller_account.account_type is AccountType.PLAYER:
        return (False, REJECT_TARGET_OWNED_BY_PLAYER, cd_rem)
    if buyer_account == seller_account:
        return (False, REJECT_SELF_ACQUISITION, cd_rem)
    eff_gov = city.governor_account if governor_account is None else governor_account
    if (
        config.protect_incumbent_governor_assets
        and eff_gov is not None
        and seller_account == eff_gov
    ):
        return (False, REJECT_GOVERNOR_ASSET_PROTECTED, cd_rem)
    if cd_rem > 0:
        return (False, REJECT_PROTECTION_COOLDOWN, cd_rem)
    if _buyer_has_warehouse(city, buyer_account, buyer_warehouse_id) is None:
        return (False, REJECT_BUYER_WAREHOUSE_MISSING, cd_rem)
    if city.ledger.balance_of(buyer_account).raw < final_price_raw:
        return (False, REJECT_INSUFFICIENT_FUNDS, cd_rem)
    return (True, "", 0)


def _find_workshop(
    city: SingleCitySimulation, workshop_id: str
) -> WorkshopState | None:
    for ws in city.workshops:
        if ws.workshop_id == workshop_id:
            return ws
    return None


def _find_housing(
    city: SingleCitySimulation, building_id: str
) -> HousingBuildingSpec | None:
    for hb in city.housing_buildings:
        if hb.building_id == building_id:
            return hb
    return None


def _empty_not_found_quote(
    property_kind: str,
    city: SingleCitySimulation,
    target_id: str,
    buyer_account: AccountId,
) -> PropertyAcquisitionQuote:
    return PropertyAcquisitionQuote(
        property_kind=property_kind,
        city_id=city.city_id,
        target_id=target_id,
        buyer_account=buyer_account,
        seller_account=None,
        payee_account=None,
        money_scale=city.config.money_scale,
        nav_value_raw=0,
        earnings_value_raw=0,
        annualized_profit_raw=0,
        recorded_days=0,
        valuation_basis=VALUATION_BASIS_NAV_FLOOR,
        control_premium_applied=Fraction(1, 1),
        final_price_raw=0,
        can_acquire=False,
        reject_reason=REJECT_TARGET_NOT_FOUND,
        cooldown_remaining_days=0,
        zone_ring="",
    )


def _player_owned_rejected_quote(
    property_kind: str,
    city: SingleCitySimulation,
    target_id: str,
    buyer_account: AccountId,
    seller_account: AccountId,
    completed_day: int,
    last_acquired_day: int | None,
    current_day: int,
    cooldown_days: int,
) -> PropertyAcquisitionQuote:
    cd_rem = _compute_cooldown_remaining(
        current_day=current_day,
        completed_day=completed_day,
        last_acquired_day=last_acquired_day,
        cooldown_days=cooldown_days,
    )
    return PropertyAcquisitionQuote(
        property_kind=property_kind,
        city_id=city.city_id,
        target_id=target_id,
        buyer_account=buyer_account,
        seller_account=seller_account,
        payee_account=seller_account,
        money_scale=city.config.money_scale,
        nav_value_raw=0,
        earnings_value_raw=0,
        annualized_profit_raw=0,
        recorded_days=0,
        valuation_basis=VALUATION_BASIS_NAV_FLOOR,
        control_premium_applied=Fraction(1, 1),
        final_price_raw=0,
        can_acquire=False,
        reject_reason=REJECT_TARGET_OWNED_BY_PLAYER,
        cooldown_remaining_days=cd_rem,
        zone_ring="",
    )


def quote_workshop_acquisition(
    *,
    city: SingleCitySimulation,
    workshop_id: str,
    buyer_account: AccountId,
    materials: Mapping[str, Quantity],
    base_prices: Mapping[str, Fraction],
    cash_cost_ratio: Fraction,
    config: PropertyAcquisitionConfig | None = None,
    zone_ring: str | None = None,
    current_day: int | None = None,
    governor_account: AccountId | None = None,
    buyer_warehouse_id: WarehouseId | None = None,
) -> PropertyAcquisitionQuote:
    """工坊雙軌 M&A 報價：max(NAV 重置地價底線, 1.0x 滾動年化 EBITDA) × 控制權溢價。"""
    cfg = PropertyAcquisitionConfig() if config is None else config
    ws = _find_workshop(city, workshop_id)
    if ws is None:
        return _empty_not_found_quote("workshop", city, workshop_id, buyer_account)

    eff_day = city.current_round if current_day is None else current_day
    # 永久硬紅線：任何買方（含 AI/TRADER）皆嚴禁對玩家工坊進行估值、出價或併購
    if ws.owner_account.account_type is AccountType.PLAYER:
        return _player_owned_rejected_quote(
            "workshop",
            city,
            workshop_id,
            buyer_account,
            ws.owner_account,
            ws.completed_day,
            ws.last_acquired_day,
            eff_day,
            cfg.protection_cooldown_days,
        )
    m_scale = city.config.money_scale
    eff_zone = cfg.default_workshop_zone_ring if zone_ring is None else zone_ring
    zone_mult = cfg.zone_multipliers.get(
        eff_zone, cfg.zone_multipliers.get(cfg.default_workshop_zone_ring, Fraction(1, 1))
    )
    shell_mult = cfg.workshop_shell_multipliers_by_tier.get(ws.tier, Fraction("2.50"))

    # 方法 A: NAV 重置地價底線
    eff_mat_raw_frac = _compute_effective_materials_value_raw_frac(
        city=city,
        materials=materials,
        base_prices=base_prices,
        money_scale=m_scale,
    )
    replacement_cost_raw_frac = eff_mat_raw_frac * (Fraction(1, 1) + cash_cost_ratio)
    nav_raw_frac = replacement_cost_raw_frac * shell_mult * zone_mult

    # 方法 B: 滾動年化 EBITDA（開局第 0 日採備考 1 日 EBITDA）
    recorded_days, sum_profit_raw = city.get_workshop_rolling_ebitda(workshop_id)
    if recorded_days > 0:
        annualized_raw_frac = Fraction(sum_profit_raw * cfg.days_per_year, recorded_days)
    else:
        pf_daily_raw = _estimate_workshop_pro_forma_daily_ebitda_raw(city=city, ws=ws)
        annualized_raw_frac = Fraction(pf_daily_raw * cfg.days_per_year, 1)

    if annualized_raw_frac <= 0:
        earnings_raw_frac = Fraction(0)
    else:
        earnings_raw_frac = annualized_raw_frac * cfg.workshop_ebitda_years_multiple

    if earnings_raw_frac > nav_raw_frac:
        basis = VALUATION_BASIS_EARNINGS_MULTIPLE
        base_val_raw_frac = earnings_raw_frac
    else:
        basis = VALUATION_BASIS_NAV_FLOOR
        base_val_raw_frac = nav_raw_frac

    seller_acct = ws.owner_account
    payee_acct = _resolve_payee_account(city, seller_acct)
    premium = (
        cfg.hostile_rival_control_premium
        if seller_acct.account_type is AccountType.TRADER
        else cfg.public_control_premium
    )
    final_price_raw = _frac_to_raw_ceil(base_val_raw_frac * premium)

    can_acq, reject_reason, cd_rem = _check_common_eligibility(
        city=city,
        config=cfg,
        buyer_account=buyer_account,
        seller_account=seller_acct,
        completed_day=ws.completed_day,
        last_acquired_day=ws.last_acquired_day,
        current_day=eff_day,
        governor_account=governor_account,
        buyer_warehouse_id=buyer_warehouse_id,
        final_price_raw=final_price_raw,
    )

    return PropertyAcquisitionQuote(
        property_kind="workshop",
        city_id=city.city_id,
        target_id=workshop_id,
        buyer_account=buyer_account,
        seller_account=seller_acct,
        payee_account=payee_acct,
        money_scale=m_scale,
        nav_value_raw=_frac_to_raw_ceil(nav_raw_frac),
        earnings_value_raw=_frac_to_raw_ceil(earnings_raw_frac),
        annualized_profit_raw=_frac_to_raw_floor(annualized_raw_frac),
        recorded_days=recorded_days,
        valuation_basis=basis,
        control_premium_applied=premium,
        final_price_raw=final_price_raw,
        can_acquire=can_acq,
        reject_reason=reject_reason,
        cooldown_remaining_days=cd_rem,
        zone_ring=eff_zone,
    )


def quote_housing_acquisition(
    *,
    city: SingleCitySimulation,
    building_id: str,
    buyer_account: AccountId,
    materials: Mapping[str, Quantity],
    base_prices: Mapping[str, Fraction],
    cash_cost_ratio: Fraction,
    config: PropertyAcquisitionConfig | None = None,
    current_day: int | None = None,
    governor_account: AccountId | None = None,
    buyer_warehouse_id: WarehouseId | None = None,
) -> PropertyAcquisitionQuote:
    """民宅雙軌 M&A 報價：max(NAV 重置地價底線, 3.0x 滾動年化 NOI) × 控制權溢價。"""
    cfg = PropertyAcquisitionConfig() if config is None else config
    hb = _find_housing(city, building_id)
    if hb is None:
        return _empty_not_found_quote("housing", city, building_id, buyer_account)

    eff_day = city.current_round if current_day is None else current_day
    # 永久硬紅線：任何買方（含 AI/TRADER）皆嚴禁對玩家民宅進行估值、出價或併購
    if hb.owner_account.account_type is AccountType.PLAYER:
        return _player_owned_rejected_quote(
            "housing",
            city,
            building_id,
            buyer_account,
            hb.owner_account,
            hb.completed_day,
            hb.last_acquired_day,
            eff_day,
            cfg.protection_cooldown_days,
        )
    m_scale = city.config.money_scale
    eff_zone = _resolve_housing_zone_ring(hb, city.config.housing_zone_scores)
    zone_mult = cfg.zone_multipliers.get(
        eff_zone, cfg.zone_multipliers.get(cfg.default_workshop_zone_ring, Fraction(1, 1))
    )

    # 方法 A: NAV 重置地價底線
    eff_mat_raw_frac = _compute_effective_materials_value_raw_frac(
        city=city,
        materials=materials,
        base_prices=base_prices,
        money_scale=m_scale,
    )
    replacement_cost_raw_frac = eff_mat_raw_frac * (Fraction(1, 1) + cash_cost_ratio)
    nav_raw_frac = replacement_cost_raw_frac * zone_mult

    # 方法 B: 滾動年化 NOI（開局第 0 日採當下分攤 NOI）
    recorded_days, sum_profit_raw = city.get_housing_rolling_noi(building_id)
    if recorded_days > 0:
        annualized_raw_frac = Fraction(sum_profit_raw * cfg.days_per_year, recorded_days)
    else:
        noi_map = city.compute_housing_daily_noi_by_building()
        annualized_raw_frac = Fraction(noi_map.get(building_id, 0) * cfg.days_per_year, 1)

    if annualized_raw_frac <= 0:
        earnings_raw_frac = Fraction(0)
    else:
        earnings_raw_frac = annualized_raw_frac * cfg.housing_noi_years_multiple

    if earnings_raw_frac > nav_raw_frac:
        basis = VALUATION_BASIS_EARNINGS_MULTIPLE
        base_val_raw_frac = earnings_raw_frac
    else:
        basis = VALUATION_BASIS_NAV_FLOOR
        base_val_raw_frac = nav_raw_frac

    seller_acct = hb.owner_account
    payee_acct = _resolve_payee_account(city, seller_acct)
    premium = (
        cfg.hostile_rival_control_premium
        if seller_acct.account_type is AccountType.TRADER
        else cfg.public_control_premium
    )
    final_price_raw = _frac_to_raw_ceil(base_val_raw_frac * premium)

    can_acq, reject_reason, cd_rem = _check_common_eligibility(
        city=city,
        config=cfg,
        buyer_account=buyer_account,
        seller_account=seller_acct,
        completed_day=hb.completed_day,
        last_acquired_day=hb.last_acquired_day,
        current_day=eff_day,
        governor_account=governor_account,
        buyer_warehouse_id=buyer_warehouse_id,
        final_price_raw=final_price_raw,
    )

    return PropertyAcquisitionQuote(
        property_kind="housing",
        city_id=city.city_id,
        target_id=building_id,
        buyer_account=buyer_account,
        seller_account=seller_acct,
        payee_account=payee_acct,
        money_scale=m_scale,
        nav_value_raw=_frac_to_raw_ceil(nav_raw_frac),
        earnings_value_raw=_frac_to_raw_ceil(earnings_raw_frac),
        annualized_profit_raw=_frac_to_raw_floor(annualized_raw_frac),
        recorded_days=recorded_days,
        valuation_basis=basis,
        control_premium_applied=premium,
        final_price_raw=final_price_raw,
        can_acquire=can_acq,
        reject_reason=reject_reason,
        cooldown_remaining_days=cd_rem,
        zone_ring=eff_zone,
    )


def execute_workshop_acquisition(
    *,
    city: SingleCitySimulation,
    workshop_id: str,
    buyer_account: AccountId,
    materials: Mapping[str, Quantity],
    base_prices: Mapping[str, Fraction],
    cash_cost_ratio: Fraction,
    config: PropertyAcquisitionConfig | None = None,
    accounting_engine: AccountingEngine | None = None,
    zone_ring: str | None = None,
    current_day: int | None = None,
    governor_account: AccountId | None = None,
    buyer_warehouse_id: WarehouseId | None = None,
) -> PropertyAcquisitionResult:
    """原子執行工坊產權收購：先檢核、再扣款成功、同步記帳、最後原址過戶切換私倉。"""
    eff_day = city.current_round if current_day is None else current_day
    quote = quote_workshop_acquisition(
        city=city,
        workshop_id=workshop_id,
        buyer_account=buyer_account,
        materials=materials,
        base_prices=base_prices,
        cash_cost_ratio=cash_cost_ratio,
        config=config,
        zone_ring=zone_ring,
        current_day=eff_day,
        governor_account=governor_account,
        buyer_warehouse_id=buyer_warehouse_id,
    )
    if not quote.can_acquire:
        return PropertyAcquisitionResult(ok=False, error=quote.reject_reason, quote=quote)

    resolved_wh = _buyer_has_warehouse(city, buyer_account, buyer_warehouse_id)
    if resolved_wh is None:
        return PropertyAcquisitionResult(
            ok=False, error=REJECT_BUYER_WAREHOUSE_MISSING, quote=quote
        )

    assert quote.payee_account is not None
    memo = f"property_acquisition:workshop:{city.city_id}:{workshop_id}"
    try:
        city.ledger.transfer(
            eff_day,
            TransferSpec(
                category=MoneyFlowCategory.PROPERTY_ACQUISITION,
                from_account=buyer_account,
                to_account=quote.payee_account,
                amount=quote.final_price_money,
                nature=ExpenseNature.ACTIVE,
                memo=memo,
            ),
        )
    except InsufficientFundsError:
        return PropertyAcquisitionResult(
            ok=False, error=REJECT_INSUFFICIENT_FUNDS, quote=quote
        )
    except InvalidMoneyFlowError as exc:
        return PropertyAcquisitionResult(ok=False, error=str(exc), quote=quote)

    if accounting_engine is not None:
        accounting_engine.record_property_acquisition(
            buyer_account=buyer_account,
            seller_account=quote.payee_account,
            amount_raw=quote.final_price_raw,
        )

    city.transfer_workshop_ownership(
        workshop_id=workshop_id,
        new_owner_account=buyer_account,
        new_warehouse_id=resolved_wh,
        acquired_day=eff_day,
    )
    return PropertyAcquisitionResult(
        ok=True,
        error="",
        quote=quote,
        payee_account=quote.payee_account,
        final_price_raw=quote.final_price_raw,
        memo=memo,
    )


def execute_housing_acquisition(
    *,
    city: SingleCitySimulation,
    building_id: str,
    buyer_account: AccountId,
    materials: Mapping[str, Quantity],
    base_prices: Mapping[str, Fraction],
    cash_cost_ratio: Fraction,
    config: PropertyAcquisitionConfig | None = None,
    accounting_engine: AccountingEngine | None = None,
    current_day: int | None = None,
    governor_account: AccountId | None = None,
    buyer_warehouse_id: WarehouseId | None = None,
) -> PropertyAcquisitionResult:
    """原子執行民宅產權收購：先檢核、再扣款成功、同步記帳、最後原址過戶。"""
    eff_day = city.current_round if current_day is None else current_day
    quote = quote_housing_acquisition(
        city=city,
        building_id=building_id,
        buyer_account=buyer_account,
        materials=materials,
        base_prices=base_prices,
        cash_cost_ratio=cash_cost_ratio,
        config=config,
        current_day=eff_day,
        governor_account=governor_account,
        buyer_warehouse_id=buyer_warehouse_id,
    )
    if not quote.can_acquire:
        return PropertyAcquisitionResult(ok=False, error=quote.reject_reason, quote=quote)

    assert quote.payee_account is not None
    memo = f"property_acquisition:housing:{city.city_id}:{building_id}"
    try:
        city.ledger.transfer(
            eff_day,
            TransferSpec(
                category=MoneyFlowCategory.PROPERTY_ACQUISITION,
                from_account=buyer_account,
                to_account=quote.payee_account,
                amount=quote.final_price_money,
                nature=ExpenseNature.ACTIVE,
                memo=memo,
            ),
        )
    except InsufficientFundsError:
        return PropertyAcquisitionResult(
            ok=False, error=REJECT_INSUFFICIENT_FUNDS, quote=quote
        )
    except InvalidMoneyFlowError as exc:
        return PropertyAcquisitionResult(ok=False, error=str(exc), quote=quote)

    if accounting_engine is not None:
        accounting_engine.record_property_acquisition(
            buyer_account=buyer_account,
            seller_account=quote.payee_account,
            amount_raw=quote.final_price_raw,
        )

    city.transfer_housing_ownership(
        building_id=building_id,
        new_owner_account=buyer_account,
        acquired_day=eff_day,
    )
    return PropertyAcquisitionResult(
        ok=True,
        error="",
        quote=quote,
        payee_account=quote.payee_account,
        final_price_raw=quote.final_price_raw,
        memo=memo,
    )
