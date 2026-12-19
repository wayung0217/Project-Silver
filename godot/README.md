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

## M6 主選單、v7.2 雙畫面大海圖／城內景、市場／財報與明代畫牌系統（`ui/`）

- **介面與服務分層**：
  - `godot/ui/services/`：`asset_provider.gd`（44 項標準 PNG「同名熱插拔」載入與 9-Slice／3-Slice 邊距／實心襯底配置，含選配 `City_Interior_Base.png` 讀取與過渡貼圖回退）、`theme_builder.gd`（思源宋體繁中與 `tnum` 等寬數字主題＋「淡底重器」宣紙／烏木青銅樣式建構）、`game_session.gd`（不卡幀調度器、嘉靖節氣推算、Lv1–Lv5 港口棘輪、18 貨三通道純整數買賣與 2A 商棧直貿、30 天雙線價格歷史緩衝、牙行／私簿雙情報快照、三大財報＋`city_info`／`player_housing`／`player_workshop` 純整數 `_raw`／`BigFrac` 組裝器）、`ui_registry.gd`（場景切換共享服務，無靜態循環）。
  - `godot/ui/config/*.json`：集中管理開局預設（母港 `hongkong`、起始庫銀 `50,000` 兩、初始福船）、Lv1–Lv5 港口升階規則、22 節點像素座標 `sea_map_layout.json` 與 44 項標準檔名色票／切片尺寸 `ui_theme_palette.json`（子目錄採 `Goods / Map / Ports / Ships / UI`，絲綢主檔名為 `Icon_Good_SilkFabric.png`）。
  - `godot/ui/main_menu/`：緩慢巡航東亞古海圖與 6 顆立體按鈕主選單（專案啟動主場景）。
  - `godot/ui/world_map/`（`1920 × 1080` 無底欄雙畫面互斥架構）：
    - 常駐骨幹：`top_hud_bar.gd`（`HUD-1` `64 px` 頂部全寬狀態列，含僅城內顯示之「出海圖」鈕與呼出系統選單之「系統」鈕）、`fleet_sidebar.gd`（`HUD-2` `360 px` 右側常駐船隊專欄，含船隊列表與狀態／修船／直覺財務 4 子分頁）、`world_map_screen.gd`（左中 `x < 1560 px` `LeftCenterModalStage` 單一主彈窗互斥舞台、危船紅燈 `<= 20%` 木牌警示與系統／存讀檔覆蓋層）；
    - 海圖與城內景：`sea_map_canvas.gd`（22 離散節點、Hover 港深／稅率標籤、急單朱紅印記、旗艦 115%＋`[我方 ×N]`／`[商 ×N]` 籌碼、航線高亮與左右鍵即刻互動）、`port_info_popup.gd`（大海圖左上角 `316 px` 港口資訊浮窗）、`city_interior_view.gd`（輕量 2:1 等角城內景、碼頭停泊旗艦與 9 座建築依歸屬自動分流）；
    - 核心彈窗與未開放印匾：`market_trade_modal.gd`（① 18 項啟用貨物單欄四燈雙價買賣＋右 1/3 真實 30 天雙線走勢圖與牙行／私簿雙情報）、`accounting_modal.gd`（④ `1480×960` 帳房三頁＋三大硬紅線即時徽章）、`city_info_modal.gd`（⑩ 4 階層人口＋特產市價＋6 類全城建築）、`player_housing_modal.gd`（⑧ 0 棟空置三圈配額＋有物業 4 階租金與方案 A 地租）、`player_workshop_modal.gd`（⑨ 0 間空置＋T1～T3 實業卡片與防除零單件成本）、`placeholder_modal.gd`（保留空清單防呆容器；全遊戲未開放印匾已於 M7-3 全面清零為 `0` 個）。

## G6B 開局設置頁與純整數無損存讀檔（`core/world/world_save.gd`、`ui/services/save_slot_manager.gd`、`ui/main_menu/`、`ui/common/`）

- **純整數確定性序列化與無損存讀檔核心**：
  - `godot/core/io/strict_json.gd` 擴充 `stringify()`（鍵名排序、完整 64-bit 整數輸出、遇到 `TYPE_FLOAT` 直接攔截）。
  - `godot/core/world/world_save.gd` 統一封裝全圖與 `GameSession` 狀態快照（涵蓋時鐘、總帳含 A2 分段封存、會計桶、16 城市場／人口／工坊／施工／造船／急單、牙行郵袋與私簿、散商 14 天私帳與開局相位等），讀檔強制校驗 `save_schema_version`、`data/*.json` SHA-256 指紋與五大守恆／會計對帳紅線全為 `0 raw`；驗證失敗絕不污染現役世界。
- **`user://saves/` 存檔槽位服務與介面閉環**：
  - `godot/ui/services/save_slot_manager.gd` 提供 **3 格每 30 天日結自動輪替存檔**（`auto_1`～`auto_3`，唯讀）與 **10 格手動存檔**（`slot_01`～`slot_10`），採 `.meta.json` 輕量表頭＋`.sav.json` 完整快照分離與 `.tmp`/`.bak` 原子寫入；清單掃描與主選單「繼續遊戲」僅讀表頭。
  - `godot/ui/main_menu/new_game_setup_modal.gd`（開局設置頁）：支援商號名諱、16 港母港任選（自動建母港商棧並預覽等級／政權／水深／稅率／人口／特產）、三檔起步規模與本金步進微調、**嚴格三款純商船（鳥船／沙船／福船）**白名單與深船配淺港駁船延誤（`+8 小時`、`0.25 兩/艙格`）暗朱紅警示、以及世界種子重骰。
  - `godot/ui/world_map/system_menu_modal.gd` 與 `godot/ui/common/save_load_modal.gd`：遊戲內點擊頂欄「系統」或無彈窗時按 `Esc` 呼出明代系統選單（自動暫停流速，提供繼續遊戲／儲存進度／讀取進度／返回主選單／離開遊戲，附二次確認牌），支援主選單與遊戲內共用存讀檔管理及鏡頭／選中船隊純整數還原。
- **無頭 UI 與存讀檔整合測試**（`m6_ui_smoke_runner.gd` 已串接 G6B 閉環供雲端 CI `godot-ui-smoke` 守護）：
  ```bash
  bash scripts/ensure_fonts.sh   # 選擇性快取開源思源宋體（失敗時自動優雅回退系統明體）
  GODOT="$(bash scripts/ensure_godot.sh)"
  "$GODOT" --headless --path godot --script res://tests/m6_ui_smoke_runner.gd
  "$GODOT" --headless --path godot --script res://tests/g6b_batch1_saveload_parity.gd
  "$GODOT" --headless --path godot --script res://tests/g6b_batch2_ui_saveload_smoke.gd
  ```

## M7-1（G7A）造船塢解鎖、港口航道疏浚與官辦船廠升級（`config/m7_port_projects.json`、`core/world/port_projects.gd`、`ui/world_map/shipyard_modal.gd`）

- **集中設定與港務大工程核心**：
  - `godot/config/m7_port_projects.json`（純整數與十進位字串，零浮點）：集中定義三項永久大工程規費、固定施工天數（疏浚 `80,000` 兩 / `30` 天、船廠小→中 `50,000` 兩 / `20` 天、船廠中→大 `120,000` 兩 / `40` 天）、所需建材及階梯追價參數。
  - `godot/core/world/port_projects.gd` 與 `world.gd` / `world_save.gd`：實作兩階段籌料施工制（捐資規費 `CONSTRUCTION_COST -> MARS_POOL` 入會計 `non_fleet` 資本支出、本港急單雙軌籌料並支援停泊船艙／商棧免稅直投、工期屆滿呼叫 `upgrade_harbor_to_deep` 或 `upgrade_shipyard_tier` 永久升階）；同港單艦直接調撥 `player_transfer_ship_between_fleets`（溢載攔截與雙軌成本配平、最後一艦併隊退役進 `retired_fleets`）；`WorldSave` 全面向後相容讀取 G6B `v1` 存檔。
- **② 造船塢三分頁彈窗與三處快捷入口（`godot/ui/world_map/shipyard_modal.gd`）**：
  - 左中互斥舞台（`x=40, y=80, w=1480, h=960`）內建三大頁籤：**一、新船訂造與訂單**（動態列出全部 `7` 款可造船型含淺水港／長崎與堺／釜山限制原因、預付下單、動工前退單、獨立成隊或併隊領船）、**二、修船與船隊編組**（單艦耐久檢修、拆出獨立新隊、同港單艦直接調撥與溢出貨物平衡、兩隊整併）、**三、港務疏浚與船廠擴建**（水深／三級船廠對照、立項二次確認、雙軌進度條與船艙／商棧免稅直投）。
  - 支援由 **大海圖港口資訊浮窗**（`BtnOpenShipyard`）、**右側停泊船隊專欄**（`BtnSidebarShipyard`，航行中自動隱藏）與 **城內景造船塢**（`bldg_shipyard`）三處直接開啟並雙向同步選中船隊。
- **開發者測試司（`godot/ui/world_map/dev_console_panel.gd`）**：
  - 於非正式發佈版（`OS.has_feature("editor") or not OS.has_feature("template_release")`，參數集中定義於 `godot/ui/config/new_game_defaults.json` 的 `dev_tools` 區段）按反引號 `` ` `` 開關浮動卡片（輸入框聚焦時自動略過）；提供 **`+1,000,000` 兩合規股東注資**（`Ledger.inject_shareholder_capital` 對稱調整 `MARS_POOL <-> PLAYER` 期初與餘額，維持五大守恆紅線全 `0 raw` 且支援存讀檔續跑）及 **`+1 日 (24h)`／`+10 日`** 快速步進按鈕。
- **M7-1 專項與 CI 守護測試**：
  ```bash
  GODOT="$(bash scripts/ensure_godot.sh)"
  "$GODOT" --headless --path godot --script res://tests/g7a_batch1_port_projects_parity.gd
  "$GODOT" --headless --path godot --script res://tests/g7a_batch2_shipyard_ui_smoke.gd
  "$GODOT" --headless --path godot --script res://tests/m6_ui_smoke_runner.gd
  ```

### M7-2（G7B）手動城建、商棧貨倉與自動循環航線（當前分支 `G7B-Industry-Warehouse-AutoRoute`）

- **純整數設定與核心規則（`godot/config/m7_m72_rules.json`、`godot/core/world/player_industry_rules.gd`）**：
  - 外港開立商棧一次性規費 `5,000` 兩（金流 `PLAYER -> MARS_POOL` 走 `CONSTRUCTION_COST` 非船隊 CapEx，未設棧前禁止於該港進塢修船與手動城建，不設倉容上限）；
  - 玩家住宅與特產白名單工坊支援在建期間由同港停泊船艙或本港商棧免稅直投建材，並原子同步扣減／撤銷對應建材急單；同港同貨玩家工坊群組提供 `100%..0%` 六檔即時調產與封存／復工（免冷卻期）；
  - `auto_route.gd`、`fleet.gd` 與 `world_save.gd` 補齊航線近況成交日誌與 `v1`/`v2` 雙向相容存讀檔。
- **升級與解鎖之雙畫面介面**：
  - **⑧ 本號住宅物業（`player_housing_modal.gd`）** 與 **⑨ 本號工坊實業（`player_workshop_modal.gd`）**：整合三圈住宅配額、特產白名單建廠、商棧／船艙雙源直投與六檔調產封存；
  - **⑥ 本號商棧貨倉（`warehouse_modal.gd`）**：正式解鎖雙分頁（本港棧房調撥＋16 港分號總覽與一鍵開棧）及城內 `bldg_warehouse`；
  - **③ 自動循環航線設定（`auto_route_modal.gd`）**：正式解鎖雙欄介面（純字串精確限價解析、雙港往復範本、停靠港／指令編排、自動修船設定與實戰日誌），並與右側 `FleetSidebar` 狀態／暫停按鈕及大海圖 `SeaMapCanvas` 藍色虛線環線雙向聯動（全 UI 僅保留最後 `2` 個 M7-3 佔位印匾：`⑤ city_yamen_treasury`、`⑦ city_broker_guild`）。
- **M7-2 專項與 CI 守護測試**：
  ```bash
  GODOT="$(bash scripts/ensure_godot.sh)"
  "$GODOT" --headless --path godot --script res://tests/g7b_batch1_core_parity.gd
  "$GODOT" --headless --path godot --script res://tests/g7b_batch2_industry_warehouse_ui_smoke.gd
  "$GODOT" --headless --path godot --script res://tests/g7b_batch3_autoroute_ui_smoke.gd
  "$GODOT" --headless --path godot --script res://tests/m6_ui_smoke_runner.gd
  ```

### M7-3（G7C）防吞點擊原地更新、市舶司公庫／市長選舉與牙行商會總館（當前分支 `G7C-Municipal-Mayor-Guild`）

- **全動態面板防吞點擊原地更新（Batch 1）**：將 `fleet_sidebar.gd`、`player_housing_modal.gd`、`player_workshop_modal.gd`、`shipyard_modal.gd`、`warehouse_modal.gd`、`auto_route_modal.gd` 及新增兩座視窗全面改為「鍵值／物件池原地更新」，跨 Tick `refresh()` 絕不拆毀重建按鈕或展開中之 `OptionButton`。
- **純整數市政與選舉核心（`godot/config/m7_m73_rules.json`、`godot/core/world/municipal_rules.gd`、`municipal_governance.gd`）**：
  - 玩家僅能在已設商棧港口自掏私資捐輸至 `CITY_TREASURY`（`5,000 / 20,000 / 50,000` 兩檔位）；
  - 制度化每 `30` 日盈餘自動上貢政權（`CITY_TREASURY -> GOV`：保留底線 `50,000` 兩、超額 `10%`），嚴守公私分離，禁止拿公庫銀刷取私人聲望；
  - 市長競選（門檻 `200` 點、空缺港登記後 `7` 日揭曉、任期 `360` 日），對決該港真實 AI 散商累計納稅／貢獻；
  - 市長職權：核定 `0%–5%` 貿易港稅（`30` 日冷卻期）與代公庫撥款發起港務工程（扣費後公庫須保留 `20,000` 兩底線，公庫工程嚴禁私人船舶或商棧直投料）；
  - `WorldSave` 向後相容 `v1` 存檔，五大紅線皆維持 `0 raw`。
- **⑤ 市舶司與市政公庫（`godot/ui/world_map/yamen_treasury_modal.gd`）與頂欄即時聲望（Batch 2）**：
  - 頂欄 `TopHudBar` 即時顯示動態商號總聲望稱號與明細浮動提示；
  - 彈窗固定於左中互斥舞台（`x=40, y=80, w=1480, h=960`），內設「公庫四帳與捐輸上貢」、「市政貢獻與市長選舉」、「市長施政與公庫造港」三分頁，解鎖 `bldg_yamen` 與多處入口。
- **⑦ 牙行與商會情報總館（`godot/ui/world_map/broker_guild_modal.gd`）與未開放印匾清零（Batch 3）**：
  - 嚴守 F2 情報鮮度規則：已設商棧或有停泊船隊港口顯示 **`即時`** 現價，未駐點港口依玩家牙行私簿顯示 **`今日快照`**／**`X 日前`**／**`尚無情報`**（絕不偷漏即時價）；
  - 內設「跨港行情與套利排行」（18 貨 × 16 港比價表＋依單位航時淨利排序套利推薦榜）、「全海圖活躍急單佈告欄」（對照本港商棧與全船隊在艙現貨）與「十六港商情與市政總覽」（附 `商棧`／`市舶司` 快捷跳轉）；
  - 解鎖 `bldg_broker` 與 `TopHudBar`／`MarketTradeModal` 快捷入口，**全遊戲未開放印匾數量正式歸零（`0` 個）**。
- **M7-3 專項與 CI 守護測試**：
  ```bash
  GODOT="$(bash scripts/ensure_godot.sh)"
  "$GODOT" --headless --path godot --script res://tests/g7c_batch1_core_and_ui_stability.gd
  "$GODOT" --headless --path godot --script res://tests/g7c_batch2_yamen_mayor_ui_smoke.gd
  "$GODOT" --headless --path godot --script res://tests/g7c_batch3_broker_guild_ui_smoke.gd
  "$GODOT" --headless --path godot --script res://tests/m6_ui_smoke_runner.gd
  ```

### Windows 本機開視窗試玩、44 張 PNG 真圖載入與 `F12` 座標校準指南

1. **安裝鎖定版本 Godot（務必為 Standard 非 .NET）**：
   - 前往 `https://github.com/godotengine/godot-builds/releases/tag/4.8-stable` 下載並解壓縮 **`Godot_v4.8-stable_win64.exe.zip`**（勿把執行檔放入 Git）。
2. **取得繁中字型（選擇性）**：
   - 於 Git Bash／WSL 執行 `bash scripts/ensure_fonts.sh` 會自動把思源宋體 Regular／Bold 放入 `godot/assets/fonts/`（已 `.gitignore` 不進版控）；即使省略此步，遊戲也會自動回退 Windows 系統內建明體（`PMingLiU`／`MingLiU`／`Microsoft JhengHei`）正常開窗。
3. **開啟視窗試玩**：
   - 啟動 `Godot_v4.8-stable_win64.exe` → **Import** 匯入本倉庫的 `godot/project.godot` → 按 **`F5`** 直接從《白銀世紀》主選單進入遊戲：點擊「開始新遊戲」開啟商號開局設置頁（預設香港 `50,000` 兩＋福船，亦可任選 16 港與鳥船／沙船／福船）；有合法存檔時可直接點擊「繼續遊戲」或「載入遊戲」續玩。
   - **快捷操作（《大航海家》雙畫面模式）**：
     - 海圖上**左鍵單擊**港口開啟左上角資訊浮窗，**左鍵雙擊**港口（或點擊「進城」）切換至 2:1 等角城內景（點擊頂欄「出海圖」返回大海圖）；
     - 海圖上**右鍵點擊**當前停泊港直接開啟港口雙價市場、**右鍵點擊**可航外港於滿冷卻時即刻啟航（未滿冷卻顯示剩餘小時提示；耐久 `<= 20%` 彈出危船禁航木牌，可於右欄一鍵修船後再航）、在航期間**右鍵點擊**有本號商棧之港口直接開啟 `market_wh` 商棧交易；
     - 滑鼠拖曳／WASD 平移海圖、滾輪縮放、`Space` 暫停或回復、`1`/`2`/`3` 切換流速、頂欄「帳房」或 `F` 鍵開關帳房損益冊、頂欄「牙行」開關十六港商情總館、頂欄「系統」或無彈窗時按 `Esc` 呼出系統選單（自動暫停並存取 `user://saves/` 進度）、`F12` 切換海圖節點座標拖曳校準器、反引號 `` ` `` 呼出開發者測試司（單擊 `+1,000,000` 兩合規注資或快進 `+1`／`+10` 日以實測高價港務大工程）。
4. **44 張去背 PNG（與選配城內底圖）熱插拔**：
   - `godot/assets/art/`（下分 `Goods/`、`Map/`、`Ports/`、`Ships/`、`UI/`）已隨倉掛載 **44 張真實 PNG**；如需替換素材，將同名 `.png` 覆寫對應檔案或放入根目錄即可零改碼自動生效（支援選配 `City_Interior_Base.png` 作為城內景底圖）。
5. **`F12` 海圖座標即時拖曳校準**：
   - 進入大海圖後按下 **`F12`** 開啟上方校準工具列 → 直接用滑鼠左鍵拖曳 16 座港口與 6 個海上航點對位 → 點擊工具列「**儲存座標 JSON**」即可寫回 `godot/ui/config/sea_map_layout.json`（點擊「重置預設」則還原為目前磁碟設定）。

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
- `M6` 主選單＋v7.2 雙畫面大海圖／等角城內景＋雙價市場與三大畫牌＋帳房三頁財報＋44 張真圖掛載與古籍器物工藝重塑（已封存於 `g6-accepted`）
- `G6B` 開局設置頁（16 港任選＋三款純商船＋淺港警示）＋純整數無損存讀檔（`user://saves/` 3 格 30 日輪替自動＋10 格手動）＋遊戲內系統選單與雙重閘門驗收（已封存於 `g6b-accepted`）
- `M7` 新玩法分批：`M7-1`（`G7A` 造船塢解鎖、港口航道疏浚與官辦船廠小→中→大升級，已封存於 `g7a-accepted`）→ `M7-2`（`G7B` 手動城建／調產、商棧貨倉與自動循環航線，已封存於 `g7b-accepted`）→ `M7-3`（`G7C` 防吞點擊原地更新、市舶司公庫／上貢／市長選舉、牙行與商會情報總館、全遊戲未開放印匾清零，已完成實作待雲端 CI 與實機驗收）

