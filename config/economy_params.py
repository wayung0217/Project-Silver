"""《白銀世紀》階段一集中參數表。

規則（見 AGENTS.md 第 5–8 條）：
- 所有具遊戲意義的數值一律集中於此，程式碼中不得硬編碼。
- 標記為 ParamStatus.PENDING（「待定」）的數值僅為佔位值，供測試與參考運行使用，
  不代表使用者已批准。
- 測試本身不得依賴此處的佔位值，應於測試內建立獨立設定。
"""

from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction
from typing import Any

from config.schema import ConfigParam, ParamStatus

MONEY_MIN_UNIT_SCALE: ConfigParam[int] = ConfigParam(
    name="MONEY_MIN_UNIT_SCALE",
    value=100,
    status=ParamStatus.PENDING,
    purpose="金錢定點小數精度分母（1 貨幣主單位 = N 個最小貨幣單位）",
    unit="最小單位 / 貨幣",
    source="docs/design/economy_v7.md §4.3（待定佔位）",
)

QTY_MIN_UNIT_SCALE: ConfigParam[int] = ConfigParam(
    name="QTY_MIN_UNIT_SCALE",
    value=1000,
    status=ParamStatus.PENDING,
    purpose="貨物數量定點小數精度分母（1 貨物主單位 = N 個最小貨物單位）",
    unit="最小單位 / 貨物單位",
    source="docs/design/economy_v7.md §3（待定佔位）",
)

TRADE_TAX_RATE: ConfigParam[Fraction] = ConfigParam(
    name="TRADE_TAX_RATE",
    value=Fraction(2, 100),
    status=ParamStatus.PENDING,
    purpose="城市市場雙向交易之貿易稅率（向交易對手徵收，城市本身不付稅）",
    unit="比率（無因次，2/100 = 2%）",
    source="docs/design/economy_v7.md §1, §4.3（使用者暫定 2%）",
)

DEFAULT_COLD_START_BASE_PRICE_RAW: ConfigParam[int] = ConfigParam(
    name="DEFAULT_COLD_START_BASE_PRICE_RAW",
    value=1000,
    status=ParamStatus.PENDING,
    purpose="冷啟動起始庫存之預設基準價（以最小貨幣單位計），作初始加權平均成本佔位",
    unit="最小貨幣單位 / 貨物主單位",
    source="docs/design/economy_v7.md §4.4（待定佔位）",
)

ALL_PARAMS: tuple[ConfigParam[Any], ...] = (
    MONEY_MIN_UNIT_SCALE,
    QTY_MIN_UNIT_SCALE,
    TRADE_TAX_RATE,
    DEFAULT_COLD_START_BASE_PRICE_RAW,
)


@dataclass(frozen=True)
class Phase1RuntimeConfig:
    """階段一執行期設定快照。

    測試必須以明確參數自行建構此物件，不依賴全域佔位值。
    """

    money_scale: int
    qty_scale: int
    trade_tax_rate: Fraction

    def __post_init__(self) -> None:
        if self.money_scale < 1:
            raise ValueError("money_scale must be >= 1")
        if self.qty_scale < 1:
            raise ValueError("qty_scale must be >= 1")
        if self.trade_tax_rate < 0:
            raise ValueError("trade_tax_rate must be >= 0")


def get_pending_params() -> tuple[ConfigParam[Any], ...]:
    """依參數名稱字典序回傳所有狀態為「待定」的參數（確定性順序）。"""
    pending = [p for p in ALL_PARAMS if p.status is ParamStatus.PENDING]
    return tuple(sorted(pending, key=lambda p: p.name))


def build_default_placeholder_config() -> Phase1RuntimeConfig:
    """以 config/ 佔位值建構設定（僅供示範或非斷言煙霧運行，測試請自行傳入設定）。"""
    return Phase1RuntimeConfig(
        money_scale=MONEY_MIN_UNIT_SCALE.value,
        qty_scale=QTY_MIN_UNIT_SCALE.value,
        trade_tax_rate=TRADE_TAX_RATE.value,
    )
