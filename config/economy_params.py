"""《白銀世紀》集中參數表（階段一～階段二）。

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

# === 階段一：精度、稅率與冷啟動 ===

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

# === 階段二：五段式折線價格曲線參數（全數待定佔位） ===

PRICE_BAND0_WIDTH_DAYS: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND0_WIDTH_DAYS",
    value=Fraction(3, 1),
    status=ParamStatus.PENDING,
    purpose="0 級（嚴重缺貨）區間之可支撐天數寬度（0 天至缺貨線）；4 級急跌區採同斜率對稱",
    unit="天",
    source="階段二五段式折線價格設計（待定佔位）",
)

PRICE_BAND1_WIDTH_DAYS: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND1_WIDTH_DAYS",
    value=Fraction(7, 1),
    status=ParamStatus.PENDING,
    purpose="1 級（偏缺）與 3 級（偏多）區間之對稱可支撐天數寬度",
    unit="天",
    source="階段二五段式折線價格設計（待定佔位）",
)

PRICE_BAND2_BASE_WIDTH_DAYS: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND2_BASE_WIDTH_DAYS",
    value=Fraction(10, 1),
    status=ParamStatus.PENDING,
    purpose="非特產城市於 2 級（供需平衡區間）之可支撐天數寬度",
    unit="天",
    source="階段二五段式折線價格設計（待定佔位）",
)

PRICE_SPECIALTY_BAND2_MULTIPLIER: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_SPECIALTY_BAND2_MULTIPLIER",
    value=Fraction(2, 1),
    status=ParamStatus.PENDING,
    purpose="特產城市於 2 級（供需平衡區間）往庫存較多側加寬之倍數",
    unit="倍數（無因次，須 >= 1）",
    source="階段二五段式折線價格設計（待定佔位）",
)

PRICE_BAND2_HALF_SWING_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND2_HALF_SWING_RATIO",
    value=Fraction(5, 100),
    status=ParamStatus.PENDING,
    purpose="2 級均衡區間內相對於基準價之微幅半波幅係數（乘上貨物彈性）",
    unit="比率（無因次）",
    source="階段二五段式折線價格設計（待定佔位）",
)

PRICE_BAND1_SWING_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND1_SWING_RATIO",
    value=Fraction(25, 100),
    status=ParamStatus.PENDING,
    purpose="1 級（偏缺）與 3 級（偏多）區間之對稱價格變動係數（乘上貨物彈性）",
    unit="比率（無因次）",
    source="階段二五段式折線價格設計（待定佔位）",
)

PRICE_BAND0_SWING_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND0_SWING_RATIO",
    value=Fraction(50, 100),
    status=ParamStatus.PENDING,
    purpose="0 級（嚴重缺貨）與 4 級（嚴重過剩）區間之對稱急漲／急跌係數（乘上貨物彈性）",
    unit="比率（無因次）",
    source="階段二五段式折線價格設計（待定佔位）",
)

DEFAULT_GOOD_ELASTICITY: ConfigParam[Fraction] = ConfigParam(
    name="DEFAULT_GOOD_ELASTICITY",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="預設貨物價格彈性係數（便宜必需品應設較低彈性，高價品較高）",
    unit="無因次（須 > 0）",
    source="docs/design/economy_v7.md §5.3（待定佔位）",
)

PRICE_FLOOR_RATIO_OF_BASE: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_FLOOR_RATIO_OF_BASE",
    value=Fraction(20, 100),
    status=ParamStatus.PENDING,
    purpose="各貨物地板價佔其自身基準價的預設比率（支援個別貨物覆寫；平衡時須驗證低於全世界最低取得成本）",
    unit="比率（無因次，佔該貨基準價）",
    source="docs/design/economy_v7.md §5.2, §5.6, B2（待定佔位）",
)

PRICE_CEILING_RATIO_OF_BASE: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_CEILING_RATIO_OF_BASE",
    value=Fraction(250, 100),
    status=ParamStatus.PENDING,
    purpose="各貨物天花板價佔其自身基準價的預設比率（支援個別貨物覆寫）",
    unit="比率（無因次，佔該貨基準價）",
    source="docs/design/economy_v7.md §5.6（待定佔位）",
)

INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT: ConfigParam[Fraction] = ConfigParam(
    name="INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="已封存或無員工之城市工坊計入每日消耗量時，乘上其滿編原料需求的權重（防止缺料封存死亡螺旋）",
    unit="比率（無因次，1 = 100% 滿編需求）",
    source="docs/design/economy_v7.md §5.2（方案 A，待定佔位）",
)

# === 階段三：勞力規則、各階層工資與各階層租金 ===

LABOR_PER_EMPLOYABLE_RESIDENT: ConfigParam[int] = ConfigParam(
    name="LABOR_PER_EMPLOYABLE_RESIDENT",
    value=1,
    status=ParamStatus.SPEC_FIXED,
    purpose="每名可就業居民對應的勞力份數（不使用家庭取整規則；富人不參與就業）",
    unit="份勞力 / 人",
    source="docs/design/economy_v7.md §2（規格已定）",
)

WAGE_POOR_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="WAGE_POOR_PER_DAY",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="一級工坊聘用貧民之每人每日工資",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v7.md §2, §4.2（待定佔位）",
)

WAGE_MIDDLE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="WAGE_MIDDLE_PER_DAY",
    value=Fraction(2, 1),
    status=ParamStatus.PENDING,
    purpose="二級工坊聘用中產之每人每日工資",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v7.md §2, §4.2（待定佔位）",
)

WAGE_ELITE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="WAGE_ELITE_PER_DAY",
    value=Fraction(4, 1),
    status=ParamStatus.PENDING,
    purpose="三級工坊聘用精英之每人每日工資",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v7.md §2, §4.2（待定佔位）",
)

RENT_POOR_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_POOR_PER_DAY",
    value=Fraction(1, 2),
    status=ParamStatus.PENDING,
    purpose="貧民每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v7.md §4.2（待定佔位）",
)

RENT_MIDDLE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_MIDDLE_PER_DAY",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="中產每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v7.md §4.2（待定佔位）",
)

RENT_ELITE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_ELITE_PER_DAY",
    value=Fraction(2, 1),
    status=ParamStatus.PENDING,
    purpose="精英每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v7.md §4.2（待定佔位）",
)

RENT_RICH_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_RICH_PER_DAY",
    value=Fraction(4, 1),
    status=ParamStatus.PENDING,
    purpose="富人每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v7.md §4.2（待定佔位）",
)

ALL_PARAMS: tuple[ConfigParam[Any], ...] = (
    MONEY_MIN_UNIT_SCALE,
    QTY_MIN_UNIT_SCALE,
    TRADE_TAX_RATE,
    DEFAULT_COLD_START_BASE_PRICE_RAW,
    PRICE_BAND0_WIDTH_DAYS,
    PRICE_BAND1_WIDTH_DAYS,
    PRICE_BAND2_BASE_WIDTH_DAYS,
    PRICE_SPECIALTY_BAND2_MULTIPLIER,
    PRICE_BAND2_HALF_SWING_RATIO,
    PRICE_BAND1_SWING_RATIO,
    PRICE_BAND0_SWING_RATIO,
    DEFAULT_GOOD_ELASTICITY,
    PRICE_FLOOR_RATIO_OF_BASE,
    PRICE_CEILING_RATIO_OF_BASE,
    INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT,
    LABOR_PER_EMPLOYABLE_RESIDENT,
    WAGE_POOR_PER_DAY,
    WAGE_MIDDLE_PER_DAY,
    WAGE_ELITE_PER_DAY,
    RENT_POOR_PER_DAY,
    RENT_MIDDLE_PER_DAY,
    RENT_ELITE_PER_DAY,
    RENT_RICH_PER_DAY,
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
