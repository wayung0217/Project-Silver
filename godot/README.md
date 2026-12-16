# 《白銀世紀》Godot 4 移植專案（`godot/`）

## 鎖定版本
- **Godot `4.8-stable`（Standard，非 .NET）**。版號集中定義於 `.github/workflows/godot-ci.yml` 的 `GODOT_VERSION`。
- 官方下載：`https://github.com/godotengine/godot-builds/releases/tag/4.8-stable`（Windows 請下載 `Godot_v4.8-stable_win64.exe.zip`）。
- 本機驗證輸出：`4.8.stable.official.6b1d9928d`。
- 禁止把 Godot 執行檔放進倉庫。

## 語法護欄（Godot 4.8）
- 註解一律使用 `#` 或 `##`；禁止以孤立字串充當 docstring／註解。
- 禁止腳本繼承自身檔案內的 inner class。
- 核心經濟邏輯禁止 `float`；JSON 整數以 64-bit `int` 解析，小數用十進位字串。

## 目錄規範
```
godot/
  project.godot          # 基準 1920x1080、stretch=canvas_items、aspect=expand
  core/io/repo_paths.gd  # 免 Symlink 的跨平台路徑解析
  core/io/strict_json.gd # 嚴格 JSON（int64、禁裸浮點）
  tests/golden_runner.gd # Headless 黃金比對器
  tests/golden/          # 由 scripts/gen_godot_golden.py 產出的黃金檔
```
- 世界資料只有倉庫根目錄 `data/*.json` 一份。**禁止**提交 `godot/data` symlink。
- `repo_paths.gd`：先找 `res://data/...`（匯出打包用），找不到才由 `res://` 往上定位倉庫根目錄。
- `godot/data/` 與 `godot/.godot/` 已列入 `.gitignore`；匯出腳本日後才暫時複製 `data/` 並做 SHA-256 校驗。

## 本機執行
```
GODOT="$(scripts/ensure_godot.sh)"   # 自動下載並快取鎖定版 Godot 於 ~/.cache（或 /tmp），輸出執行檔路徑；不進 Git
python3 scripts/gen_godot_golden.py --check
"$GODOT" --headless --path godot --script res://tests/golden_runner.gd
```

## M1 數值核心（`core/num/`、`core/world/`）
- `int128_math.gd`：128-bit 安全 `mul_div_floor/ceil`、`div_floor/ceil`（與 Python `//` 捨入一致）；溢位／除以 0 設定 `last_error`，不悄悄繞回。不支援除數為 int64 最小值。
- `int_frac.gd`：`IntFrac` = `PackedInt64Array [分子, 分母]`（禁用 `Vector2i`，它只有 32-bit）。
- `fixed_point.gd`：純 int raw ＋ 靜態函式；`MoneyRounding`、`precision` 載入校驗、十進位字串嚴格解析。
- `sea_chart.gd`：確定性最短航路、`compute_voyage_ticks`、逐 tick 航程推進。
- 黃金檔由 `scripts/gen_godot_golden.py`（`scripts/godot_golden_m1.py`）以 Python 核心為 Oracle 產生。

## M2 經濟 Layer 1（`core/economy/`、`core/num/big_int.gd`）
- `ledger.gd`：9 種帳戶、11 類金錢流向白名單、ACTIVE／PASSIVE 餘額檢核、`transfer_atomic` 全有或全無、方案 A2 滾動封存（整段 `slice()`＋O(1) 游標）、守恆檢核。帳戶以「索引」存取（平行 `PackedInt64Array`，零物件分錄）。
- `pricing.gd`：五段燈號價格曲線、點價與梯形積分（以 `big_int.gd` 精確任意精度整數計算，不經浮點）、每日消耗量與價格參考規模。
- `warehouse.gd`／`warehouse_registry.gd`：倉庫槽位 `[庫存, 業務總成本, 會計帳面成本]`、出庫向下取整、批次槽位讀寫。
- `big_int.gd`：任意精度有號整數（因 `trade_value` 實測約 106 位元，超過 128-bit 中間值）。
- 黃金檔 `m2_ledger.json`、`m2_pricing.json`、`m2_warehouse.json` 由 `scripts/godot_golden_m2.py` 產生（緊湊格式），比對器為 `tests/m2_suites.gd`。

## M3A 經濟與船運 Layer 2（`core/economy/`、`core/shipping/`）
- `market.gd`（`CityMarket`）：雙價市場拉桿價格曲線積分、`city_trade_tax_share` 城政拆帳與 `0 raw` 零元轉帳略過、雙成本桶寫入、造船與施工免稅直購，以及無狀態 `accounting_events` 輸出。
- `settlement.gd`（`Settlement`）：Steps 0–6 單城每日結算、四帳模式下 `CITY_LORD` 按鎖定市價現金買料／賣成品、方案 A 定額地租 `LAND_RENT`（空屋／封存照繳、PASSIVE 護欄）、同配方工坊依 `workshop_id` 順序逐座整數扣帳、雙重守恆檢查與 `SettlementReport`。
- `harbor_lighterage.gd`（`HarborLighterage`）：港口水深分級、深吃水船靠淺港駁船費（PASSIVE 進 `LIGHTERAGE`、免稅）與 `+8` 小時延遲；採標準化船隊字典與 `fleet_timing_update` 回傳合約，不修改傳入船隊字典且不依賴 `fleet.gd`。
- `hull_repair.gd`（`HullRepair`）與 `hull_repair_manager.gd`（`HullRepairManager`）：靠港自然損耗（保底 10%）、三段健康降速與紅燈禁航、連續三段積分防拆單工期、修船費計算與 `DOCKYARD` 分流、常規周轉金保護與紅線 40% 保底急救；`create(4 args)` 不保留內部事件佇列，有修船時直接於結果字典回傳 `accounting_events` 與 `fleet_update`。
- 統一會計事件合約：`accounting_events` 為無狀態陣列（`kind` 包含 `record_market_buy`、`record_market_sell`、`record_shipyard_direct_material_buy`、`record_construction_direct_material_buy`、`record_harbor_lighterage`、`record_ship_repair`，`revenue_transfers` 採扁平 3 元組 `[type_str, entity_id, raw]`）。
- 黃金檔 `m3a_market.json`、`m3a_settlement.json`、`m3a_lighterage.json`、`m3a_hull_repair.json` 由 `scripts/godot_golden_m3a*.py` 產生，比對器為 `tests/m3a_suites.gd`（`m3a_*_suite.gd`）。

## M3B 船隊、人口與商會顧問 Layer 2–3（`core/num/`、`core/economy/`、`core/shipping/`）

- `godot/core/num/big_frac.gd`、`big_int.gd`：以純整數擴充約分有理數 `BigFrac`（含 64 位元快速路徑與銀行家／半進位捨入）及純整數開 `q` 次方根 `BigInt.nth_root_floor`，供人口與商會顧問共用。
- `godot/core/economy/pricing.gd`：擴充精確分數折點查詢（`band_bounds`、`band_at_days_big`、`eval_price_and_band_at_days_big`、`floor_price_big`）。
- `godot/core/shipping/cargo_hold.gd`、`godot/core/shipping/fleet.gd`：`CargoHold` 雙成本桶（業務含稅總成本與平行會計不含稅桶）與貨齡追蹤；`Fleet` / `FleetRegistry` 採雙帳戶鍵對接 M3A 駁船／修船更新，並實作屬性快取失效、`split_fleet` / `merge_fleets` 冷卻繼承防拆併與無狀態 `retire_fleets_for_reorg` 事件、以及 `add_ship_to_fleet` 原地加船不歸零損益。
- `godot/core/economy/population.gd`：階層共用滿意度與餘數滾存桶全面使用約分 `BigFrac`，對齊 `allocate_largest_remainder` 平手依建築 ID 字典序、5 步同日人口流動、三類滾存桶歸零條件與 P1 單調貧民保底。
- `godot/core/shipping/trader_advisor.gd`：100% 零 `float` 的 L2 無狀態商會戰略顧問，透過 `BigInt.nth_root_floor`（`POWER_ROOT_SCALE = 10^18`）精確計算任意有理數距離指數 $\alpha = p/q$ 並快取、採 `PortIntelSnapshot` 解耦情報介面、零寫死 `ship_type_id` 或貨名，完整移植 8 項開關、14 天踩坑記憶、5／10 天母港自救遲滯、1.20x 換線慣性、三段吃水派班與成對交換。
- 黃金檔 `m3b_fleet.json`、`m3b_population.json`、`m3b_trader_advisor.json` 由 `scripts/godot_golden_m3b.py`（彙整 `godot_golden_m3b_*.py`）產生，比對器為 `tests/m3b_suites.gd`（`m3b_*_suite.gd`）。

## M4A 急單、自動航線、城建與動態造船 Layer 4–5a（`core/economy/`、`core/shipping/`）

- `godot/core/economy/pricing.gd`（小幅增補 `clamped_days_knots_big` 供限價精確解析反解）、`godot/core/economy/buy_orders.gd`（`PortBuyOrderBook` 港口臨時收購急單簿、動態溢價與天花板夾制、0% 稅防同城套利硬護欄、住宅 `0`＞工坊 `1`＞造船 `2` 集中填滿優先序、`inspect_market_sell_display` 雙價快照與大數餘額截斷）。
- `godot/core/shipping/auto_route.gd`（玩家自動循環航線、五段折線 `BigFrac` 精確解析反解＋防溢位整數二分、統一賣貨可選回呼與 L4B 自動進塢修船對接）。
- `godot/core/economy/construction.gd`（住宅三圈土地配額 `100/60/40`、兩階段工地施工、安全底倉、四帳開／關雙態直購與步驟 4 當日鎖價免稅補料，回傳 `pulled_by_wh`＋無狀態 `accounting_events` 與 `construction_consumed`）。
- `godot/core/shipping/shipbuilding.gd`（三級船廠錨點、淺港／地域雙開關、`PENDING` 同 tick 手滑無損退單、`active_in_simulation` 動態分流軍械外包至 `MARS_POOL`、步驟 9.5 三重禮讓城建／新產出／底倉、14 天寬限每 7 天 `+0.15` 至 `2.00` 階梯追價先轉貨幣進位再夾制天花板、完工淨利分帳、`READY_FOR_PICKUP` 釋放槽位領船補齊 `min_crew` 與未開工分段退單沖帳）。
- 黃金檔 `m4a_buy_orders.json`、`m4a_auto_route.json`、`m4a_construction.json`、`m4a_shipbuilding.json` 由 `scripts/godot_golden_m4a.py`（彙整 `godot_golden_m4a_*.py`）產生，比對器為 `tests/m4a_suites.gd`（`m4a_*_suite.gd`）。

## M4B 跨城散商 AI 主決策 Layer 5b（`core/shipping/`）

- `godot/core/shipping/trader_intel.gd`（`TraderIntel`：`TraderAIConfig`、`FleetExpansionConfig`、`TraderAITelemetry`／`FleetTelemetry`、`CityMarketIntel` 五段市場＋急單合併／扣減自售快照、現地情報擷取與對接 M3B 商會顧問之 `to_advisor_port_snapshot`）。
- `godot/core/shipping/trader_route_planner.gd`（`TraderRoutePlanner`：雙端積分與 252 位元級 `BigFrac` 多貨混裝水位填充 `_waterfill_space_trajectory`、倉容／資金雙約束 `plan_trade_route`、純 `int64` 定點初篩 `fast_screen_route_int`、淺港駁船時間／費用感知、在途淨耗與同業主預留投射，以及純 64-bit 確定性雜湊／`BigFrac` 權重抽籤）。
- `godot/core/shipping/trader_ai.gd`（`TrampTraderAI`：100% 零 `float` 之跨城散商停港總決策 `handle_docked_trader_fleet`，涵蓋母港／自由散商情報隔離、`BigFrac` 14 天踩坑私帳記憶、L1 班輪 `O(1)` 派發與連虧熔斷、帳本游標增量掃描、4 道造船擴編護欄與 L4C 尋港／同港領船／14 天逾期導航、穩糧三工具獨立開關、母港跳數限制與強制兩跳返航、7A 漸進讓價／強制斬倉與紅線危船就地清倉、7B 兩段空船調度與順路載貨，並回傳無狀態 `accounting_events` 與 `shipbuilding_consumed_delta`）。
- 黃金檔 `m4b_trader_planner.json`、`m4b_trader_liner_expansion.json`、`m4b_trader_dispatch.json` 由 `scripts/godot_golden_m4b.py`（彙整 `godot_golden_m4b_*.py`）產生，比對器為 `tests/m4b_suites.gd`（`m4b_trader_*_suite.gd`）。

## M4C 會計、延遲情報與單城每日模擬閉環 Layer 6（`core/economy/`、`core/shipping/`）

- `godot/core/economy/accounting.gd`（`Accounting`：`PnLBucket` 與 `WorkshopGroupPnLBucket` `O(1)` 整數桶、統一無狀態事件分派器 `consume_events` 涵蓋全部 16+2 種入帳事件與 `SettlementReport`、工坊內部轉移價與比例計算全面採 `BigInt`／`BigFrac`、純整數金額／百分比文字格式化 `PureFormat`、外部現金總帳調節／船隊拆併歸檔／第 20 條硬紅線 `CITY_LORD` 工坊實業與住宅收租雙分部零誤差對帳驗算）。
- `godot/core/shipping/broker_intel.gd`（`BrokerIntel`：`PortBrokerLedger` ＋ `OwnerIntelBook` 雙層牙行延遲情報網、靠港／出航雙向同步與跨商零洩漏／禁 0-tick 跨海接力、30 天連續均值回歸採 `BigInt` 精確計算、未知港保底、全球急單即時曝光、可獨立開關之本港出港粉筆註記與完整對接 M4B `intel_provider` 協定）。
- `godot/core/economy/merchant_advisor.gd`（`MerchantAdvisor`：B-1 大商賈跨港交叉情報顧問、嚴格過濾本港牙行 30 天內未回歸原始快照、小樣本防呆 `3` 銷地／`2` 產地門檻、`BigFrac` 跨港加權均價與五象限擴編優先分排序）。
- `godot/core/economy/simulation.gd`（`SingleCitySimulation`：1:1 移植單城每日閉環模擬器與 `WorkshopState`／`HousingBuildingSpec`，完整實作四帳分離型別白名單護欄、地段優先住滿制、Steps 1–8 串接步驟 4 工地補料回呼／方案 A 定額地租／`population.gd`／步驟 8 完工落成、Step 8→10 異動標記護欄 `finalize_day_step_10`，以及 `to_accounting_ctx` 單城雙重守恆與第 20 條硬紅線驗算）。
- 黃金檔 `m4c_accounting.json`、`m4c_broker_intel.json`、`m4c_merchant_advisor.json`、`m4c_simulation.json`（含 `fuzhou` 真實資料 60 天四帳閉環、10 天舊制對照與非法帳戶拒斥防呆）由 `scripts/godot_golden_m4c.py`（彙整 `godot_golden_m4c_*.py`）產生，比對器為 `tests/m4c_suites.gd`（`m4c_*_suite.gd`）；執行 `--only=simulation` 時另印出 Python vs Godot 五大項目並排財務與人口對帳表。

## M5 城市動態擴建、資料防呆與 16 城世界閉環 Layer 7–8（`core/economy/`、`core/world/`）

- `godot/core/economy/city_expansion.gd`（`CityExpansion`：D1 確定性 7 天錯開週檢、封存／重啟評估、住宅五道關卡與三圈選址、B-1 大商賈顧問工坊擴建、`20%` 階梯雙軌調產、城主 `20,000` 安全線閘門與 L4D `G1 + G2` 扣地租保底毛利計算）。
- `godot/core/world/world_data_loader.gd`（根目錄 6 份 `data/*.json` 零浮點載入與 `BigFrac`／`IntFrac`／`int64` 資料包組裝）與 `godot/core/world/world_data_validator.gd`（DAG 配方無循環、開局不雞生蛋、B2 防刷錢、加工毛利、小船貧民材料、可建船 `build_days >= 1`、海圖強連通、商隊與船隊等全部靜態紅線檢核）。
- `godot/core/world/world_builder.gd`（16 城真實資料總組裝廠）與 `godot/core/world/world.gd`（`MultiCityWorld` 24-tick 全圖總時鐘與 M6 玩家操作介面、`world_ctx` 快取、全圖金錢與全球貨物雙重守恆及三大會計對帳）。
- 黃金檔 `m5_city_expansion.json`、`m5_world_data.json`、`m5_world_16city.json`（共 31 份黃金檔、378,201 項檢查 `0 raw` 通過）由 `scripts/godot_golden_m5.py`（彙整 `godot_golden_m5_*.py`）產生，比對器為 `tests/m5_suites.gd`（`m5_*_suite.gd`）。經批次三無損純整數／快取優化後，真實 16 城 14 天（336 ticks）由初版 `100,001 ms`（`7,142.98 ms/day`、`297.624 ms/tick`）降至 `49,928 ms`（`3,566.30 ms/day`、`148.595 ms/tick`，約 2 倍提速）。
- **16 城全圖 Scorecard 總體檢報表器**：`godot/tests/m5_scorecard_runner.gd`（100% 零 `float`、純整數與 `BigFrac` 輸出 6 大對帳表＋JSON，驗證 17 項適用硬紅線全 `0`）：
  ```bash
  # 本地開發請僅跑 3 天煙霧驗證；完整 360 天年報統一於 GitHub Actions (godot-scorecard-360d) 執行
  godot --headless --path godot --script res://tests/m5_scorecard_runner.gd -- --days=3 --seed=42 --out-md=/tmp/scorecard_3d.md --out-json=/tmp/scorecard_3d.json
  ```

## 路線圖
- `M0` 地基（分支、CI、嚴格 JSON、黃金比對器）
- `M1` Layer 0：`fixed_point`、`sea_chart`（含 128-bit 中間值安全 `mul_div` 與精確有理數輔助）
- `M2` Layer 1：`ledger`、`pricing`、`warehouse`
- `M3A` Layer 2 核心：`market`、`settlement`、`harbor_lighterage`、`hull_repair`
- `M3B` Layer 2–3：`fleet`、`population`、`trader_advisor`
- `M4A` Layer 4–5a：`buy_orders`、`auto_route`、`construction`、`shipbuilding`
- `M4B` Layer 5b：`trader_ai`（獨立驗收）
- `M4C` Layer 6：`accounting`（含城主雙分部第 20 紅線）、`broker_intel`、`merchant_advisor`、`simulation`（單城 60 天 Golden）
- `M5` Layer 7–8：`city_expansion`、`world_data_loader`、`world_data_validator`、`world_builder`、`world`（16 城 `0 raw` 對帳＋無損 2x 提速＋Scorecard 360 天雲端自動化）
- `M6` 海圖航行＋雙價市場買賣＋急單提示＋結構化財務報表 MVP
- `M7` 新玩法分批：疏浚／船廠升級 → 手動城建／擴城 → 金庫上貢／市長選舉（每項開工前先確認規格）
