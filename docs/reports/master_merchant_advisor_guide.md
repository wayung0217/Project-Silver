# 《白銀世紀》大商賈模組（B-1 跨城情報顧問）完整運作指南

> **核心檔案與關聯模組**
> - **顧問大腦核心**：`src/silver_sim/merchant_advisor.py`（共 `242` 行，純函數、無狀態、零副作用）
> - **主要呼叫端**：`src/silver_sim/city_expansion.py`（`CityExpansionEngine`，負責城市 D1 動態擴建與業主分檔調產）
> - **情報來源介面**：`src/silver_sim/broker_intel.py`（`BrokerIntelNetwork`，對大商賈提供 `MarketIntelProvider` 本港牙行原生快照）
> - **參數集中設定**：`data/economy_rules.json`（`city_expansion` 區段）
> - **規格依據**：`docs/design/economy_v10.md` §8.5（含 L4A 牙行銜接與小樣本保護）

---

## 一、設計背景：為什麼需要「大商賈模組」？

### 1.1 早期只看「單一城市本地帳本」的盲點
在 L3B 開發初期（v1～v2），城市的工坊擴建與減產封存完全只憑**本城自己的倉庫庫存、價格燈號與近 14 天帳面盈虧**做決定。這在多城跨海貿易網路下，立刻引發兩大結構誤判：

1. **「缺船卡運」誤殺產區（高頻乒乓震盪）**：
   產地城（例如釜山產米／麻、會安產米／茶）工坊每天穩定產出，但當某段時間商船跑去別線、沒人來拉貨時，本地倉庫便堆積滿倉、價格跌入 4 級地板價（`BAND_4_GLUT`）且帳面連日虧損——其實遠方銷地港口正缺這項貨缺得要命。舊邏輯會誤以為「全天下過剩」而把產地工坊封存；結果不久外港缺貨飆上天花板、商船終於趕來搶貨、產地瞬間又被抽空、於是急忙重啟工坊。實證數據顯示：未接入大商賈的 **L3B v1 出現了高達 `968` 次工坊封存／重啟乒乓**，即使加上五道防呆的 **L3B v2 仍有 `224` 次乒乓**（見 `docs/reports/l3b_verification.md`）。
2. **無視外港產區爆倉的盲目擴廠**：
   相反地，某城也許只是短期卡運或價格微緊，別座特產產地其實已經嚴重爆倉；若只看本地短暫高價就蓋新廠，新廠蓋好後立刻產能過剩賠錢。

### 1.2 解方：抽離出「跨城過濾 × 產銷交叉」無狀態大腦
於 **L3B v3（提交 `4102c69`）** 正式將跨城判斷邏輯抽離為獨立的 **`merchant_advisor.py`（B-1 大商賈跨城情報顧問）**。它的核心設計哲學有三點：
1. **極簡紀律**：不管理倉庫、不保留歷史狀態、不直接下指令蓋廠，只負責把「雜亂的跨港快照」消化成結構化的 **「銷地端 × 產地端交叉視圖（`ExternalGoodView`）」** 與 **「四象限市場診斷（`MarketQuadrant`）」**。
2. **一腦雙用（城市 AI × 未來玩家參謀）**：程式碼不綁定「NPC 城市」，任何決策者（城市市長、未來的玩家多城商業帝國、或經營分析介面）把自身已知的外港快照送進去，都能得到完全一致的投資與調產建議。
3. **成效驗證**：L3B v3 接上大商賈模組後，5 年實盤乒乓次數從 v2 的 **`224` 次驟降至 `5` 次**，並在最終 L3B v7 5 年 3 種子與 12 年長跑全數穩定運作。

### 1.3 L4A 牙行時代的無縫銜接（`economy_v10.md` §8.5）
當世界從 L3B 的「全圖即時行情」切換為 L4A 的「F2 牙行延遲情報」後，大商賈核心模組的運算公式沒有推翻重寫，只在情報入口加上兩條嚴格紀律：
- **只看本港牙行原生快照**：在 `BrokerIntelNetwork` 中，大商賈顧問透過 `MarketIntelProvider.get_all_city_intel` 取得 snapshots，嚴格**只讀取「本城即時市場 ＋ 本港牙行情報簿實質收到的外港原生未回歸快照」**（不偷看散商私人情報簿，亦不塞入未知港預設假資料）。
- **新增小樣本保護門檻**：防止邊陲港剛開局或長期失聯、只拿到 1～2 座外港快照時就偏聽誤判。只有新鮮外部銷地樣本 `>= 3` 城、產地樣本 `>= 2` 城時才採信外部訊號，樣本不足就靜默退回保守的本地供需判斷。

---

## 二、模組內部結構（僅 242 行的純函數設計）

`src/silver_sim/merchant_advisor.py` 沒有任何類別實例狀態或資料庫，全部由 3 個資料型別與 4 個純函數組成：

| 元件名稱 | 類型 | 職責說明 |
| :--- | :--- | :--- |
| `MerchantAdvisorConfig` | 不可變設定檔 | 集中承載 `12` 個判讀門檻（由 `CityExpansionConfig.to_merchant_advisor_config()` 自 `data/economy_rules.json` 轉入）。 |
| `ExternalGoodView` | 不可變結構摘要 | 單一貨物在新鮮外港的「銷地側（幾港消費、幾港缺貨、需求加權均價、是否缺貨）」與「產地側（幾座特產產地、幾座 4 級爆倉、是否全體 0 級斷供）」統計。 |
| `MarketQuadrant` | 五態列舉 | 統一市況判定：`TRUE_TIGHT`（真緊缺）、`SHIPPING_BOTTLENECK`（缺船卡運）、`TRUE_GLUT`（全區真過剩）、`INPUT_DISTRESS`（上游斷血）、`EQUILIBRIUM`（平穩觀望）。 |
| `filter_fresh_external_intels` | 純函數 | 步驟 1：過濾外港快照（排除本城、同城只留最新 `observed_tick`、逾 `intel_max_age_days` 作廢）。 |
| `analyze_external_good_view` | 純函數 | 步驟 2：產出單一貨物的 `ExternalGoodView`（含小樣本防呆門檻檢核）。 |
| `classify_good_quadrant` | 純函數 | 步驟 3：綜合本地燈號／爆倉天數／斷料旗標與 `ExternalGoodView`，吐出 `MarketQuadrant`。 |
| `compute_expansion_priority_score` | 純函數 | 步驟 4：多種特產同時想擴廠時，算出「本地價熱度 ＋ 外港銷地缺貨加權」優先評分以排定先後。 |

---

## 三、什麼時候會呼叫？（精確執行時序與低頻高效設計）

大商賈模組**不是每小時（tick）跑一次**，而是設計在極低頻、交錯排程的日結算環節，這也是它運算極輕的關鍵原因：

```text
每日最後一個 tick（tick_in_day == 24）
 └─ MultiCityWorld._run_world_daily_settlement(day_index)
     ├─ 步驟 1～8：各城鎖價、配給、工坊生產、人口流動、工地推進
     └─ 步驟 9：CityExpansionEngine.on_daily_settlement_step9(...)   <-- [計時探針: day_d1_city_expansion]
         ├─ [每天都跑，對全 16 城] _record_daily_city_observations(...)
         │    只記錄近 14 天損益、價格、燈號、庫存歷史，【不呼叫大商賈】
         │
         └─ [每 7 天交錯輪到：平均每天僅 2～3 座到期城]
              if (day_index - 1) % 7 == city_phases[cid]:
                ├─ 1. 拉取本港牙行原生快照（全城只拉 1 次）
                ├─ 2. filter_fresh_external_intels(...)        （全城只過濾 1 次）
                ├─ 3. 對本城追蹤貨物／特產／原料各呼叫 1 次
                │     analyze_external_good_view(...) -> ext_views 字典（供下方共享）
                ├─ 步驟 9.1：減產／封存 -> 呼叫 classify_good_quadrant(...)
                ├─ 步驟 9.2：升檔／重啟 -> 讀取 ext_views[gid]
                ├─ 步驟 9.3：蓋住宅     -> 只看人口床位，【不呼叫大商賈】
                └─ 步驟 9.4：蓋新工坊   -> 讀取 ext_views[gid/inp] ＋ compute_expansion_priority_score(...)
```

### 呼叫頻率與效能實測特徵
1. **開局交錯均攤**：`CityExpansionEngine.initialize_phases` 在開局將 16 座城市確定性打亂並均分至 `decision_interval_days = 7` 天相位（`0～6`），避免全部城市在同一天集體開工或減產造成市場共振。
2. **單城批次重用**：每座到期城市在當次週檢內，先算出整張 `ext_views` 對照表，直接交給 `9.1 / 9.2 / 9.4` 三個階段共享，絕不在迴圈內重複掃描外港快照。
3. **極低 CPU 負擔（已實測）**：整個 `day_d1_city_expansion`（含大商賈全部判定與蓋屋建廠邏輯）在 **5 年快取版僅耗時 `46.11` 秒（均速 `25.6 ms/天`，佔總運算 `3.5%`）**；在 **12 年極限長跑（`4,080` 座工坊）也僅佔 `3.5%`**（第 1 年 `23.0 ms/天` → 第 12 年 `70.5 ms/天`）。

---

## 四、怎麼用？大商賈四步驟推論與三大業務場景詳解

### 4.1 四步驟推論公式

#### 第一步：情報過濾（`filter_fresh_external_intels`）
- 剔除 `intel.city_id == 本城`；
- 剔除未來時間戳或年齡超過 `max_age_ticks = 30 × 24 = 720` ticks（`30` 天）的過期快照；
- 同一個外港若有多份快照，嚴格只保留 `observed_tick` 最大者；若為即時提供者（`RealtimeMarketIntelProvider`）且同一批有到期城，甚至會共享快照避免重複擷取。

#### 第二步：銷地 × 產地雙向統計（`analyze_external_good_view`）
對每種貨物 `gid`，遍歷過濾後的新鮮外港快照：
- **銷地端統計（凡 `ext.true_consumption_of(gid) > 0` 之城市）**：
  - 累積樣本港數 `consumer_ports`；
  - 累積「亮 `0` 級（嚴重缺貨）或 `1` 級（供不應求）燈號」港數 `consumer_shortage_ports`；
  - 計算以「該外港真實日耗」為權重的加權平均市價 `consumer_weighted_avg_price`。
  - **判定外港銷地缺貨 (`consumer_is_shortage = True`)**：
    必須先通過小樣本門檻 `consumer_ports >= 3` 且總權重 `> 0`，再滿足下列任一條件：
    1. `外港需求加權均價 >= 基準價 × 1.05`（`high_price_ratio_of_base`）；或
    2. `外港缺貨港佔比 >= 25%`（`external_shortage_port_ratio`）。
- **產地端統計（凡 `ext.is_specialty(gid) == True` 之特產產地）**：
  - 累積樣本產地數 `producer_ports`；
  - 分別統計亮 `4` 級嚴重過剩（`producer_glut_ports`）與亮 `0` 級嚴重缺貨（`producer_band0_ports`）產地數。
  - **判定產地普遍爆倉 (`producer_is_glutted = True`)**：需滿足 `producer_ports >= 2` 且 `4 級產地佔比 >= 50%`（`external_producer_glut_port_ratio`）。
  - **判定上游產地全數斷供 (`producer_all_band0_critical = True`)**：需滿足 `producer_ports >= 2` 且所有已知產地全亮 `0` 級紅燈。

#### 第三步：四象限歸類（`classify_good_quadrant`）
結合本地狀態與第二步的 `ext_view`，依嚴格優先序回傳五選一結果：
1. 若 `severe_distress == True` → **`INPUT_DISTRESS`（上游斷血）**
2. 若本地燈號為 `BAND_4_GLUT`（嚴重過剩）：
   - 若 `ext_view.consumer_is_shortage == True` 且 本地未達極端爆倉（庫存 `<= 90` 天）→ **`SHIPPING_BOTTLENECK`（缺船卡運：不是過剩，只是沒船運出去！）**
   - 否則 → **`TRUE_GLUT`（全區真過剩）**
3. 若本地燈號為 `BAND_3_SURPLUS`（偏多），且 `ext_view.consumer_is_shortage == True` 且未極端爆倉 → **`SHIPPING_BOTTLENECK`**
4. 若本地符合緊缺條件（`local_tight_ok`），或（`ext_view.consumer_is_shortage and not ext_view.producer_is_glutted`）→ **`TRUE_TIGHT`（真緊缺）**
5. 其餘 → **`EQUILIBRIUM`（平穩觀望）**

#### 第四步：多特產擴廠優先權重（`compute_expansion_priority_score`）
當一座城市同時有多項特產都通過擴建審核，但勞力／現金／名額有限時，排序分數計算如下：
- `基本本地熱度 = 本城近 14 天平均市價 ÷ 基準價`
- `外部需求加分 = (若 ext_view.consumer_is_shortage 且 not ext_view.producer_is_glutted) 則加 0.15 × (1 + 外港缺貨港佔比)，否則為 0`
- `最終優先分數 = 基本本地熱度 + 外部需求加分`（由高到低排，同分依 `good_id` 字典序保證跨平台確定性）。

---

### 4.2 實際在 `CityExpansionEngine` 中的三大應用場景

#### 場景 A：步驟 9.1 — 工坊 `20%` 減產與封存（`_run_step9_1_capacity_step_down`）
以「同城 × 同業主 × 同種產出貨物」為群組，保護真正有用的產區不被短暫卡運錯殺：
- **軌道 ④ 嚴重失血止血（僅限需原料之二、三級加工廠）**：過 `14` 天保護期後，若近 `14` 天內累計有 `>= 10` 天「零產出卻空發工資」或「以基準價重算原料後毛利率 `< -30%`」，**直接降至 `0%` 封存**，不看外港（此軌優先保命止血）。
- **軌道 ③ 溫和滯銷減產（一～三級適用）**：須過 `56` 天開張保護期、`21` 天冷卻期、近 `14` 天虧損 `>= 10` 天且連續 `14` 天亮 `4` 級過剩燈，最後**必須呼叫大商賈 `classify_good_quadrant`**：
  - 只有確認屬於 **`TRUE_GLUT`**（全區真過剩，或是庫存已超過 `90` 天極端堆倉）時，才溫和調降 **1 檔（`-20%`）**；
  - 若大商賈診斷為 **`SHIPPING_BOTTLENECK`**（外港其實缺貨），則**直接放行跳過減產**，保住外銷供貨產能。

#### 場景 B：步驟 9.2 — 工坊 `20%` 升檔與免費重啟（`_run_step9_2_capacity_step_up`）
- 群組通過冷卻（一般 `21` 天；若「零產出 0% 之無原料一級農礦遇 0 級紅燈」或「正在減產 `20～80%` 中遇 `0/1` 級缺貨」則縮短為 `7` 天急醒）、確認加工原料備妥至少 `2` 天、保守毛利達標（`>= 15%`）後，大商賈介入決定「庫存門檻」：
  - 一般標準：須本地倉庫已去化至 **`<= 15` 天**（`reopen_local_max_stock_days`）才准升檔；
  - **外銷預先備貨通道**：若大商賈判定 `ext_view.consumer_is_shortage and not ext_view.producer_is_glutted`（外港缺貨且他處產地未爆倉），放寬至只要本地庫存 **`<= 22` 天**（`reopen_export_max_stock_days`）就能提前升檔備貨等待商船來搬。

#### 場景 C：步驟 9.4 — 核准擴建新工坊（`_run_step9_4_workshop_expansion`）
對本城每一項 `specialty_goods` 進行嚴格審查：
1. **群組前置紀律**：同貨既有廠必須已復滿 `100%` 產能、沒有同貨正在施工中、無視對手純卡料空殼（但若對手正式進入 `BUILDING` 施工且本地非 `0/1` 級缺貨時會禮讓不重複蓋）、滿足擴廠冷卻（一般 `14` 天；若亮 `0/1` 級且市價 `>= 1.15 × 基準價` 的滾燙急缺縮為 `7` 天），且既有廠在職率 `>= 80%` 並近 14 天合計不虧損。
2. **大商賈雙軌擴張閘門**：
   - **既有廠加蓋（`>= 1 → N+1`）**：必須本地自己先親眼見緊（近 14 天均價 `>= 1.05 × 基準`、超過一半天數亮 `0/1` 級、或庫存 `<= 15` 天且淨減兼價格 `>= 基準`）；同時若大商賈回報 `ext_view.producer_is_glutted == True`（其他產地已廣泛 4 級爆倉），則**禁止擴建**（除非本城自己已經亮 `0/1` 級急缺）。
   - **無中生有開荒（`0 → 1`）**：須先過開局 `35` 天海運貿易暖機（本地若亮 `0/1` 級可免等）；除了本地見緊外，只要大商賈判定 `ext_view.consumer_is_shortage and not ext_view.producer_is_glutted` 且假設加入 1 座滿編新廠後預估本地庫存不超過 `22` 天（`export_local_max_stock_days`），就能靠外港需求啟動新產業。
3. **上游原料防斷供（`ext_views[inp_gid]`）**：逐項檢查生產該貨物所需的每種原料：若任一原料本城已亮 `0` 級紅燈，**或**大商賈透過 `ext_views[inp_gid]` 發現 `producer_all_band0_critical == True`（所有已知原料產地全都嚴重缺貨，除非本城原料庫存反而充裕亮 3/4 級），直接踩煞車否決蓋新加工廠。
4. **保守毛利＋優先排序＋勞力／錢包閘門**：以 `max(本地現價, 基準價)` 保守計價原料並計入滿編工資後，毛利率須 `>= 15%`（`min_expansion_margin_ratio`）；通過後交給 `compute_expansion_priority_score` 排序，最後逐項審核失業勞力／可預期移民升級人數與城庫 `20,000` 元安全預備金才正式動工。

---

## 五、大商賈核心參數集中一覽（`data/economy_rules.json`）

| 參數名稱 | 目前值 | 單位 | 用途與來源說明 |
| :--- | :--- | :--- | :--- |
| `decision_interval_days` | `7` | 天 | 各城 D1 週檢與大商賈觸發間隔（16 城交錯均攤） |
| `intel_max_age_days` | `30` | 天 | 跨城情報最大有效年齡，超過即由 `filter_fresh_external_intels` 剔除 |
| `min_external_consumer_ports` | `3` | 城 | L4A 新增：採信外港銷地需求訊號前所需的最少新鮮銷地樣本數 |
| `min_external_producer_ports` | `2` | 城 | L4A 新增：採信外港產地過剩／斷供訊號前所需的最少新鮮產地樣本數 |
| `high_price_ratio_of_base` | `"1.05"` | 倍率 | 本地或外港加權均價達緊缺的高價門檻 |
| `hot_shortage_price_ratio_of_base` | `"1.15"` | 倍率 | 本地亮 0/1 級且價達此倍率視為滾燙急缺（冷卻縮為 `7` 天） |
| `local_shortage_band_day_ratio` | `"0.50"` | 比例 | 近 14 天中 0/1 級缺貨天數佔比大於此值視為本地見緊 |
| `local_tight_stock_days` | `"15"` | 天 | 本地庫存 `<=` 此天數＋淨減少＋高於基準價時視為本地見緊（同時用於一般重啟去化線） |
| `export_local_max_stock_days` | `"22"` | 天 | `0→1` 靠外港缺貨開荒時之本地最大庫存天數門檻（同 `reopen_export_max_stock_days`） |
| `external_shortage_port_ratio` | `"0.25"` | 比例 | 新鮮外港銷地中亮 0/1 級燈佔比達 `25%` 即認定外港缺貨 |
| `external_producer_glut_port_ratio` | `"0.50"` | 比例 | 新鮮外港產地中亮 4 級燈佔比達 `50%` 即認定產地普遍爆倉 |
| `external_priority_bonus_weight` | `"0.15"` | 權重 | 外銷需求對多特產擴廠優先分數的加成權重 |
| `mothball_extreme_glut_stock_days` | `"90"` | 天 | 本地庫存超過 `90` 天強制視為極端過剩，即使缺船護航也不免減產 |
| `min_expansion_margin_ratio` | `"0.15"` | 比例 | 擴廠與重啟之最低保守毛利率門檻 |
| `startup_zero_to_one_warmup_days` | `35` | 天 | `0→1` 開荒等待開局海運暖機的最少天數（本地 0/1 級急缺可豁免） |
| `workshop_capacity_band_step` | `"0.20"` | 檔位 | 同城同業主同貨工坊每次升／降檔之統一產能階梯（`20%`） |

---

*附註：本指南所載全部結構與數值均核對自 `L4A-Broker-Intel` 分支（提交 `bb39dd1`）現行實作與 `docs/reports/l3b_verification.md`；不涉及 L4B／L4C 或玩家 UI 實作臆測。*
