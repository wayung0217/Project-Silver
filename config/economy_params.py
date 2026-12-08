"""《白銀世紀》集中參數表（L1 單城核心 ＋ L2 多城船運擴充）。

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
    source="docs/design/economy_v8.md §4.3（待定佔位）",
)

QTY_MIN_UNIT_SCALE: ConfigParam[int] = ConfigParam(
    name="QTY_MIN_UNIT_SCALE",
    value=1000,
    status=ParamStatus.PENDING,
    purpose="貨物數量定點小數精度分母（1 貨物主單位 = N 個最小貨物單位）",
    unit="最小單位 / 貨物單位",
    source="docs/design/economy_v8.md §3.2（待定佔位）",
)

TRADE_TAX_RATE: ConfigParam[Fraction] = ConfigParam(
    name="TRADE_TAX_RATE",
    value=Fraction(2, 100),
    status=ParamStatus.PENDING,
    purpose="城市市場雙向交易之預設貿易稅率（向交易對手徵收，城市本身不付稅）",
    unit="比率（無因次，2/100 = 2%）",
    source="docs/design/economy_v8.md §1, §2, §4.3（使用者暫定 2%）",
)

DEFAULT_COLD_START_BASE_PRICE_RAW: ConfigParam[int] = ConfigParam(
    name="DEFAULT_COLD_START_BASE_PRICE_RAW",
    value=1000,
    status=ParamStatus.PENDING,
    purpose="冷啟動起始庫存之預設基準價（以最小貨幣單位計），作初始加權平均成本佔位",
    unit="最小貨幣單位 / 貨物主單位",
    source="docs/design/economy_v8.md §4.4（待定佔位）",
)

# === 階段二：五段式折線價格曲線參數（全數待定佔位；v8 起 0／4 級直接採上下限斜率） ===

PRICE_BAND0_WIDTH_DAYS: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND0_WIDTH_DAYS",
    value=Fraction(3, 1),
    status=ParamStatus.PENDING,
    purpose="0 級（嚴重缺貨）區間之可支撐天數寬度（0 天至缺貨線，線性急衝至天花板價）；4 級急跌區採同斜率對稱",
    unit="天",
    source="docs/design/economy_v8.md §5.6（待定佔位）",
)

PRICE_BAND1_WIDTH_DAYS: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND1_WIDTH_DAYS",
    value=Fraction(7, 1),
    status=ParamStatus.PENDING,
    purpose="1 級（偏缺）與 3 級（偏多）區間之對稱可支撐天數寬度",
    unit="天",
    source="docs/design/economy_v8.md §5.6（待定佔位）",
)

PRICE_BAND2_BASE_WIDTH_DAYS: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND2_BASE_WIDTH_DAYS",
    value=Fraction(10, 1),
    status=ParamStatus.PENDING,
    purpose="非特產城市於 2 級（供需平衡區間）之可支撐天數寬度",
    unit="天",
    source="docs/design/economy_v8.md §5.6（待定佔位）",
)

PRICE_SPECIALTY_BAND2_MULTIPLIER: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_SPECIALTY_BAND2_MULTIPLIER",
    value=Fraction(2, 1),
    status=ParamStatus.PENDING,
    purpose="特產城市於 2 級（供需平衡區間）往庫存較多側加寬之倍數",
    unit="倍數（無因次，須 >= 1）",
    source="docs/design/economy_v8.md §5.6（待定佔位）",
)

PRICE_BAND2_HALF_SWING_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND2_HALF_SWING_RATIO",
    value=Fraction(5, 100),
    status=ParamStatus.PENDING,
    purpose="2 級均衡區間內相對於基準價之微幅半波幅係數（乘上貨物彈性）",
    unit="比率（無因次）",
    source="docs/design/economy_v8.md §5.6（待定佔位）",
)

PRICE_BAND1_SWING_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_BAND1_SWING_RATIO",
    value=Fraction(25, 100),
    status=ParamStatus.PENDING,
    purpose="1 級（偏缺）與 3 級（偏多）區間之對稱價格變動係數（乘上貨物彈性）",
    unit="比率（無因次）",
    source="docs/design/economy_v8.md §5.6（待定佔位）",
)

DEFAULT_GOOD_ELASTICITY: ConfigParam[Fraction] = ConfigParam(
    name="DEFAULT_GOOD_ELASTICITY",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="預設貨物價格彈性係數（便宜必需品應設較低彈性以保護 1–3 級市場深度，高價品較高）",
    unit="無因次（須 > 0）",
    source="docs/design/economy_v8.md §5.3（待定佔位）",
)

PRICE_FLOOR_RATIO_OF_BASE: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_FLOOR_RATIO_OF_BASE",
    value=Fraction(20, 100),
    status=ParamStatus.PENDING,
    purpose="各貨物地板價佔其自身基準價的預設比率（支援個別貨物覆寫；平衡時須驗證低於全世界最低取得成本）",
    unit="比率（無因次，佔該貨基準價）",
    source="docs/design/economy_v8.md §5.2, §5.6, B2（待定佔位）",
)

PRICE_CEILING_RATIO_OF_BASE: ConfigParam[Fraction] = ConfigParam(
    name="PRICE_CEILING_RATIO_OF_BASE",
    value=Fraction(250, 100),
    status=ParamStatus.PENDING,
    purpose="各貨物天花板價佔其自身基準價的預設比率（支援個別貨物覆寫；0 級缺貨於庫存 0 天時精準觸及）",
    unit="比率（無因次，佔該貨基準價）",
    source="docs/design/economy_v8.md §5.6（待定佔位）",
)

INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT: ConfigParam[Fraction] = ConfigParam(
    name="INACTIVE_CITY_WORKSHOP_DEMAND_WEIGHT",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="已封存或無員工之城市工坊計入每日消耗量時，乘上其滿編原料需求的權重（防止缺料封存死亡螺旋）",
    unit="比率（無因次，1 = 100% 滿編需求）",
    source="docs/design/economy_v8.md §5.2（方案 A，待定佔位）",
)

# === 階段三：勞力規則、各階層工資與各階層租金 ===

LABOR_PER_EMPLOYABLE_RESIDENT: ConfigParam[int] = ConfigParam(
    name="LABOR_PER_EMPLOYABLE_RESIDENT",
    value=1,
    status=ParamStatus.SPEC_FIXED,
    purpose="每名可就業居民對應的勞力份數（不使用家庭取整規則；富人不參與就業）",
    unit="份勞力 / 人",
    source="docs/design/economy_v8.md §2（規格已定）",
)

WAGE_POOR_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="WAGE_POOR_PER_DAY",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="一級工坊聘用貧民之每人每日工資",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v8.md §2, §4.2（待定佔位）",
)

WAGE_MIDDLE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="WAGE_MIDDLE_PER_DAY",
    value=Fraction(2, 1),
    status=ParamStatus.PENDING,
    purpose="二級工坊聘用中產之每人每日工資",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v8.md §2, §4.2（待定佔位）",
)

WAGE_ELITE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="WAGE_ELITE_PER_DAY",
    value=Fraction(4, 1),
    status=ParamStatus.PENDING,
    purpose="三級工坊聘用精英之每人每日工資",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v8.md §2, §4.2（待定佔位）",
)

RENT_POOR_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_POOR_PER_DAY",
    value=Fraction(1, 2),
    status=ParamStatus.PENDING,
    purpose="貧民每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v8.md §4.2（待定佔位）",
)

RENT_MIDDLE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_MIDDLE_PER_DAY",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="中產每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v8.md §4.2（待定佔位）",
)

RENT_ELITE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_ELITE_PER_DAY",
    value=Fraction(2, 1),
    status=ParamStatus.PENDING,
    purpose="精英每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v8.md §4.2（待定佔位）",
)

RENT_RICH_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="RENT_RICH_PER_DAY",
    value=Fraction(4, 1),
    status=ParamStatus.PENDING,
    purpose="富人每人每日租金（由火星池付予住宅業主）",
    unit="貨幣主單位 / 人 / 天",
    source="docs/design/economy_v8.md §4.2（待定佔位）",
)

# === 階段四：階層滿意度與人口流動參數（全數待定佔位） ===

SATISFACTION_MAX: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_MAX",
    value=Fraction(100, 1),
    status=ParamStatus.PENDING,
    purpose="各階層共用滿意度上限（升級條件之一）",
    unit="滿意度分數",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

SATISFACTION_BASE_CAP: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_BASE_CAP",
    value=Fraction(80, 1),
    status=ParamStatus.PENDING,
    purpose="必需品全滿但無消費品加成時之滿意度基礎上限（消費品補足餘下至滿分）",
    unit="滿意度分數",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

SATISFACTION_MIGRATION_THRESHOLD: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_MIGRATION_THRESHOLD",
    value=Fraction(60, 1),
    status=ParamStatus.PENDING,
    purpose="貧民遷入門檻，同時作為空階層（0 人口）冷啟動滿意度初始值",
    unit="滿意度分數",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

SATISFACTION_LEAVE_THRESHOLD: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_LEAVE_THRESHOLD",
    value=Fraction(30, 1),
    status=ParamStatus.PENDING,
    purpose="各階層開始離城的滿意度門檻（低於此值才離城，越低越快）",
    unit="滿意度分數",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

SATISFACTION_RICH_DEMOTE_THRESHOLD: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_RICH_DEMOTE_THRESHOLD",
    value=Fraction(40, 1),
    status=ParamStatus.PENDING,
    purpose="富人滿意度低於此門檻時按速度退級為精英",
    unit="滿意度分數",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

SATISFACTION_RISE_STEP: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_RISE_STEP",
    value=Fraction(5, 1),
    status=ParamStatus.PENDING,
    purpose="必需品全滿且目前滿意度低於當日目標上限時之每日上升步長",
    unit="滿意度分數 / 天",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

SATISFACTION_FALL_STEP: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_FALL_STEP",
    value=Fraction(2, 1),
    status=ParamStatus.PENDING,
    purpose="必需品全滿但消費品不足致目前滿意度高於目標上限時之每日回落步長",
    unit="滿意度分數 / 天",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

SATISFACTION_SHORTAGE_MIN_SPEED_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="SATISFACTION_SHORTAGE_MIN_SPEED_RATIO",
    value=Fraction(10, 100),
    status=ParamStatus.PENDING,
    purpose="非線性短缺扣減（方案 a）於低滿意度時保留之最低底速比例，避免永遠扣不到 0",
    unit="比率（無因次，0 < ratio <= 1）",
    source="docs/design/economy_v8.md §6（方案 a，待定佔位）",
)

DAILY_UPGRADE_RATE_CAP: ConfigParam[Fraction] = ConfigParam(
    name="DAILY_UPGRADE_RATE_CAP",
    value=Fraction(10, 100),
    status=ParamStatus.PENDING,
    purpose="各階層（含精英升富人）每日最多可升級之人數比例上限",
    unit="比率 / 天",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

DAILY_UNEMPLOYED_DEMOTE_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="DAILY_UNEMPLOYED_DEMOTE_RATIO",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="補職與遷入後仍失業之精英／中產每日降一級之比例（1 = 100% 即時全降）",
    unit="比率 / 天",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

MIGRATION_SPEED_PER_POINT: ConfigParam[Fraction] = ConfigParam(
    name="MIGRATION_SPEED_PER_POINT",
    value=Fraction(1, 2),
    status=ParamStatus.PENDING,
    purpose="貧民滿意度每超出遷入門檻 1 分所帶來的每日遷入人數係數",
    unit="人 / 分 / 天",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

UNEMPLOYED_POOR_MIGRATION_THRESHOLD: ConfigParam[int] = ConfigParam(
    name="UNEMPLOYED_POOR_MIGRATION_THRESHOLD",
    value=10,
    status=ParamStatus.PENDING,
    purpose="無貧民職缺時，允許外來貧民繼續遷入之本城失業貧民人數上限閾值",
    unit="人",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

LEAVE_SPEED_PER_POINT: ConfigParam[Fraction] = ConfigParam(
    name="LEAVE_SPEED_PER_POINT",
    value=Fraction(1, 100),
    status=ParamStatus.PENDING,
    purpose="各階層滿意度每低於離城門檻 1 分之每日離城人口比例係數",
    unit="比率 / 分 / 天",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

RICH_DEMOTE_SPEED_PER_POINT: ConfigParam[Fraction] = ConfigParam(
    name="RICH_DEMOTE_SPEED_PER_POINT",
    value=Fraction(1, 100),
    status=ParamStatus.PENDING,
    purpose="富人滿意度每低於退級門檻 1 分之每日退為精英人口比例係數",
    unit="比率 / 分 / 天",
    source="docs/design/economy_v8.md §6（待定佔位）",
)

POOR_FLOOR_VACANCY_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="POOR_FLOOR_VACANCY_RATIO",
    value=Fraction(50, 100),
    status=ParamStatus.PENDING,
    purpose="貧民保底暫定規則：本城貧民總職位數 × 比例，限制離城下限（不擋升級）",
    unit="比率（無因次）",
    source="docs/design/economy_v8.md §6, D4（暫定佔位）",
)

# === L2 階段：多城時間切分、海圖船隊與散商 AI 參數 ===

TICKS_PER_DAY: ConfigParam[int] = ConfigParam(
    name="TICKS_PER_DAY",
    value=24,
    status=ParamStatus.PENDING,
    purpose="每日切分之時段數（1 tick = 1 小時），航行與市場交易按 tick 進行，末 tick 執行每日結算",
    unit="tick / 天",
    source="docs/design/economy_v8.md §3.1（待定，預設佔位 24）",
)

PORT_MIN_STAY_TICKS: ConfigParam[int] = ConfigParam(
    name="PORT_MIN_STAY_TICKS",
    value=0,
    status=ParamStatus.PENDING,
    purpose="船隊靠港後須停留的最少時段數（0 表示靠港當 tick 完成交易後即可出航）",
    unit="tick",
    source="docs/design/economy_v8.md §3.1（待定，預設佔位 0）",
)

MIN_VOYAGE_TICKS: ConfigParam[int] = ConfigParam(
    name="MIN_VOYAGE_TICKS",
    value=1,
    status=ParamStatus.SPEC_FIXED,
    purpose="任何跨城航行之最短耗時下限（出航後自下一 tick 推進，防止同 tick 瞬間跨海）",
    unit="tick",
    source="docs/design/economy_v8.md §3.1, §7.2（規格已定）",
)

DEFAULT_GOOD_CARGO_SPACE: ConfigParam[Fraction] = ConfigParam(
    name="DEFAULT_GOOD_CARGO_SPACE",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="各貨物預設單位佔艙空間係數（L2 預設皆佔位 1，日後可依貨種體積重量調整）",
    unit="艙位 / 貨物主單位",
    source="docs/design/economy_v8.md §7.2（待定，預設佔位 1）",
)

DEFAULT_SHIP_SPEED_CELLS_PER_TICK: ConfigParam[Fraction] = ConfigParam(
    name="DEFAULT_SHIP_SPEED_CELLS_PER_TICK",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="預設測試船型每 tick 航行格數（船隊航速取隊內最慢船）",
    unit="格 / tick",
    source="docs/design/economy_v8.md §7.2（待定佔位）",
)

DEFAULT_SHIP_CARGO_CAPACITY: ConfigParam[Fraction] = ConfigParam(
    name="DEFAULT_SHIP_CARGO_CAPACITY",
    value=Fraction(200, 1),
    status=ParamStatus.PENDING,
    purpose="預設測試船型單船貨艙容量（隊內各船容量加總為共用混裝總貨艙）",
    unit="艙位",
    source="docs/design/economy_v8.md §7.2（待定佔位）",
)

DEFAULT_SHIP_CREW_WAGE_PER_DAY: ConfigParam[Fraction] = ConfigParam(
    name="DEFAULT_SHIP_CREW_WAGE_PER_DAY",
    value=Fraction(20, 1),
    status=ParamStatus.PENDING,
    purpose="預設測試船型每日船員薪資（每日結算由船隊業主錢包扣除並匯入火星池，被動支出）",
    unit="貨幣主單位 / 船 / 天",
    source="docs/design/economy_v8.md §4.2（待定佔位）",
)

DEFAULT_ROUTE_SEGMENT_CELLS: ConfigParam[Fraction] = ConfigParam(
    name="DEFAULT_ROUTE_SEGMENT_CELLS",
    value=Fraction(24, 1),
    status=ParamStatus.PENDING,
    purpose="預設測試海圖單段航道格數（未來將參考史料與每日 24 tick 換算設定）",
    unit="格",
    source="docs/design/economy_v8.md §7.1（待定佔位）",
)

TRADER_ALLOW_NEGATIVE_BUY: ConfigParam[bool] = ConfigParam(
    name="TRADER_ALLOW_NEGATIVE_BUY",
    value=False,
    status=ParamStatus.PENDING,
    purpose="測試開關：是否允許散商主動買貨錢包透支（L2 診斷供需時可開啟，正式平衡與 L1 維持關閉）",
    unit="布林開關",
    source="docs/design/economy_v8.md §1, §4.1（測試開關，待定佔位）",
)

TRADER_MIN_DISPATCH_PROFIT: ConfigParam[Fraction] = ConfigParam(
    name="TRADER_MIN_DISPATCH_PROFIT",
    value=Fraction(1, 1),
    status=ParamStatus.PENDING,
    purpose="散商出航最低預期淨利潤絕對門檻（扣雙向貿易稅後，不強制綁定固定船員日薪）",
    unit="貨幣主單位 / 趟",
    source="docs/design/economy_v8.md §7.3（待定佔位）",
)

TRADER_MIN_DISPATCH_ROI: ConfigParam[Fraction] = ConfigParam(
    name="TRADER_MIN_DISPATCH_ROI",
    value=Fraction(1, 100),
    status=ParamStatus.PENDING,
    purpose="散商出航最低預期投資報酬率門檻（預期淨利潤 ÷ 買入總支出）",
    unit="比率（無因次）",
    source="docs/design/economy_v8.md §7.3（待定佔位）",
)

TRADER_IDLE_RECHECK_TICKS: ConfigParam[int] = ConfigParam(
    name="TRADER_IDLE_RECHECK_TICKS",
    value=6,
    status=ParamStatus.PENDING,
    purpose="散商空船找不到可行航線停港待機時，重新掃描全圖的冷卻間隔時段數",
    unit="tick",
    source="docs/design/economy_v8.md §7.3（待定佔位）",
)

TRADER_HOP_DISCOUNT_STEP: ConfigParam[Fraction] = ConfigParam(
    name="TRADER_HOP_DISCOUNT_STEP",
    value=Fraction(5, 100),
    status=ParamStatus.PENDING,
    purpose="7A 到港未賣完剩貨每多經過 1 站之漸進讓價降幅比例",
    unit="比率 / 站",
    source="docs/design/economy_v8.md §7.3（待定佔位）",
)

TRADER_MIN_DISCOUNT_FLOOR_RATIO: ConfigParam[Fraction] = ConfigParam(
    name="TRADER_MIN_DISCOUNT_FLOOR_RATIO",
    value=Fraction(50, 100),
    status=ParamStatus.PENDING,
    purpose="7A 漸進讓價時允許折讓之最低成本底線係數（相對含稅平均成本）",
    unit="比率（無因次）",
    source="docs/design/economy_v8.md §7.3（待定佔位）",
)

TRADER_MAX_CARGO_HOPS: ConfigParam[int] = ConfigParam(
    name="TRADER_MAX_CARGO_HOPS",
    value=3,
    status=ParamStatus.PENDING,
    purpose="7A 強制斬倉觸發條件之一：單批在船剩貨經過之最大跳港站數上限",
    unit="站",
    source="docs/design/economy_v8.md §7.3（待定佔位）",
)

TRADER_MAX_CARGO_HOLD_TICKS: ConfigParam[int] = ConfigParam(
    name="TRADER_MAX_CARGO_HOLD_TICKS",
    value=336,
    status=ParamStatus.PENDING,
    purpose="7A 強制斬倉觸發條件之一：單批在船剩貨最長持有時段數上限（佔位 14 天×24 tick）",
    unit="tick",
    source="docs/design/economy_v8.md §7.3（待定佔位）",
)

TRADER_INITIAL_STAGGER_MAX_TICKS: ConfigParam[int] = ConfigParam(
    name="TRADER_INITIAL_STAGGER_MAX_TICKS",
    value=24,
    status=ParamStatus.PENDING,
    purpose="開局散商船隊首次交易與出航之隨機錯開最大時段數（0 表示關閉錯開，預設 24 表示第 1 天內分時段開張）",
    unit="tick",
    source="docs/design/economy_v8.md §7.3（開局防同刻撞車，待定佔位）",
)

TRADER_INITIAL_STAGGER_SEED: ConfigParam[int] = ConfigParam(
    name="TRADER_INITIAL_STAGGER_SEED",
    value=42,
    status=ParamStatus.PENDING,
    purpose="開局散商船隊首次出航錯開使用之確定性隨機種子（同種子可 100% 重現）",
    unit="無因次整數種子",
    source="docs/design/economy_v8.md §7.3（開局防同刻撞車，待定佔位）",
)

TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER: ConfigParam[Fraction] = ConfigParam(
    name="TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER",
    value=Fraction(5, 4),
    status=ParamStatus.PENDING,
    purpose="依診斷模式資金最低谷推算散商實盤安全啟動本金時之安全邊際倍率（1.25 倍）",
    unit="倍率（無因次）",
    source="docs/design/economy_v8.md §4.1, §9（本金建議公式，待定佔位）",
)

TRADER_STARTUP_CAPITAL_MIN_WHOLE: ConfigParam[int] = ConfigParam(
    name="TRADER_STARTUP_CAPITAL_MIN_WHOLE",
    value=5000,
    status=ParamStatus.PENDING,
    purpose="推算散商實盤安全啟動本金之最低保底金額",
    unit="貨幣主單位",
    source="docs/design/economy_v8.md §4.1, §9（本金建議公式，待定佔位）",
)

TRADER_STARTUP_CAPITAL_ROUND_STEP_WHOLE: ConfigParam[int] = ConfigParam(
    name="TRADER_STARTUP_CAPITAL_ROUND_STEP_WHOLE",
    value=500,
    status=ParamStatus.PENDING,
    purpose="推算散商實盤安全啟動本金時向上取整之級距單位",
    unit="貨幣主單位",
    source="docs/design/economy_v8.md §4.1, §9（本金建議公式，待定佔位）",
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
    SATISFACTION_MAX,
    SATISFACTION_BASE_CAP,
    SATISFACTION_MIGRATION_THRESHOLD,
    SATISFACTION_LEAVE_THRESHOLD,
    SATISFACTION_RICH_DEMOTE_THRESHOLD,
    SATISFACTION_RISE_STEP,
    SATISFACTION_FALL_STEP,
    SATISFACTION_SHORTAGE_MIN_SPEED_RATIO,
    DAILY_UPGRADE_RATE_CAP,
    DAILY_UNEMPLOYED_DEMOTE_RATIO,
    MIGRATION_SPEED_PER_POINT,
    UNEMPLOYED_POOR_MIGRATION_THRESHOLD,
    LEAVE_SPEED_PER_POINT,
    RICH_DEMOTE_SPEED_PER_POINT,
    POOR_FLOOR_VACANCY_RATIO,
    TICKS_PER_DAY,
    PORT_MIN_STAY_TICKS,
    MIN_VOYAGE_TICKS,
    DEFAULT_GOOD_CARGO_SPACE,
    DEFAULT_SHIP_SPEED_CELLS_PER_TICK,
    DEFAULT_SHIP_CARGO_CAPACITY,
    DEFAULT_SHIP_CREW_WAGE_PER_DAY,
    DEFAULT_ROUTE_SEGMENT_CELLS,
    TRADER_ALLOW_NEGATIVE_BUY,
    TRADER_MIN_DISPATCH_PROFIT,
    TRADER_MIN_DISPATCH_ROI,
    TRADER_IDLE_RECHECK_TICKS,
    TRADER_HOP_DISCOUNT_STEP,
    TRADER_MIN_DISCOUNT_FLOOR_RATIO,
    TRADER_MAX_CARGO_HOPS,
    TRADER_MAX_CARGO_HOLD_TICKS,
    TRADER_INITIAL_STAGGER_MAX_TICKS,
    TRADER_INITIAL_STAGGER_SEED,
    TRADER_STARTUP_CAPITAL_SAFETY_MULTIPLIER,
    TRADER_STARTUP_CAPITAL_MIN_WHOLE,
    TRADER_STARTUP_CAPITAL_ROUND_STEP_WHOLE,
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
