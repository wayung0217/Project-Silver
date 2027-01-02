"""G31A 商棧掌櫃自動購銷與船塢自動交料引擎（純 int / Fraction 零浮點）。

職責：
1. 集中管理玩家各城各貨之商棧掌櫃規則（自動買入、自動賣出、全局庫銀底線）。
2. 依自家在職工坊按當前調產檔位滿編需求、本地 GATHERING_MATERIALS 建案／造船尚缺量、
   當下公開市價、商棧帳面均價與實質貿易稅率，以純 Fraction 計算自動建議上限價／下限價與目標庫存。
3. 日終依確定性順序執行：
   - 步驟 A：船塢自動交料（原子會計結算，嚴禁無償扣料；收齊即推進船台）。
   - 步驟 B：自動買入（二分搜尋求同時滿足單價上限與庫銀底線之最大整數件數）。
   - 步驟 C：自動賣出（二分搜尋求同時滿足單價下限與扣稅淨收入 > 0 之最大整數件數）。
4. 提供無損純整數／字串／布林之存讀檔序列化（to_save_dict / restore_save_dict）。
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from fractions import Fraction
from typing import TYPE_CHECKING, Any

from silver_sim.buy_orders import BuyOrderPurpose
from silver_sim.construction import ConstructionKind, ConstructionStatus
from silver_sim.fixed_point import Money, MoneyRounding, Quantity
from silver_sim.ledger import (
    AccountId,
    AccountType,
    ExpenseNature,
    InsufficientFundsError,
    MoneyFlowCategory,
    TransferSpec,
)
from silver_sim.shipbuilding import ShipbuildingStatus
from silver_sim.warehouse import Warehouse, WarehouseId, WarehouseOwnerType

if TYPE_CHECKING:
    from silver_sim.world import MultiCityWorld


# ---------------------------------------------------------------- 預設常數（來源：data/economy_rules.json "warehouse_keeper"，零浮點）
DEFAULT_ENABLED: bool = True  # 是否啟用商棧掌櫃引擎（規格已定）
DEFAULT_CASH_RESERVE_FLOOR: Fraction = Fraction("5000")  # 全局庫銀安全底線（單位：元；規格已定）
DEFAULT_AUTO_INPUT_BUFFER_DAYS: int = 2  # 自家工坊原料自動備貨天數（單位：日；規格已定）
DEFAULT_INCLUDE_LOCAL_BUILD_SHORTFALL_IN_AUTO_QTY: bool = True  # 自動目標量是否納入本地建案／造船尚缺量（規格已定）
DEFAULT_AUTO_BUY_WORKSHOP_MAX_BASE_RATIO: Fraction = Fraction("1.35")  # 原料自動買價封頂佔基準價倍率（無因次；規格已定）
DEFAULT_AUTO_BUY_CONSTRUCTION_MAX_BASE_RATIO: Fraction = Fraction("1.60")  # 建材自動買價佔基準價倍率（對齊造船追價上限 1.60；無因次；規格已定）
DEFAULT_AUTO_BUY_STOCKPILE_MAX_BASE_RATIO: Fraction = Fraction("0.85")  # 囤貨自動買價佔基準價倍率（無因次；規格已定）
DEFAULT_AUTO_SELL_CONSIGNMENT_MIN_MARGIN_RATIO: Fraction = Fraction("0.05")  # 外港寄售自動賣價最低毛利加價率（無因次；規格已定）
DEFAULT_AUTO_ENABLE_ON_PLAYER_WORKSHOP_START: bool = True  # 玩家取得／開辦工坊時自動啟用對應規則（規格已定）
DEFAULT_AUTO_SUPPLY_LOCAL_SHIPBUILDING_FROM_WAREHOUSE: bool = True  # 商棧自動交料本地造船單開關（規格已定）
DEFAULT_MAX_STOCK_CAP: int = 200  # 商棧自動補貨單品庫存硬上限預設值（單位：件，0=不限；來源：data/economy_rules.json，規格已定）
DEFAULT_AUTO_SELL_GLUT_LIQUIDATION_ENABLED: bool = True  # 超量積壓消化開關（規格已定）
DEFAULT_AUTO_SELL_GLUT_CAP_MULTIPLIER: int = 2  # 超量積壓門檻倍率（規格已定）
DEFAULT_AUTO_SELL_GLUT_MIN_BASE_RATIO: Fraction = Fraction("0.60")  # 超量積壓最低賣價基準比率（無因次；規格已定）

DEFAULT_MONEY_SCALE: int = 100  # 貨幣定點精度分母（最小單位 / 元；規格已定）
DEFAULT_QTY_SCALE: int = 1000  # 貨物數量定點精度分母（最小單位 / 件；規格已定）
DEFAULT_PLAYER_ID: str = "player"  # 預設玩家帳戶實體 ID（對齊 BrokerMacroStatsEngine；規格已定）
SAVE_VERSION: int = 1  # 存檔格式版本（純程式邏輯常數）

MODE_AUTO: str = "auto"
MODE_CUSTOM: str = "custom"
_VALID_MODES: frozenset[str] = frozenset({MODE_AUTO, MODE_CUSTOM})

_RULE_BOOL_FIELDS: frozenset[str] = frozenset(
    {"buy_enabled", "sell_enabled", "user_touched", "stock_cap_notified"}
)
_RULE_MODE_FIELDS: frozenset[str] = frozenset(
    {"buy_qty_mode", "buy_price_mode", "sell_keep_mode", "sell_price_mode"}
)
_RULE_INT_FIELDS: frozenset[str] = frozenset(
    {
        "buy_custom_target_raw",
        "buy_custom_max_price_raw",
        "sell_custom_keep_raw",
        "sell_custom_min_price_raw",
        "max_stock_cap",
    }
)
_ALL_RULE_FIELDS: frozenset[str] = _RULE_BOOL_FIELDS | _RULE_MODE_FIELDS | _RULE_INT_FIELDS


def _parse_bool(val: Any, key: str) -> bool:
    if not isinstance(val, bool):
        raise ValueError(f"warehouse_keeper.{key} 須為布林值，收到 {type(val).__name__}")
    return val


def _parse_int(val: Any, key: str, *, min_value: int = 0) -> int:
    if isinstance(val, bool) or not isinstance(val, int):
        raise ValueError(f"warehouse_keeper.{key} 須為整數（禁止布林與浮點），收到 {val!r}")
    if val < min_value:
        raise ValueError(f"warehouse_keeper.{key} 須 >= {min_value}，收到 {val}")
    return val


def _parse_fraction(val: Any, key: str, *, min_value: Fraction | None = None) -> Fraction:
    if isinstance(val, bool):
        raise ValueError(f"warehouse_keeper.{key} 禁止布林值")
    if isinstance(val, float):
        raise ValueError(f"warehouse_keeper.{key} 禁止浮點數，請使用整數或十進位字串")
    if isinstance(val, Fraction):
        out = val
    elif isinstance(val, int):
        out = Fraction(val, 1)
    elif isinstance(val, str):
        text = val.strip()
        if not text:
            raise ValueError(f"warehouse_keeper.{key} 字串不可為空")
        out = Fraction(text)
    else:
        raise ValueError(f"warehouse_keeper.{key} 型別不支援: {type(val).__name__}")
    if min_value is not None and out < min_value:
        raise ValueError(f"warehouse_keeper.{key} 須 >= {min_value}，收到 {out}")
    return out


def _ceil_div_int(num: int, den: int) -> int:
    """精確正分母整數向上取整。"""
    if den <= 0:
        raise ValueError(f"Denominator must be > 0, got {den}")
    if num >= 0:
        return (num + den - 1) // den
    return -((-num) // den)


def _ceil_price_raw(price: Fraction, money_scale: int) -> int:
    return _ceil_div_int(price.numerator * money_scale, price.denominator)


def _ceil_price_fraction(price: Fraction, money_scale: int) -> Fraction:
    return Fraction(_ceil_price_raw(price, money_scale), money_scale)


def _floor_frac_to_raw(value: Fraction, scale: int) -> int:
    return (value.numerator * scale) // value.denominator


def _validate_mode(value: Any, field_name: str) -> str:
    if not isinstance(value, str) or value not in _VALID_MODES:
        raise ValueError(f"{field_name} 須為 'auto' 或 'custom'，收到 {value!r}")
    return value


def _validate_non_negative_int(value: Any, field_name: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError(f"{field_name} 須為非負整數（禁止布林與浮點），收到 {value!r}")
    if value < 0:
        raise ValueError(f"{field_name} 不可為負數，收到 {value}")
    return value


@dataclass(frozen=True, slots=True)
class WarehouseKeeperConfig:
    """商棧掌櫃參數設定（純 int / Fraction / bool，零浮點）。"""

    enabled: bool = DEFAULT_ENABLED
    default_cash_reserve_floor: Fraction = DEFAULT_CASH_RESERVE_FLOOR
    auto_input_buffer_days: int = DEFAULT_AUTO_INPUT_BUFFER_DAYS
    include_local_build_shortfall_in_auto_qty: bool = (
        DEFAULT_INCLUDE_LOCAL_BUILD_SHORTFALL_IN_AUTO_QTY
    )
    auto_buy_workshop_max_base_ratio: Fraction = DEFAULT_AUTO_BUY_WORKSHOP_MAX_BASE_RATIO
    auto_buy_construction_max_base_ratio: Fraction = (
        DEFAULT_AUTO_BUY_CONSTRUCTION_MAX_BASE_RATIO
    )
    auto_buy_stockpile_max_base_ratio: Fraction = (
        DEFAULT_AUTO_BUY_STOCKPILE_MAX_BASE_RATIO
    )
    auto_sell_consignment_min_margin_ratio: Fraction = (
        DEFAULT_AUTO_SELL_CONSIGNMENT_MIN_MARGIN_RATIO
    )
    auto_enable_on_player_workshop_start: bool = (
        DEFAULT_AUTO_ENABLE_ON_PLAYER_WORKSHOP_START
    )
    auto_supply_local_shipbuilding_from_warehouse: bool = (
        DEFAULT_AUTO_SUPPLY_LOCAL_SHIPBUILDING_FROM_WAREHOUSE
    )
    default_max_stock_cap: int = DEFAULT_MAX_STOCK_CAP
    auto_sell_glut_liquidation_enabled: bool = DEFAULT_AUTO_SELL_GLUT_LIQUIDATION_ENABLED
    auto_sell_glut_cap_multiplier: int = DEFAULT_AUTO_SELL_GLUT_CAP_MULTIPLIER
    auto_sell_glut_min_base_ratio: Fraction = DEFAULT_AUTO_SELL_GLUT_MIN_BASE_RATIO

    def __post_init__(self) -> None:
        if isinstance(self.auto_input_buffer_days, bool) or self.auto_input_buffer_days < 0:
            raise ValueError(
                f"auto_input_buffer_days must be >= 0 int, got {self.auto_input_buffer_days!r}"
            )
        if isinstance(self.default_max_stock_cap, bool) or self.default_max_stock_cap < 0:
            raise ValueError(
                f"default_max_stock_cap must be >= 0 int, got {self.default_max_stock_cap!r}"
            )
        if isinstance(self.auto_sell_glut_cap_multiplier, bool) or self.auto_sell_glut_cap_multiplier < 1:
            raise ValueError(
                f"auto_sell_glut_cap_multiplier must be >= 1 int, got {self.auto_sell_glut_cap_multiplier!r}"
            )
        if self.default_cash_reserve_floor < 0:
            raise ValueError("default_cash_reserve_floor must be >= 0")
        if self.auto_buy_workshop_max_base_ratio < 0:
            raise ValueError("auto_buy_workshop_max_base_ratio must be >= 0")
        if self.auto_buy_construction_max_base_ratio < 0:
            raise ValueError("auto_buy_construction_max_base_ratio must be >= 0")
        if self.auto_buy_stockpile_max_base_ratio < 0:
            raise ValueError("auto_buy_stockpile_max_base_ratio must be >= 0")
        if self.auto_sell_consignment_min_margin_ratio < 0:
            raise ValueError("auto_sell_consignment_min_margin_ratio must be >= 0")
        if self.auto_sell_glut_min_base_ratio < 0:
            raise ValueError("auto_sell_glut_min_base_ratio must be >= 0")


def parse_warehouse_keeper_config(
    raw: Mapping[str, Any] | None,
) -> WarehouseKeeperConfig:
    """從 economy_rules.json["warehouse_keeper"] 嚴格解析商棧掌櫃設定（禁浮點）。"""
    if raw is None:
        return WarehouseKeeperConfig()
    if not isinstance(raw, Mapping):
        raise ValueError("warehouse_keeper 須為 JSON 物件")

    zero = Fraction(0, 1)
    return WarehouseKeeperConfig(
        enabled=_parse_bool(raw["enabled"], "enabled")
        if "enabled" in raw
        else DEFAULT_ENABLED,
        default_cash_reserve_floor=_parse_fraction(
            raw["default_cash_reserve_floor"],
            "default_cash_reserve_floor",
            min_value=zero,
        )
        if "default_cash_reserve_floor" in raw
        else DEFAULT_CASH_RESERVE_FLOOR,
        auto_input_buffer_days=_parse_int(
            raw["auto_input_buffer_days"], "auto_input_buffer_days", min_value=0
        )
        if "auto_input_buffer_days" in raw
        else DEFAULT_AUTO_INPUT_BUFFER_DAYS,
        include_local_build_shortfall_in_auto_qty=_parse_bool(
            raw["include_local_build_shortfall_in_auto_qty"],
            "include_local_build_shortfall_in_auto_qty",
        )
        if "include_local_build_shortfall_in_auto_qty" in raw
        else DEFAULT_INCLUDE_LOCAL_BUILD_SHORTFALL_IN_AUTO_QTY,
        auto_buy_workshop_max_base_ratio=_parse_fraction(
            raw["auto_buy_workshop_max_base_ratio"],
            "auto_buy_workshop_max_base_ratio",
            min_value=zero,
        )
        if "auto_buy_workshop_max_base_ratio" in raw
        else DEFAULT_AUTO_BUY_WORKSHOP_MAX_BASE_RATIO,
        auto_buy_construction_max_base_ratio=_parse_fraction(
            raw["auto_buy_construction_max_base_ratio"],
            "auto_buy_construction_max_base_ratio",
            min_value=zero,
        )
        if "auto_buy_construction_max_base_ratio" in raw
        else DEFAULT_AUTO_BUY_CONSTRUCTION_MAX_BASE_RATIO,
        auto_buy_stockpile_max_base_ratio=_parse_fraction(
            raw["auto_buy_stockpile_max_base_ratio"],
            "auto_buy_stockpile_max_base_ratio",
            min_value=zero,
        )
        if "auto_buy_stockpile_max_base_ratio" in raw
        else DEFAULT_AUTO_BUY_STOCKPILE_MAX_BASE_RATIO,
        auto_sell_consignment_min_margin_ratio=_parse_fraction(
            raw["auto_sell_consignment_min_margin_ratio"],
            "auto_sell_consignment_min_margin_ratio",
            min_value=zero,
        )
        if "auto_sell_consignment_min_margin_ratio" in raw
        else DEFAULT_AUTO_SELL_CONSIGNMENT_MIN_MARGIN_RATIO,
        auto_enable_on_player_workshop_start=_parse_bool(
            raw["auto_enable_on_player_workshop_start"],
            "auto_enable_on_player_workshop_start",
        )
        if "auto_enable_on_player_workshop_start" in raw
        else DEFAULT_AUTO_ENABLE_ON_PLAYER_WORKSHOP_START,
        auto_supply_local_shipbuilding_from_warehouse=_parse_bool(
            raw["auto_supply_local_shipbuilding_from_warehouse"],
            "auto_supply_local_shipbuilding_from_warehouse",
        )
        if "auto_supply_local_shipbuilding_from_warehouse" in raw
        else DEFAULT_AUTO_SUPPLY_LOCAL_SHIPBUILDING_FROM_WAREHOUSE,
        default_max_stock_cap=_parse_int(
            raw["default_max_stock_cap"], "default_max_stock_cap", min_value=0
        )
        if "default_max_stock_cap" in raw
        else DEFAULT_MAX_STOCK_CAP,
        auto_sell_glut_liquidation_enabled=_parse_bool(
            raw["auto_sell_glut_liquidation_enabled"],
            "auto_sell_glut_liquidation_enabled",
        )
        if "auto_sell_glut_liquidation_enabled" in raw
        else DEFAULT_AUTO_SELL_GLUT_LIQUIDATION_ENABLED,
        auto_sell_glut_cap_multiplier=_parse_int(
            raw["auto_sell_glut_cap_multiplier"],
            "auto_sell_glut_cap_multiplier",
            min_value=1,
        )
        if "auto_sell_glut_cap_multiplier" in raw
        else DEFAULT_AUTO_SELL_GLUT_CAP_MULTIPLIER,
        auto_sell_glut_min_base_ratio=_parse_fraction(
            raw["auto_sell_glut_min_base_ratio"],
            "auto_sell_glut_min_base_ratio",
            min_value=zero,
        )
        if "auto_sell_glut_min_base_ratio" in raw
        else DEFAULT_AUTO_SELL_GLUT_MIN_BASE_RATIO,
    )


@dataclass(slots=True)
class KeeperGoodRule:
    """單一城市單一貨物之商棧掌櫃購銷規則。"""

    buy_enabled: bool = False
    buy_qty_mode: str = MODE_AUTO
    buy_custom_target_raw: int = 0
    buy_price_mode: str = MODE_AUTO
    buy_custom_max_price_raw: int = 0
    sell_enabled: bool = False
    sell_keep_mode: str = MODE_AUTO
    sell_custom_keep_raw: int = 0
    sell_price_mode: str = MODE_AUTO
    sell_custom_min_price_raw: int = 0
    user_touched: bool = False
    max_stock_cap: int = DEFAULT_MAX_STOCK_CAP
    stock_cap_notified: bool = False

    def __post_init__(self) -> None:
        _validate_mode(self.buy_qty_mode, "buy_qty_mode")
        _validate_mode(self.buy_price_mode, "buy_price_mode")
        _validate_mode(self.sell_keep_mode, "sell_keep_mode")
        _validate_mode(self.sell_price_mode, "sell_price_mode")
        _validate_non_negative_int(self.buy_custom_target_raw, "buy_custom_target_raw")
        _validate_non_negative_int(
            self.buy_custom_max_price_raw, "buy_custom_max_price_raw"
        )
        _validate_non_negative_int(self.sell_custom_keep_raw, "sell_custom_keep_raw")
        _validate_non_negative_int(
            self.sell_custom_min_price_raw, "sell_custom_min_price_raw"
        )
        _validate_non_negative_int(self.max_stock_cap, "max_stock_cap")

    def copy(self) -> KeeperGoodRule:
        return KeeperGoodRule(
            buy_enabled=self.buy_enabled,
            buy_qty_mode=self.buy_qty_mode,
            buy_custom_target_raw=self.buy_custom_target_raw,
            buy_price_mode=self.buy_price_mode,
            buy_custom_max_price_raw=self.buy_custom_max_price_raw,
            sell_enabled=self.sell_enabled,
            sell_keep_mode=self.sell_keep_mode,
            sell_custom_keep_raw=self.sell_custom_keep_raw,
            sell_price_mode=self.sell_price_mode,
            sell_custom_min_price_raw=self.sell_custom_min_price_raw,
            user_touched=self.user_touched,
            max_stock_cap=self.max_stock_cap,
            stock_cap_notified=self.stock_cap_notified,
        )

    def to_save_dict(self) -> dict[str, Any]:
        return {
            "buy_enabled": self.buy_enabled,
            "buy_qty_mode": self.buy_qty_mode,
            "buy_custom_target_raw": self.buy_custom_target_raw,
            "buy_price_mode": self.buy_price_mode,
            "buy_custom_max_price_raw": self.buy_custom_max_price_raw,
            "sell_enabled": self.sell_enabled,
            "sell_keep_mode": self.sell_keep_mode,
            "sell_custom_keep_raw": self.sell_custom_keep_raw,
            "sell_price_mode": self.sell_price_mode,
            "sell_custom_min_price_raw": self.sell_custom_min_price_raw,
            "user_touched": self.user_touched,
            "max_stock_cap": self.max_stock_cap,
            "stock_cap_notified": self.stock_cap_notified,
        }

    @classmethod
    def from_save_dict(cls, data: Mapping[str, Any]) -> KeeperGoodRule:
        return cls(
            buy_enabled=_parse_bool(data.get("buy_enabled", False), "buy_enabled"),
            buy_qty_mode=_validate_mode(
                data.get("buy_qty_mode", MODE_AUTO), "buy_qty_mode"
            ),
            buy_custom_target_raw=_validate_non_negative_int(
                data.get("buy_custom_target_raw", 0), "buy_custom_target_raw"
            ),
            buy_price_mode=_validate_mode(
                data.get("buy_price_mode", MODE_AUTO), "buy_price_mode"
            ),
            buy_custom_max_price_raw=_validate_non_negative_int(
                data.get("buy_custom_max_price_raw", 0), "buy_custom_max_price_raw"
            ),
            sell_enabled=_parse_bool(data.get("sell_enabled", False), "sell_enabled"),
            sell_keep_mode=_validate_mode(
                data.get("sell_keep_mode", MODE_AUTO), "sell_keep_mode"
            ),
            sell_custom_keep_raw=_validate_non_negative_int(
                data.get("sell_custom_keep_raw", 0), "sell_custom_keep_raw"
            ),
            sell_price_mode=_validate_mode(
                data.get("sell_price_mode", MODE_AUTO), "sell_price_mode"
            ),
            sell_custom_min_price_raw=_validate_non_negative_int(
                data.get("sell_custom_min_price_raw", 0), "sell_custom_min_price_raw"
            ),
            user_touched=_parse_bool(data.get("user_touched", False), "user_touched"),
            max_stock_cap=_validate_non_negative_int(
                data.get("max_stock_cap", DEFAULT_MAX_STOCK_CAP), "max_stock_cap"
            ),
            stock_cap_notified=_parse_bool(
                data.get("stock_cap_notified", False), "stock_cap_notified"
            ),
        )


def _workshop_daily_fixed_costs(
    sim: Any,
    owner_account: AccountId,
    worker_class: Any,
    effective_max_workers: int,
    tier: int,
) -> tuple[Fraction, Fraction]:
    """回傳單座工坊於當前調產檔位滿編之 (日工資, 日地租) 精確分數。"""
    wage_unit = sim.config.wages_by_class.get(worker_class, Fraction(0, 1))
    wage_cost = Fraction(effective_max_workers, 1) * wage_unit
    land_rent_cost = Fraction(0, 1)
    if getattr(sim.config, "land_rent_enabled", False):
        rent_base = sim.config.workshop_land_rent_by_tier.get(tier, Fraction(0, 1))
        rent_mult = sim._effective_workshop_land_rent_multiplier(owner_account)  # noqa: SLF001
        land_rent_cost = rent_base * rent_mult
    return wage_cost, land_rent_cost


def _is_active_player_workshop(ws: Any, player_acct: AccountId) -> bool:
    """玩家自家在職工坊判定：擁有人為玩家、未封存、在職人 > 0 且當前檔位上限 > 0。"""
    return (
        ws.owner_account == player_acct
        and not ws.is_mothballed
        and ws.active_workers > 0
        and ws.effective_max_workers > 0
    )


def _scaled_qty_raw(full_qty_raw: int, effective_max_workers: int, max_workers: int) -> int:
    if max_workers <= 0 or effective_max_workers <= 0 or full_qty_raw <= 0:
        return 0
    if effective_max_workers == max_workers:
        return full_qty_raw
    return (full_qty_raw * effective_max_workers) // max_workers


class WarehouseKeeper:
    """商棧掌櫃自動購銷與船塢自動交料控制器。"""

    def __init__(
        self,
        config: WarehouseKeeperConfig | None = None,
        *,
        money_scale: int = DEFAULT_MONEY_SCALE,
        player_id: str = DEFAULT_PLAYER_ID,
    ) -> None:
        if isinstance(money_scale, bool) or not isinstance(money_scale, int) or money_scale < 1:
            raise ValueError(f"money_scale must be >= 1 int, got {money_scale!r}")
        if not player_id:
            raise ValueError("player_id must be non-empty")
        self.config: WarehouseKeeperConfig = (
            config if config is not None else WarehouseKeeperConfig()
        )
        self._money_scale: int = money_scale
        self._player_id: str = player_id
        self.cash_reserve_floor_raw: int = _floor_frac_to_raw(
            self.config.default_cash_reserve_floor, money_scale
        )
        self.rules_by_city: dict[str, dict[str, KeeperGoodRule]] = {}
        self._pending_stock_cap_notifications: list[dict[str, Any]] = []

    @property
    def enabled(self) -> bool:
        return self.config.enabled

    @property
    def money_scale(self) -> int:
        return self._money_scale

    @property
    def player_id(self) -> str:
        return self._player_id

    @property
    def player_account(self) -> AccountId:
        return AccountId(AccountType.PLAYER, self._player_id)

    def get_rule(self, city_id: str, good_id: str) -> KeeperGoodRule:
        city_rules = self.rules_by_city.get(city_id)
        if city_rules is not None and good_id in city_rules:
            return city_rules[good_id]
        return KeeperGoodRule(max_stock_cap=self.config.default_max_stock_cap)

    def _ensure_rule(self, city_id: str, good_id: str) -> KeeperGoodRule:
        city_rules = self.rules_by_city.setdefault(city_id, {})
        rule = city_rules.get(good_id)
        if rule is None:
            rule = KeeperGoodRule(max_stock_cap=self.config.default_max_stock_cap)
            city_rules[good_id] = rule
        return rule

    def get_good_max_stock_cap(self, city_id: str, good_id: str) -> int:
        """查詢指定城市貨物之自動補貨單品庫存硬上限（件數；0=不限）。"""
        return self.get_rule(city_id, good_id).max_stock_cap

    def set_good_max_stock_cap(
        self, city_id: str, good_id: str, cap_units: int
    ) -> KeeperGoodRule:
        """設定指定城市貨物之自動補貨單品庫存硬上限（件數；0=不限），並重設單次達上限提醒旗標。"""
        if not city_id or not good_id:
            raise ValueError("city_id and good_id must be non-empty")
        validated_cap = _validate_non_negative_int(cap_units, "max_stock_cap")
        rule = self._ensure_rule(city_id, good_id).copy()
        if rule.max_stock_cap != validated_cap:
            rule.max_stock_cap = validated_cap
            rule.stock_cap_notified = False
        rule.user_touched = True
        self.rules_by_city.setdefault(city_id, {})[good_id] = rule
        return rule

    def consume_stock_cap_notifications(self) -> list[dict[str, Any]]:
        """取出並清空待顯示之單品庫存達上限單次提醒清單。"""
        if not self._pending_stock_cap_notifications:
            return []
        out = list(self._pending_stock_cap_notifications)
        self._pending_stock_cap_notifications.clear()
        return out

    def set_rule(
        self,
        city_id: str,
        good_id: str,
        patch: Mapping[str, Any],
        *,
        mark_user_touched: bool = True,
    ) -> KeeperGoodRule:
        if not city_id or not good_id:
            raise ValueError("city_id and good_id must be non-empty")
        unknown = set(patch.keys()) - _ALL_RULE_FIELDS
        if unknown:
            raise ValueError(f"Unknown KeeperGoodRule patch fields: {sorted(unknown)}")

        rule = self._ensure_rule(city_id, good_id).copy()
        prev_cap = rule.max_stock_cap
        for key, val in patch.items():
            if key in _RULE_BOOL_FIELDS:
                setattr(rule, key, _parse_bool(val, key))
            elif key in _RULE_MODE_FIELDS:
                setattr(rule, key, _validate_mode(val, key))
            elif key in _RULE_INT_FIELDS:
                setattr(rule, key, _validate_non_negative_int(val, key))
        if (
            "max_stock_cap" in patch
            and "stock_cap_notified" not in patch
            and rule.max_stock_cap != prev_cap
        ):
            rule.stock_cap_notified = False
        if mark_user_touched:
            rule.user_touched = True
        self.rules_by_city.setdefault(city_id, {})[good_id] = rule
        return rule

    def set_cash_reserve_floor_raw(self, floor_raw: int) -> None:
        self.cash_reserve_floor_raw = _validate_non_negative_int(
            floor_raw, "cash_reserve_floor_raw"
        )

    def active_rule_count(self, city_id: str) -> int:
        city_rules = self.rules_by_city.get(city_id)
        if not city_rules:
            return 0
        return sum(1 for r in city_rules.values() if r.buy_enabled or r.sell_enabled)

    def on_player_workshop_acquired_or_started(
        self,
        world: MultiCityWorld,  # noqa: ARG002
        city_id: str,
        input_good_ids: Iterable[str],
        output_good_id: str,
    ) -> None:
        if not self.config.enabled or not self.config.auto_enable_on_player_workshop_start:
            return
        for gid in sorted(set(input_good_ids)):
            if not gid:
                continue
            rule = self._ensure_rule(city_id, gid)
            if rule.user_touched:
                continue
            rule.buy_enabled = True
        if output_good_id:
            rule = self._ensure_rule(city_id, output_good_id)
            if not rule.user_touched:
                rule.sell_enabled = True

    def on_player_construction_started(
        self,
        world: MultiCityWorld | None,
        city_id: str,
        material_good_ids: Iterable[str],
    ) -> int:
        """玩家於設有商棧之港口立項工坊／民居／造船單時，自動啟用尚缺建材之買入規則（不覆蓋 user_touched）。"""
        if not self.config.enabled or not city_id:
            return 0
        if world is not None and world.get_player_warehouse(city_id, self._player_id) is None:
            return 0
        changed = 0
        for gid in sorted(set(material_good_ids)):
            if not gid:
                continue
            rule = self._ensure_rule(city_id, gid)
            if rule.user_touched:
                continue
            rule.buy_enabled = True
            rule.buy_qty_mode = MODE_AUTO
            rule.buy_price_mode = MODE_AUTO
            changed += 1
        return changed

    def effective_lock_floor_raw(
        self,
        world: MultiCityWorld,
        city_id: str,
        good_id: str,
    ) -> int:
        """統一查詢本棧鎖倉底線（raw）：custom 時即使 sell_enabled=False 亦生效；auto 時回傳 auto_keep_sell_raw。"""
        if not city_id or not good_id:
            return 0
        rule = self.get_rule(city_id, good_id)
        if rule.sell_keep_mode == MODE_CUSTOM:
            return max(0, rule.sell_custom_keep_raw)
        if world is None:
            return 0
        metrics = self.compute_city_good_metrics(world, city_id, good_id)
        return max(0, int(metrics["auto_keep_sell_raw"]))

    def apply_workshop_defaults_for_city(
        self,
        world: MultiCityWorld,
        city_id: str,
        *,
        force: bool = False,
    ) -> None:
        sim = world.get_city(city_id)
        player_acct = self.player_account
        input_gids: set[str] = set()
        output_gids: set[str] = set()
        for ws in sim.workshops:
            if ws.owner_account != player_acct or ws.is_mothballed:
                continue
            for ig, iq in ws.full_input_demands:
                if iq.raw > 0:
                    input_gids.add(ig)
            if ws.output_good_id:
                output_gids.add(ws.output_good_id)

        for gid in sorted(input_gids | output_gids):
            rule = self._ensure_rule(city_id, gid)
            if rule.user_touched and not force:
                continue
            if force:
                rule.user_touched = False
            if gid in input_gids:
                rule.buy_enabled = True
                rule.buy_qty_mode = MODE_AUTO
                rule.buy_price_mode = MODE_AUTO
            if gid in output_gids:
                rule.sell_enabled = True
                rule.sell_keep_mode = MODE_AUTO
                rule.sell_price_mode = MODE_AUTO

    def _compute_build_shortfall_raw(
        self, world: MultiCityWorld, city_id: str, good_id: str
    ) -> int:
        qty_scale = world.config.qty_scale
        player_acct = self.player_account
        sim = world.get_city(city_id)
        shortfall_raw = 0

        cm = sim.construction_manager
        if cm is not None:
            for proj in cm.active_projects():
                if (
                    proj.owner_account == player_acct
                    and proj.status is ConstructionStatus.GATHERING_MATERIALS
                ):
                    shortfall_raw += proj.shortfall_of(good_id, qty_scale).raw

        sb = world.shipbuilding_manager
        if sb is not None and sb.enabled:
            for sb_status in (
                ShipbuildingStatus.PENDING,
                ShipbuildingStatus.GATHERING_MATERIALS,
            ):
                for order in sb.list_orders(
                    port_id=city_id,
                    buyer_account=player_acct,
                    status=sb_status,
                ):
                    shortfall_raw += order.remaining_material_raw(good_id)

        return shortfall_raw

    def compute_city_good_metrics(
        self,
        world: MultiCityWorld,
        city_id: str,
        good_id: str,
    ) -> dict[str, Any]:
        """計算單城單貨之掌櫃自動數量、上限買價與下限賣價（純 int / Fraction）。"""
        sim = world.get_city(city_id)
        mkt = sim.market
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale
        player_acct = self.player_account
        eff_tax = mkt.effective_trade_tax_rate(counterparty=player_acct)
        one = Fraction(1, 1)
        zero = Fraction(0, 1)
        buy_tax_factor = one + eff_tax
        sell_tax_denom = one - eff_tax

        base_price = mkt.price_model.profile_of(good_id).base_price
        wh = world.get_player_warehouse(city_id, self._player_id)
        wh_qty_raw = wh.quantity_of(good_id).raw if wh is not None else 0
        wh_total_cost_raw = wh.total_cost_of(good_id).raw if wh is not None else 0
        wh_acct_cost_raw = wh.accounting_cost_raw_of(good_id) if wh is not None else 0

        daily_input_raw = 0
        daily_output_raw = 0
        max_input_breakeven: Fraction | None = None
        sum_out_wr = zero
        sum_out_recipe_mat_with_tax = zero

        for ws in sim.workshops:
            if not _is_active_player_workshop(ws, player_acct):
                continue
            eff_max_w = ws.effective_max_workers
            cap_out_raw = _scaled_qty_raw(
                ws.full_output_qty.raw, eff_max_w, ws.max_workers
            )
            wage_cost, land_rent_cost = _workshop_daily_fixed_costs(
                sim, player_acct, ws.worker_class, eff_max_w, ws.tier
            )

            # 檢查是否消耗 good_id
            ws_in_raw = 0
            c_other_with_tax = zero
            ws_total_in_with_tax = zero
            for ig, iq in ws.full_input_demands:
                scaled_in_raw = _scaled_qty_raw(iq.raw, eff_max_w, ws.max_workers)
                if scaled_in_raw <= 0:
                    continue
                in_cost_with_tax = (
                    Fraction(scaled_in_raw, qty_scale)
                    * mkt.current_price(ig)
                    * buy_tax_factor
                )
                ws_total_in_with_tax += in_cost_with_tax
                if ig == good_id:
                    ws_in_raw += scaled_in_raw
                else:
                    c_other_with_tax += in_cost_with_tax

            if ws_in_raw > 0:
                daily_input_raw += ws_in_raw
                rev = Fraction(cap_out_raw, qty_scale) * mkt.current_price(
                    ws.output_good_id
                )
                denom = Fraction(ws_in_raw, qty_scale) * buy_tax_factor
                p_in_be = (rev - c_other_with_tax - wage_cost - land_rent_cost) / denom
                if max_input_breakeven is None or p_in_be > max_input_breakeven:
                    max_input_breakeven = p_in_be

            # 檢查是否產出 good_id
            if ws.output_good_id == good_id and cap_out_raw > 0:
                daily_output_raw += cap_out_raw
                sum_out_wr += wage_cost + land_rent_cost
                sum_out_recipe_mat_with_tax += ws_total_in_with_tax

        build_shortfall_raw = self._compute_build_shortfall_raw(world, city_id, good_id)
        workshop_buffer_raw = daily_input_raw * self.config.auto_input_buffer_days
        auto_target_buy_raw = workshop_buffer_raw + (
            build_shortfall_raw
            if self.config.include_local_build_shortfall_in_auto_qty
            else 0
        )
        auto_keep_sell_raw = auto_target_buy_raw

        # 自動上限買價（未稅單價）
        if daily_input_raw > 0:
            if max_input_breakeven is None or max_input_breakeven <= 0:
                auto_max_buy_price = zero
            else:
                cap_price = base_price * self.config.auto_buy_workshop_max_base_ratio
                auto_max_buy_price = (
                    max_input_breakeven
                    if max_input_breakeven < cap_price
                    else cap_price
                )
        elif build_shortfall_raw > 0:
            auto_max_buy_price = (
                base_price * self.config.auto_buy_construction_max_base_ratio
            )
        else:
            auto_max_buy_price = (
                base_price * self.config.auto_buy_stockpile_max_base_ratio
            )

        # 自動下限賣價（向上取整至 1 / money_scale，即 0.01 兩）
        if daily_output_raw > 0:
            if sell_tax_denom <= 0:
                auto_min_sell_price = zero
            else:
                out_qty_frac = Fraction(daily_output_raw, qty_scale)
                unit_wr = sum_out_wr / out_qty_frac
                # 避免對無投入或已資本化之自家工坊成品雙重計入倉庫均價成本
                unit_mat = sum_out_recipe_mat_with_tax / out_qty_frac
                raw_min = (unit_mat + unit_wr) / sell_tax_denom
                auto_min_sell_price = (
                    _ceil_price_fraction(raw_min, money_scale) if raw_min > 0 else zero
                )
        else:
            if sell_tax_denom > 0 and wh_qty_raw > 0 and wh_total_cost_raw > 0:
                wh_unit_cost = Fraction(wh_total_cost_raw, money_scale) / Fraction(
                    wh_qty_raw, qty_scale
                )
                raw_min = (
                    wh_unit_cost
                    * (one + self.config.auto_sell_consignment_min_margin_ratio)
                    / sell_tax_denom
                )
                auto_min_sell_price = (
                    _ceil_price_fraction(raw_min, money_scale) if raw_min > 0 else zero
                )
            else:
                auto_min_sell_price = zero

        # 超量積壓消化：當庫存嚴重超過上限時，放寬保本/毛利下限至基準價指定比率
        if (
            self.config.auto_sell_glut_liquidation_enabled
            and sell_tax_denom > 0
            and wh_qty_raw > 0
            and base_price > 0
        ):
            eff_cap_units = self.get_rule(city_id, good_id).max_stock_cap
            if eff_cap_units <= 0:
                eff_cap_units = self.config.default_max_stock_cap
            glut_thr_raw = (
                eff_cap_units
                * self.config.auto_sell_glut_cap_multiplier
                * qty_scale
            )
            if eff_cap_units > 0 and wh_qty_raw > glut_thr_raw:
                glut_raw_min = (
                    base_price * self.config.auto_sell_glut_min_base_ratio
                ) / sell_tax_denom
                glut_floor = _ceil_price_fraction(glut_raw_min, money_scale)
                if glut_floor > 0 and (
                    auto_min_sell_price <= 0 or glut_floor < auto_min_sell_price
                ):
                    auto_min_sell_price = glut_floor

        return {
            "city_id": city_id,
            "good_id": good_id,
            "daily_input_raw": daily_input_raw,
            "daily_output_raw": daily_output_raw,
            "build_shortfall_raw": build_shortfall_raw,
            "workshop_buffer_raw": workshop_buffer_raw,
            "auto_target_buy_raw": auto_target_buy_raw,
            "auto_keep_sell_raw": auto_keep_sell_raw,
            "auto_max_buy_price": auto_max_buy_price,
            "auto_min_sell_price": auto_min_sell_price,
            "wh_qty_raw": wh_qty_raw,
            "wh_total_cost_raw": wh_total_cost_raw,
            "wh_acct_cost_raw": wh_acct_cost_raw,
            "effective_trade_tax_rate": eff_tax,
        }

    def _workshop_buffers_for_city(self, world: MultiCityWorld, city_id: str) -> dict[str, int]:
        sim = world.get_city(city_id)
        player_acct = self.player_account
        buf_days = self.config.auto_input_buffer_days
        buffers: dict[str, int] = {}
        if buf_days <= 0:
            return buffers
        for ws in sim.workshops:
            if not _is_active_player_workshop(ws, player_acct):
                continue
            eff_max_w = ws.effective_max_workers
            for ig, iq in ws.full_input_demands:
                scaled_in = _scaled_qty_raw(iq.raw, eff_max_w, ws.max_workers)
                if scaled_in > 0:
                    buffers[ig] = buffers.get(ig, 0) + scaled_in * buf_days
        return buffers

    def _run_shipbuilding_auto_supply_for_city(
        self,
        world: MultiCityWorld,
        city_id: str,
        wh: Any,
        day_index: int,
    ) -> None:
        sb_mgr = world.shipbuilding_manager
        if sb_mgr is None or not sb_mgr.enabled:
            return
        if not self.config.auto_supply_local_shipbuilding_from_warehouse:
            return

        sim = world.get_city(city_id)
        mkt = sim.market
        bo_book = city_bo_book = sim.buy_order_book
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale
        player_acct = self.player_account
        workshop_buffers = self._workshop_buffers_for_city(world, city_id)

        orders = sb_mgr.list_orders(
            port_id=city_id,
            buyer_account=player_acct,
            status=ShipbuildingStatus.GATHERING_MATERIALS,
        )
        for order in orders:
            if order.status is not ShipbuildingStatus.GATHERING_MATERIALS:
                continue
            for gid in sorted(order.physical_required_raw.keys()):
                rem_need_raw = order.remaining_material_raw(gid)
                if rem_need_raw <= 0:
                    continue
                bo_id = order.buy_order_ids_by_good.get(gid)
                if not bo_id or not bo_book.has_order(bo_id):
                    continue
                bo = bo_book.get_order(bo_id)
                if (
                    bo.purpose is not BuyOrderPurpose.SHIPBUILDING
                    or bo.target_id != order.order_id
                    or bo.good_id != gid
                ):
                    continue
                if bo.owner_account == player_acct:
                    continue

                bo_rem_raw = bo.remaining_qty.raw
                if bo_rem_raw <= 0:
                    continue
                avail_raw = max(
                    0, wh.quantity_of(gid).raw - workshop_buffers.get(gid, 0)
                )
                deliver_raw = min(avail_raw, rem_need_raw, bo_rem_raw)
                if rem_need_raw >= qty_scale:
                    deliver_raw = (deliver_raw // qty_scale) * qty_scale
                if deliver_raw <= 0:
                    continue

                deliver_q = Quantity(raw=deliver_raw, scale=qty_scale)
                quote = bo_book.quote_delivery(
                    bo_id, deliver_q, mkt, seller_account=player_acct
                )
                is_active_buyer = bo.owner_account.account_type in (
                    AccountType.PLAYER,
                    AccountType.TRADER,
                    AccountType.GOV,
                )
                if is_active_buyer:
                    buyer_bal_raw = mkt.ledger.balance_of(bo.owner_account).raw
                    if quote.gross_amount.raw > buyer_bal_raw:
                        # 主動受限買方餘額不足時以二分搜尋退縮至可支付之最大量
                        if rem_need_raw >= qty_scale:
                            max_u = deliver_raw // qty_scale
                            lo, hi, best_u = 1, max_u, 0
                            while lo <= hi:
                                mid = (lo + hi) // 2
                                cand_q = Quantity(raw=mid * qty_scale, scale=qty_scale)
                                cand_quote = bo_book.quote_delivery(
                                    bo_id, cand_q, mkt, seller_account=player_acct
                                )
                                if cand_quote.gross_amount.raw <= buyer_bal_raw:
                                    best_u = mid
                                    lo = mid + 1
                                else:
                                    hi = mid - 1
                            if best_u <= 0:
                                continue
                            deliver_raw = best_u * qty_scale
                        else:
                            lo, hi, best_r = 1, deliver_raw, 0
                            while lo <= hi:
                                mid = (lo + hi) // 2
                                cand_q = Quantity(raw=mid, scale=qty_scale)
                                cand_quote = bo_book.quote_delivery(
                                    bo_id, cand_q, mkt, seller_account=player_acct
                                )
                                if cand_quote.gross_amount.raw <= buyer_bal_raw:
                                    best_r = mid
                                    lo = mid + 1
                                else:
                                    hi = mid - 1
                            if best_r <= 0:
                                continue
                            deliver_raw = best_r
                        deliver_q = Quantity(raw=deliver_raw, scale=qty_scale)
                        quote = bo_book.quote_delivery(
                            bo_id, deliver_q, mkt, seller_account=player_acct
                        )

                buyer_nature = (
                    ExpenseNature.ACTIVE if is_active_buyer else ExpenseNature.PASSIVE
                )
                specs: list[TransferSpec] = []
                if quote.gross_amount.raw > 0:
                    specs.append(
                        TransferSpec(
                            category=MoneyFlowCategory.MARKET_TRADE,
                            from_account=bo.owner_account,
                            to_account=player_acct,
                            amount=quote.gross_amount,
                            nature=buyer_nature,
                            memo=f"buy_order:{bo.order_id}:{gid}",
                        )
                    )
                if quote.city_tax_amount.raw > 0:
                    specs.append(
                        TransferSpec(
                            category=MoneyFlowCategory.TRADE_TAX,
                            from_account=player_acct,
                            to_account=mkt.city_tax_account,
                            amount=quote.city_tax_amount,
                            nature=ExpenseNature.PASSIVE,
                            memo=f"buy_order_city_tax:{bo.order_id}:{gid}",
                        )
                    )
                if quote.gov_tax_amount.raw > 0:
                    specs.append(
                        TransferSpec(
                            category=MoneyFlowCategory.TRADE_TAX,
                            from_account=player_acct,
                            to_account=mkt.gov_account,
                            amount=quote.gov_tax_amount,
                            nature=ExpenseNature.PASSIVE,
                            memo=f"buy_order_tax:{bo.order_id}:{gid}",
                        )
                    )

                try:
                    mkt.ledger.transfer_atomic(day_index, tuple(specs))
                except InsufficientFundsError:
                    continue

                _, seller_ex_tax_cogs_raw = wh.withdraw_with_accounting(gid, deliver_q)
                city_bo_book.reduce_order(bo_id, deliver_q)
                sb_mgr.receive_buy_order_delivery(
                    order_id=order.order_id,
                    good_id=gid,
                    quantity=deliver_q,
                    gross_amount_raw=quote.gross_amount.raw,
                    world=world,
                    current_day=day_index,
                )
                sim.record_shipbuilding_consumed(gid, deliver_q.raw)
                mkt.ledger.assert_conservation()

                gov_sys = getattr(mkt, "polity_governance", None)
                if gov_sys is not None and gov_sys.enabled and quote.gross_amount.raw > 0:
                    base_tax_equiv_raw = Money.from_fraction(
                        quote.gross_amount.to_fraction() * mkt.trade_tax_rate,
                        money_scale,
                        rounding=MoneyRounding.CITY_RECEIVES,
                    ).raw
                    gov_sys.record_contribution(
                        city_id,
                        player_acct,
                        base_tax_equiv_raw,
                        "buy_order_city_or_ship",
                    )

                acct_engine = mkt.accounting_engine
                if acct_engine is not None:
                    acct_engine.record_buy_order_delivery(
                        order_purpose_is_construction=False,
                        order_purpose_is_shipbuilding=True,
                        order_purpose_is_official_procurement=False,
                        buyer_account=bo.owner_account,
                        seller_account=player_acct,
                        fleet_id=None,
                        city_account=mkt.city_tax_account,
                        gov_account=mkt.gov_account,
                        gross_amount_raw=quote.gross_amount.raw,
                        city_tax_raw=quote.city_tax_amount.raw,
                        gov_tax_raw=quote.gov_tax_amount.raw,
                        seller_cogs_raw=seller_ex_tax_cogs_raw,
                        construction_kind=None,
                    )

                if order.status is not ShipbuildingStatus.GATHERING_MATERIALS:
                    break

    def _run_auto_buy_for_good(
        self,
        world: MultiCityWorld,
        city_id: str,
        good_id: str,
        wh: Any,
        rule: KeeperGoodRule,
        metrics: Mapping[str, Any],
        day_index: int,
    ) -> None:
        if not rule.buy_enabled:
            return
        sim = world.get_city(city_id)
        mkt = sim.market
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale
        player_acct = self.player_account

        player_cash_raw = world.ledger.balance_of(player_acct).raw
        budget_raw = player_cash_raw - self.cash_reserve_floor_raw
        if budget_raw <= 0:
            return

        target_raw = (
            rule.buy_custom_target_raw
            if rule.buy_qty_mode == MODE_CUSTOM
            else int(metrics["auto_target_buy_raw"])
        )
        have_raw = wh.quantity_of(good_id).raw
        cap_units = rule.max_stock_cap
        cap_raw = cap_units * qty_scale if cap_units > 0 else 0
        if cap_raw > 0:
            if have_raw >= cap_raw:
                if not rule.stock_cap_notified:
                    rule.stock_cap_notified = True
                    self._pending_stock_cap_notifications.append(
                        {
                            "city_id": city_id,
                            "good_id": good_id,
                            "have_units": have_raw // qty_scale,
                            "cap_units": cap_units,
                        }
                    )
                return
            elif rule.stock_cap_notified:
                rule.stock_cap_notified = False
        deficit_raw = target_raw - have_raw
        if cap_raw > 0:
            deficit_raw = min(deficit_raw, cap_raw - have_raw)
        if deficit_raw <= 0:
            return

        if rule.buy_price_mode == MODE_CUSTOM:
            max_unit_price = Fraction(rule.buy_custom_max_price_raw, money_scale)
        else:
            max_unit_price = metrics["auto_max_buy_price"]
        if max_unit_price <= 0:
            return

        max_mkt_raw = mkt.max_buyable_quantity(good_id).raw
        max_units = min(deficit_raw // qty_scale, max_mkt_raw // qty_scale)
        if max_units <= 0:
            return

        max_px_num = max_unit_price.numerator
        max_px_den = max_unit_price.denominator
        lo, hi, best_u = 1, max_units, 0
        while lo <= hi:
            mid = (lo + hi) // 2
            cand_q = Quantity(raw=mid * qty_scale, scale=qty_scale)
            q = mkt.quote_buy(good_id, cand_q, counterparty=player_acct)
            gross_raw = q.trade_amount.raw
            total_cost_raw = -q.counterparty_net_cash_delta.raw
            price_ok = gross_raw * max_px_den <= mid * money_scale * max_px_num
            budget_ok = total_cost_raw <= budget_raw
            if price_ok and budget_ok:
                best_u = mid
                lo = mid + 1
            else:
                hi = mid - 1

        if best_u <= 0:
            return

        buy_q = Quantity(raw=best_u * qty_scale, scale=qty_scale)
        mkt.buy_from_city(
            round_index=day_index,
            buyer_account=player_acct,
            good_id=good_id,
            quantity=buy_q,
            buyer_warehouse=wh,
        )
        if cap_raw > 0 and wh.quantity_of(good_id).raw >= cap_raw and not rule.stock_cap_notified:
            rule.stock_cap_notified = True
            self._pending_stock_cap_notifications.append(
                {
                    "city_id": city_id,
                    "good_id": good_id,
                    "have_units": wh.quantity_of(good_id).raw // qty_scale,
                    "cap_units": cap_units,
                }
            )

    def _run_auto_sell_for_good(
        self,
        world: MultiCityWorld,
        city_id: str,
        good_id: str,
        wh: Any,
        rule: KeeperGoodRule,
        metrics: Mapping[str, Any],
        day_index: int,
    ) -> None:
        if not rule.sell_enabled:
            return
        sim = world.get_city(city_id)
        mkt = sim.market
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale
        player_acct = self.player_account

        keep_raw = (
            rule.sell_custom_keep_raw
            if rule.sell_keep_mode == MODE_CUSTOM
            else int(metrics["auto_keep_sell_raw"])
        )
        have_raw = wh.quantity_of(good_id).raw
        excess_raw = have_raw - keep_raw
        sell_units = excess_raw // qty_scale
        if sell_units <= 0:
            return

        if rule.sell_price_mode == MODE_CUSTOM:
            min_sell_raw = rule.sell_custom_min_price_raw
        else:
            auto_min_price: Fraction = metrics["auto_min_sell_price"]
            if auto_min_price <= 0:
                return
            min_sell_raw = _ceil_price_raw(auto_min_price, money_scale)

        lo, hi, best_u = 1, sell_units, 0
        while lo <= hi:
            mid = (lo + hi) // 2
            cand_q = Quantity(raw=mid * qty_scale, scale=qty_scale)
            q = mkt.quote_sell(good_id, cand_q, counterparty=player_acct)
            gross_raw = q.trade_amount.raw
            net_income_raw = q.counterparty_net_cash_delta.raw
            price_ok = gross_raw >= mid * min_sell_raw
            net_ok = net_income_raw > 0
            if price_ok and net_ok:
                best_u = mid
                lo = mid + 1
            else:
                hi = mid - 1

        if best_u <= 0:
            return

        sell_q = Quantity(raw=best_u * qty_scale, scale=qty_scale)
        mkt.sell_to_city(
            round_index=day_index,
            seller_account=player_acct,
            good_id=good_id,
            quantity=sell_q,
            seller_warehouse=wh,
        )

    def _deliver_warehouse_surplus_to_player_projects(
        self,
        world: MultiCityWorld,
        city_id: str,
        wh: Any,
    ) -> int:
        """步驟 B 後立刻將本地商棧扣除工坊備料緩衝之餘料撥交給本港玩家等待中工地。"""
        sim = world.get_city(city_id)
        cm = sim.construction_manager
        if cm is None:
            return 0
        qty_scale = world.config.qty_scale
        player_acct = self.player_account
        bo_book = sim.buy_order_book
        acct_engine = sim.market.accounting_engine
        workshop_buffers = self._workshop_buffers_for_city(world, city_id)
        delivered_total = 0

        waiting = [
            p
            for p in cm.active_projects()
            if p.owner_account == player_acct
            and p.status is ConstructionStatus.GATHERING_MATERIALS
        ]
        for proj in waiting:
            is_housing = proj.kind is ConstructionKind.HOUSING
            for gid, _req_qty in proj.required_materials:
                shortfall = proj.shortfall_of(gid, qty_scale)
                if shortfall.raw <= 0:
                    continue
                avail_raw = max(
                    0, wh.quantity_of(gid).raw - workshop_buffers.get(gid, 0)
                )
                pull_raw = min(avail_raw, shortfall.raw)
                if pull_raw <= 0:
                    continue
                pull_q = Quantity(raw=pull_raw, scale=qty_scale)
                _, pulled_acct_raw = wh.withdraw_with_accounting(gid, pull_q)
                order_id = proj.buy_order_id_for(gid)
                if order_id is not None and bo_book.has_order(order_id):
                    bo_book.reduce_order(order_id, pull_q)
                cm.receive_buy_order_delivery(proj.project_id, gid, pull_q)
                sim.record_pending_construction_consumed(gid, pull_raw)
                if acct_engine is not None and pulled_acct_raw > 0:
                    acct_engine.record_construction_material_pull(
                        owner_account=player_acct,
                        material_cost_raw=pulled_acct_raw,
                        is_housing_construction=is_housing,
                    )
                delivered_total += pull_raw
                proj = cm.get_project(proj.project_id)
                if proj.status is not ConstructionStatus.GATHERING_MATERIALS:
                    break
        return delivered_total

    def _run_no_warehouse_construction_direct_buy(
        self,
        world: MultiCityWorld,
        city_id: str,
        day_index: int,
    ) -> int:
        """無本號商棧港口之玩家工地：於建材追價上限與庫銀安全線內直接向本地市場買入缺料並撥交。"""
        sim = world.get_city(city_id)
        cm = sim.construction_manager
        if cm is None:
            return 0
        qty_scale = world.config.qty_scale
        money_scale = world.config.money_scale
        player_acct = self.player_account
        waiting = [
            p
            for p in cm.active_projects()
            if p.owner_account == player_acct
            and p.status is ConstructionStatus.GATHERING_MATERIALS
        ]
        if not waiting:
            return 0

        budget_raw = world.ledger.balance_of(player_acct).raw - self.cash_reserve_floor_raw
        if budget_raw <= 0:
            return 0

        mkt = sim.market
        bo_book = sim.buy_order_book
        acct_engine = mkt.accounting_engine
        bought_total = 0

        for proj in waiting:
            is_housing = proj.kind is ConstructionKind.HOUSING
            for gid, _req_qty in proj.required_materials:
                if budget_raw <= 0:
                    return bought_total
                shortfall = proj.shortfall_of(gid, qty_scale)
                if shortfall.raw < qty_scale:
                    continue
                base_price = mkt.price_model.profile_of(gid).base_price
                max_unit_price = base_price * self.config.auto_buy_construction_max_base_ratio
                if max_unit_price <= 0:
                    continue
                max_mkt_raw = mkt.max_buyable_quantity(gid).raw
                max_units = min(shortfall.raw // qty_scale, max_mkt_raw // qty_scale)
                if max_units <= 0:
                    continue

                max_px_num = max_unit_price.numerator
                max_px_den = max_unit_price.denominator
                lo, hi, best_u = 1, max_units, 0
                while lo <= hi:
                    mid = (lo + hi) // 2
                    cand_q = Quantity(raw=mid * qty_scale, scale=qty_scale)
                    q = mkt.quote_buy(gid, cand_q, counterparty=player_acct)
                    gross_raw = q.trade_amount.raw
                    total_cost_raw = -q.counterparty_net_cash_delta.raw
                    price_ok = gross_raw * max_px_den <= mid * money_scale * max_px_num
                    budget_ok = total_cost_raw <= budget_raw
                    if price_ok and budget_ok:
                        best_u = mid
                        lo = mid + 1
                    else:
                        hi = mid - 1
                if best_u <= 0:
                    continue

                buy_q = Quantity(raw=best_u * qty_scale, scale=qty_scale)
                temp_wh = Warehouse(
                    WarehouseId(WarehouseOwnerType.PLAYER, city_id, f"__direct_build__{self._player_id}"),
                    qty_scale=qty_scale,
                    money_scale=money_scale,
                )
                receipt = mkt.buy_from_city(
                    round_index=day_index,
                    buyer_account=player_acct,
                    good_id=gid,
                    quantity=buy_q,
                    buyer_warehouse=temp_wh,
                )
                budget_raw += receipt.quote.counterparty_net_cash_delta.raw
                _, pulled_acct_raw = temp_wh.withdraw_with_accounting(gid, buy_q)
                order_id = proj.buy_order_id_for(gid)
                if order_id is not None and bo_book.has_order(order_id):
                    bo_book.reduce_order(order_id, buy_q)
                cm.receive_buy_order_delivery(proj.project_id, gid, buy_q)
                sim.record_pending_construction_consumed(gid, buy_q.raw)
                if acct_engine is not None and pulled_acct_raw > 0:
                    acct_engine.record_construction_material_pull(
                        owner_account=player_acct,
                        material_cost_raw=pulled_acct_raw,
                        is_housing_construction=is_housing,
                    )
                bought_total += buy_q.raw
                proj = cm.get_project(proj.project_id)
                if proj.status is not ConstructionStatus.GATHERING_MATERIALS:
                    break
        return bought_total

    def on_day_end(
        self,
        world: MultiCityWorld,
        day_index: int,
        current_tick: int,  # noqa: ARG002
    ) -> None:
        """日終按確定性順序執行：船塢自動交料 -> 自動買入 -> 當日撥交工地（無商棧則市場直補） -> 自動賣出。"""
        if not self.config.enabled:
            return

        for cid in sorted(world.list_city_ids()):
            wh = world.get_player_warehouse(cid, self._player_id)
            if wh is None:
                # 無本號商棧備援：玩家工地可依追價上限直接向本地市場買料
                self._run_no_warehouse_construction_direct_buy(world, cid, day_index)
                continue

            # 步驟 A：船塢自動交料
            self._run_shipbuilding_auto_supply_for_city(world, cid, wh, day_index)

            # 收集該城已設定規則之貨物（排序確定性）
            city_rules = self.rules_by_city.get(cid)
            good_ids = sorted(city_rules.keys()) if city_rules else []

            # 步驟 B：自動買入
            if city_rules:
                for gid in good_ids:
                    rule = city_rules[gid]
                    if not rule.buy_enabled:
                        continue
                    metrics = self.compute_city_good_metrics(world, cid, gid)
                    self._run_auto_buy_for_good(world, cid, gid, wh, rule, metrics, day_index)

            # 步驟 B2：買入建材當日即時撥交本地等待中玩家工地
            self._deliver_warehouse_surplus_to_player_projects(world, cid, wh)

            # 步驟 C：自動賣出
            if city_rules:
                for gid in good_ids:
                    rule = city_rules[gid]
                    if not rule.sell_enabled:
                        continue
                    metrics = self.compute_city_good_metrics(world, cid, gid)
                    self._run_auto_sell_for_good(world, cid, gid, wh, rule, metrics, day_index)

    def to_save_dict(self) -> dict[str, Any]:
        """匯出純 JSON 安全、零浮點之商棧掌櫃存檔快照。"""
        rules_out: dict[str, dict[str, dict[str, Any]]] = {}
        for cid in sorted(self.rules_by_city.keys()):
            city_rules = self.rules_by_city[cid]
            if not city_rules:
                continue
            rules_out[cid] = {
                gid: city_rules[gid].to_save_dict() for gid in sorted(city_rules.keys())
            }
        return {
            "version": SAVE_VERSION,
            "player_id": self._player_id,
            "money_scale": self._money_scale,
            "cash_reserve_floor_raw": self.cash_reserve_floor_raw,
            "rules_by_city": rules_out,
        }

    def restore_save_dict(self, data: Mapping[str, Any]) -> None:
        """從存檔快照還原商棧掌櫃狀態。"""
        if not isinstance(data, Mapping):
            raise ValueError("warehouse_keeper save data 須為 Mapping")
        if "money_scale" in data:
            self._money_scale = _parse_int(data["money_scale"], "money_scale", min_value=1)
        if "player_id" in data:
            pid = data["player_id"]
            if not isinstance(pid, str) or not pid:
                raise ValueError(f"warehouse_keeper.player_id 須為非空字串，收到 {pid!r}")
            self._player_id = pid
        if "cash_reserve_floor_raw" in data:
            self.cash_reserve_floor_raw = _validate_non_negative_int(
                data["cash_reserve_floor_raw"], "cash_reserve_floor_raw"
            )
        raw_rules = data.get("rules_by_city", {})
        if not isinstance(raw_rules, Mapping):
            raise ValueError("warehouse_keeper.rules_by_city 須為 Mapping")
        restored: dict[str, dict[str, KeeperGoodRule]] = {}
        for cid, city_map in raw_rules.items():
            if not isinstance(cid, str) or not cid or not isinstance(city_map, Mapping):
                raise ValueError(f"Invalid rules_by_city entry for city {cid!r}")
            restored_city: dict[str, KeeperGoodRule] = {}
            for gid, rule_data in city_map.items():
                if not isinstance(gid, str) or not gid or not isinstance(rule_data, Mapping):
                    raise ValueError(
                        f"Invalid rule entry for city {cid!r}, good {gid!r}"
                    )
                restored_city[gid] = KeeperGoodRule.from_save_dict(rule_data)
            if restored_city:
                restored[cid] = restored_city
        self.rules_by_city = restored
