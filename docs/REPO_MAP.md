# 《白銀世紀》（Project-Silver）倉庫地圖（REPO MAP）

> 自動掃描統計：`data/` 7 檔 ｜ `src/silver_sim/` 39 檔 (71,001 行) ｜ `scripts/` 45 檔 (49,357 行) ｜ `tests/` 74 檔 (46,839 行, 470 項頂層測試) ｜ `godot/` 239 檔 (251,856 行) ｜ `tools/` 19 檔 (7,536 行)。新增／拆分模組請重跑 `PYTHONPATH=src python3 scripts/gen_repo_map.py`。

## A. 模組、資料檔、腳本與測試一覽表

### A1. 世界資料層（`data/`）
| 檔案 | 行數 | 結構摘要 | 白話職責 |
|---|---:|---|---|
| `city_grid_templates.json` | 20963 | Keys(8): schema_version, status, description, grid... | 世界資料定義檔 |
| `consumption.json` | 114 | Keys(6): schema_version, status, description, per_capita_daily... | 居民四階層每人每日消耗與缺貨扣減／滿足獎勵設定 |
| `economy_rules.json` | 4070 | Keys(39): schema_version, status, description, precision... | 全域機制規則、D1 城建門檻、四帳分離與方案 A 地租、牙行、船損、駁船與造船總開關參數 |
| `goods.json` | 380 | Keys(4): schema_version, description, goods, status | 全海圖商品基準價、供需彈性、重量／體積、啟用旗標（含軍械保留） |
| `recipes.json` | 193 | Keys(3): schema_version, description, recipes | 工坊生產配方（原料清單、每日滿編產量、就業階層）與建築建材需求 |
| `ships.json` | 243 | Keys(3): schema_version, description, ship_types | 8 種史實船型屬性（倉容、航速、水手、吃水深淺、造船工期／料單／價格） |
| `world_map.json` | 9028 | Keys(8): schema_version, status, description, governments... | 16 座歷史港口初始人口、工坊、住宅、冷啟動庫存與航道網絡拓撲 |

### A2. 模擬核心（`src/silver_sim/`）
| 模組 | 行數 | 白話職責 | 核心符號與行號 | 執行期依賴 |
|---|---:|---|---|---|
| `__init__.py` | 744 | 套件公開匯出入口 | — | `accounting`, `auto_route`, `broker_intel`, `broker_macro_stats`, `buy_orders`, `city_expansion`, `construction`, `fixed_point`, `fleet`, `harbor_lighterage`, `hull_repair`, `ledger`, `maritime_network`, `market`, `market_share`, `merchant_advisor`, `naval_combat`, `official_procurement`, `pirate_director`, `polity_governance`, `population`, `pricing`, `property_acquisition`, `sea_chart`, `settlement`, `shipbuilding`, `simulation`, `tavern`, `trader_advisor`, `trader_ai`, `warehouse`, `warehouse_keeper`, `world`, `world_data` |
| `accounting.py` | 5649 | 獨立會計損益模組（O(1) 歸集、城主雙分部與全帳 0 誤差對帳） | `AccountingEngine`:L1044 / `PnLBucket`:L449 / `WorkshopGroupPnLBucket`:L844 / `AccountingEngine.verify_city_lord_division_reconciliation`:L3586 | `construction`, `fixed_point`, `ledger`, `warehouse` |
| `auto_route.py` | 3528 | 玩家自動循環航線價格曲線限價可買賣量求解 | `PlayerAutoRoute`:L651 / `execute_player_auto_route_at_port`:L2686 | `construction`, `fixed_point`, `fleet`, `hull_repair`, `ledger`, `market`, `pricing`, `sea_chart`, `shipbuilding`, `warehouse` |
| `broker_intel.py` | 1038 | 牙行雙向延遲情報簿、業主私簿、郵袋同步與純整數均值回歸 | `BrokerIntelNetwork`:L156 / `BrokerIntelConfig`:L51 | `buy_orders`, `fixed_point`, `ledger`, `pricing`, `trader_ai` |
| `broker_macro_stats.py` | 1299 | 模擬子模組 | — | `broker_intel`, `buy_orders`, `fleet`, `ledger` |
| `buy_orders.py` | 890 | 港口臨時收購急單簿（城建與造船共用，含單調版本號） | `PortBuyOrderBook`:L264 / `PortBuyOrder`:L47 | `fixed_point`, `fleet`, `ledger`, `market`, `pricing`, `warehouse` |
| `city_expansion.py` | 2151 | D1 每週錯開城市動態擴建、住宅三圈選址、減產與重啟引擎 | `CityExpansionEngine`:L612 / `CityExpansionConfig`:L62 | `construction`, `fixed_point`, `ledger`, `merchant_advisor`, `pricing`, `settlement`, `simulation`, `trader_ai` |
| `city_grid.py` | 1710 | 模擬子模組 | — | 無（底層） |
| `construction.py` | 1258 | 住宅三圈土地配額與兩階段工地施工管理器（籌料／完工） | `ConstructionManager`:L377 / `ConstructionProject`:L310 | `buy_orders`, `fixed_point`, `ledger`, `pricing`, `settlement`, `warehouse` |
| `fixed_point.py` | 326 | 定點小數 Money／Quantity 基礎型別、捨入模式與快速整數建構 | `Money`:L37 / `Quantity`:L187 / `MoneyRounding`:L19 | 無（底層） |
| `fleet.py` | 2086 | 船型規格、船隊編制、屬性快取、船艙貨帳與停港交易裝卸 | `Fleet`:L655 / `Ship`:L261 / `ShipTypeSpec`:L97 / `FleetRegistry`:L1502 | `fixed_point`, `hull_repair`, `ledger`, `market`, `sea_chart`, `warehouse` |
| `harbor_lighterage.py` | 449 | 港口水深分級、深吃水船靠淺水港駁船轉運計費與專戶收支 | `HarborDepth`:L36 / `compute_lighterage_fee`:L202 | `fixed_point`, `ledger` |
| `hull_repair.py` | 1375 | 船體自然損耗、黃燈降速／紅燈強制進塢與船塢純現金修船 | `HullRepairManager`:L691 / `HullRepairConfig`:L84 | `fixed_point`, `fleet`, `ledger`, `sea_chart` |
| `ledger.py` | 859 | 八大錢包分類帳（含 CITY_LORD、CITY_TREASURY、DOCKYARD、LIGHTERAGE）、火星池、方案 A2 滾動封存與金錢守恆 | `AccountType`:L18 / `Ledger`:L336 / `MoneyFlowCategory`:L47 | `fixed_point` |
| `maritime_network.py` | 371 | 模擬子模組 | — | `sea_chart` |
| `market.py` | 991 | 城市市場交易櫃檯（拉桿價格積分成交、貿易稅分帳、倉價聯動） | `CityMarket`:L77 | `fixed_point`, `ledger`, `pricing`, `warehouse` |
| `market_share.py` | 669 | 模擬子模組 | — | `ledger` |
| `merchant_advisor.py` | 241 | 高級商人外部情報過濾、產銷交叉判讀與四象限評分顧問 | `classify_good_quadrant`:L199 / `analyze_external_good_view`:L117 | `pricing`, `trader_ai` |
| `naval_combat.py` | 2091 | 模擬子模組 | — | `fixed_point`, `fleet`, `hull_repair`, `ledger` |
| `official_procurement.py` | 737 | 模擬子模組 | — | `buy_orders`, `fixed_point`, `ledger`, `pricing` |
| `official_staple_service.py` | 1207 | 模擬子模組 | — | `fixed_point`, `fleet`, `sea_chart` |
| `pirate_director.py` | 405 | 模擬子模組 | — | `auto_route`, `fleet`, `ledger`, `naval_combat` |
| `polity_governance.py` | 1482 | 模擬子模組 | — | `buy_orders`, `fixed_point`, `harbor_lighterage`, `ledger`, `pricing`, `settlement`, `shipbuilding`, `warehouse` |
| `population.py` | 826 | 階層共用滿意度更新、純整數最大餘數分配與 5 步同日人口流動 | `allocate_largest_remainder`:L27 / `run_daily_population_flow`:L432 | `settlement` |
| `pricing.py` | 1178 | 城市日消耗量、產能參考與五段折線價格模型（預快取斜率積分） | `FiveBandPriceModel`:L693 / `compute_city_daily_consumption`:L161 | `fixed_point` |
| `property_acquisition.py` | 903 | 模擬子模組 | — | `fixed_point`, `ledger`, `simulation`, `warehouse` |
| `rival_fleet_evolver.py` | 1671 | 模擬子模組 | — | `construction`, `fleet`, `harbor_lighterage`, `ledger`, `shipbuilding` |
| `rival_tycoon_director.py` | 2845 | 模擬子模組 | — | `auto_route`, `construction`, `fixed_point`, `fleet`, `ledger`, `property_acquisition`, `rival_fleet_evolver`, `sea_chart`, `settlement`, `warehouse` |
| `sea_chart.py` | 886 | 16 港與海上要衝海圖、航道、最短路徑與航行時間計算 | `SeaChart`:L381 / `compute_voyage_ticks`:L132 | 無（底層） |
| `settlement.py` | 1219 | 單城每日貨物結算、同配方工坊批次扣帳、薪租與雙重守恆 | `run_daily_settlement`:L305 / `SettlementReport`:L289 / `WorkshopGroupSettlementSummary`:L264 | `fixed_point`, `ledger`, `warehouse` |
| `shipbuilding.py` | 1914 | L4C 船塢吃實體建材動態造船、軍械外包過渡與三級船廠接口 | `ShipbuildingManager`:L537 / `ShipyardTier`:L50 | `buy_orders`, `fixed_point`, `fleet`, `harbor_lighterage`, `ledger`, `pricing` |
| `simulation.py` | 2424 | 單城完整每日迴圈整合器（含四帳分離屬性與 Step 8→10 異動標記） | `SingleCitySimulation`:L562 / `WorkshopState`:L87 | `buy_orders`, `construction`, `fixed_point`, `fleet`, `ledger`, `market`, `population`, `pricing`, `settlement`, `warehouse` |
| `tavern.py` | 538 | 模擬子模組 | — | `fixed_point`, `fleet`, `ledger` |
| `trader_advisor.py` | 1936 | L2 商會戰略顧問（無狀態循環生成、三段吃水派班與航線分配） | `assign_guild_mandates`:L1235 / `generate_candidate_loops`:L540 | `fixed_point`, `pricing`, `sea_chart` |
| `trader_ai.py` | 9587 | 跨城散商 AI 主決策（雙端積分混裝買貨、7A 斬倉、7B 調度） | `plan_trade_route`:L2863 / `capture_live_city_intel`:L2001 | `auto_route`, `buy_orders`, `fixed_point`, `fleet`, `harbor_lighterage`, `ledger`, `pricing`, `sea_chart`, `trader_advisor`, `warehouse` |
| `warehouse.py` | 492 | 城市／玩家倉庫、雙帳面成本均價與純整數批次槽位讀寫介面 | `Warehouse`:L89 / `InventorySlot`:L51 | `fixed_point` |
| `warehouse_keeper.py` | 1517 | 模擬子模組 | — | `buy_orders`, `construction`, `fixed_point`, `ledger`, `shipbuilding`, `warehouse` |
| `world.py` | 3682 | 24 tick 多城市推進時鐘、同步日結調度、船員日薪與全圖守恆 | `MultiCityWorld`:L232 / `WorldSimulationConfig`:L98 | `auto_route`, `buy_orders`, `city_grid`, `fixed_point`, `fleet`, `harbor_lighterage`, `hull_repair`, `ledger`, `maritime_network`, `market`, `property_acquisition`, `sea_chart`, `shipbuilding`, `simulation`, `warehouse` |
| `world_data.py` | 7827 | 跨引擎 JSON 資料載入器、靜態防呆驗證與完整世界組裝器 | `load_world_data`:L3695 / `validate_world_data`:L4527 / `build_world_from_data`:L5754 | `accounting`, `broker_intel`, `broker_macro_stats`, `city_expansion`, `construction`, `fixed_point`, `fleet`, `harbor_lighterage`, `hull_repair`, `ledger`, `maritime_network`, `market_share`, `naval_combat`, `official_procurement`, `official_staple_service`, `pirate_director`, `polity_governance`, `population`, `pricing`, `property_acquisition`, `rival_fleet_evolver`, `rival_tycoon_director`, `sea_chart`, `settlement`, `shipbuilding`, `simulation`, `tavern`, `trader_advisor`, `trader_ai`, `warehouse`, `warehouse_keeper`, `world` |

#### 四帳分離與市政金庫快查座標（L4D 已定案）
- **錢包與帳戶型別**：`ledger.py:L18`（八大錢包 `CITY`、`CITY_LORD`、`CITY_TREASURY`、`GOV`、`PLAYER`、`TRADER`、`DOCKYARD`、`LIGHTERAGE` ＋ `MARS_POOL`、11 類金錢流含 `LAND_RENT` 與滾動分段重播）。
- **單城四帳屬性**：城主 `simulation.py:L872` ／ 城市金庫 `simulation.py:L880` ／ 市長私庫 `simulation.py:L876`（僅限 `PLAYER`／`TRADER`，嚴格公私分離）。
- **稅租與市場結算入口**：市場貿易稅 `market.py:L77`（四帳設 `1.00` 全進公庫、`GOV` 零元略過）；方案 A 地租與工坊鎖價日結 `settlement.py:L305`；駁船 `harbor_lighterage.py:L202` 與造船 `shipbuilding.py:L537`。
- **城建財政與世界旗標**：D1 擴建 `city_expansion.py:L612`（護欄 `G1 + G2`）；旗標 `separate_city_treasury_enabled` 與世界組裝 `world_data.py:L5754`。
- **零誤差會計對帳**：`accounting.py:L1044` 與 `accounting.py:L3586`（現金調節與城主雙分部對總帳皆 `0 raw`）。

### A3. 驗證、壓測與工具腳本（`scripts/`）
| 腳本 | 行數 | 用途說明 |
|---|---:|---|
| `__init__.py` | 1 | 腳本套件標記 |
| `acceptance_scorecard.py` | 3558 | 360 日／多年期體檢 JSON 20 項紅線、三大賽道對標與 16 城四帳計分板萃取 |
| `audit_fraction_bounds.py` | 168 | 輔助腳本 |
| `calibrate_g34_initial_stocks.py` | 724 | 輔助腳本 |
| `gen_city_grid_templates.py` | 416 | 輔助腳本 |
| `gen_godot_golden.py` | 130 | 輔助腳本 |
| `gen_repo_map.py` | 590 | Python AST 自動掃描腳本（產生本份 docs/REPO_MAP.md） |
| `godot_golden_m1.py` | 525 | 輔助腳本 |
| `godot_golden_m2.py` | 1128 | 輔助腳本 |
| `godot_golden_m3a.py` | 19 | 輔助腳本 |
| `godot_golden_m3a_hull_repair.py` | 1100 | 輔助腳本 |
| `godot_golden_m3a_lighterage.py` | 885 | 輔助腳本 |
| `godot_golden_m3a_market.py` | 728 | 輔助腳本 |
| `godot_golden_m3a_settlement.py` | 935 | 輔助腳本 |
| `godot_golden_m3b.py` | 17 | 輔助腳本 |
| `godot_golden_m3b_fleet.py` | 979 | 輔助腳本 |
| `godot_golden_m3b_population.py` | 731 | 輔助腳本 |
| `godot_golden_m3b_trader_advisor.py` | 2758 | 輔助腳本 |
| `godot_golden_m4a.py` | 19 | 輔助腳本 |
| `godot_golden_m4a_auto_route.py` | 1261 | 輔助腳本 |
| `godot_golden_m4a_buy_orders.py` | 1250 | 輔助腳本 |
| `godot_golden_m4a_construction.py` | 1116 | 輔助腳本 |
| `godot_golden_m4a_shipbuilding.py` | 1786 | 輔助腳本 |
| `godot_golden_m4b.py` | 17 | 輔助腳本 |
| `godot_golden_m4b_dispatch.py` | 3009 | 輔助腳本 |
| `godot_golden_m4b_liner_expansion.py` | 2202 | 輔助腳本 |
| `godot_golden_m4b_planner.py` | 2323 | 輔助腳本 |
| `godot_golden_m4c.py` | 19 | 輔助腳本 |
| `godot_golden_m4c_accounting.py` | 1707 | 輔助腳本 |
| `godot_golden_m4c_broker_intel.py` | 952 | 輔助腳本 |
| `godot_golden_m4c_merchant_advisor.py` | 478 | 輔助腳本 |
| `godot_golden_m4c_simulation.py` | 1345 | 輔助腳本 |
| `godot_golden_m5.py` | 17 | 輔助腳本 |
| `godot_golden_m5_city_expansion.py` | 1773 | 輔助腳本 |
| `godot_golden_m5_world.py` | 711 | 輔助腳本 |
| `godot_golden_m5_world_data.py` | 766 | 輔助腳本 |
| `l4b2_report_helpers.py` | 321 | 駁船、船型生態與獨立會計報表共用萃取器 |
| `l4c_report_helpers.py` | 805 | 造船五段等待、建材全鏈路與桐油歸因萃取器 |
| `run_1yr_sim.py` | 332 | L1 早期單城 360 天示範跑批腳本 |
| `run_g29_multiyear_audit.py` | 398 | 輔助腳本 |
| `run_l2_verification.py` | 1892 | L2 四情境暨 B4 大規模 360 天壓測腳本 |
| `run_l3a_baseline.py` | 2175 | 真實世界 16 城 360 天診斷＋實盤體檢腳本 |
| `run_l3b_long_horizon.py` | 3121 | 多種子多年期（5 年／12 年）體檢與滾動帳本壓測腳本 |
| `run_l4a_diagnostic.py` | 2629 | L4A 三組病因唯讀 360 天診斷腳本 |
| `summarize_l3b_long_horizon.py` | 1541 | 多種子多年期跨里程碑彙總報表產生器 |

### A4. 自動化測試清單（`tests/`）
| 測試檔案 | 行數 | 測試數 | 覆蓋模組／主題 |
|---|---:|---:|---|
| `test_auto_route.py` | 1464 | 15 | 自動循環航線價格限價與可買賣量求解 |
| `test_broker_intel.py` | 1345 | 14 | F2 牙行延遲情報簿、郵袋雙向同步與純整數回歸 |
| `test_broker_macro_stats.py` | 263 | 4 | 專項回歸測試 |
| `test_buy_orders.py` | 1194 | 9 | 港口收購急單簿、版本號更新與優先交貨 |
| `test_city_expansion.py` | 2784 | 19 | D1 城市動態擴建、住宅三圈選址與封存／重啟 |
| `test_city_grid.py` | 276 | 7 | 專項回歸測試 |
| `test_config.py` | 90 | 4 | L1/L2 凍結設定表參數合法性檢查 |
| `test_construction.py` | 1082 | 6 | 兩階段工地施工籌料、完工落成與活躍工地索引 |
| `test_fixed_point.py` | 216 | 8 | 定點小數 Money/Quantity 精度與捨入規則 |
| `test_fleet.py` | 722 | 5 | 船型、船隊屬性快取與港口裝卸守恆 |
| `test_four_account_treasury.py` | 852 | 8 | L4D 四帳分離、方案 A 定額地租、100% 貿易稅、G1/G2 護欄與城主雙分部 0 誤差對帳 |
| `test_g27b_world_acquisition_and_famine_penalty.py` | 254 | 4 | 專項回歸測試 |
| `test_g28_governor_privileges_and_laffer_ai.py` | 392 | 5 | 專項回歸測試 |
| `test_g28a_governor_core_infra.py` | 842 | 4 | 專項回歸測試 |
| `test_g29_ecosystem_closeout.py` | 676 | 8 | 專項回歸測試 |
| `test_g30a_autoroute_fixes.py` | 549 | 4 | 專項回歸測試 |
| `test_g30b_balance_and_city_guide.py` | 61 | 3 | 專項回歸測試 |
| `test_g31a_warehouse_keeper_and_shipyard_supply.py` | 441 | 5 | 專項回歸測試 |
| `test_g31b_deterministic_rival_and_zombie_heal.py` | 237 | 3 | 專項回歸測試 |
| `test_g32a_market_balance_keeper_and_integer_cargo.py` | 762 | 6 | 專項回歸測試 |
| `test_g32a_rival_profiles_and_player_mna_guard.py` | 568 | 5 | 專項回歸測試 |
| `test_g32a_tick_rollback_mirror_and_saveload.py` | 352 | 8 | 專項回歸測試 |
| `test_g33_ever_normal_absorption_and_grid.py` | 268 | 5 | 專項回歸測試 |
| `test_g34a_core_mobility_economy_accounting.py` | 511 | 6 | 專項回歸測試 |
| `test_g36b_structural_scarcity_and_canal.py` | 387 | 4 | 專項回歸測試 |
| `test_g38_w1a_ai_shipping_and_liners.py` | 761 | 10 | 專項回歸測試 |
| `test_g38_w1a_grid_and_rebuild.py` | 445 | 6 | 專項回歸測試 |
| `test_g38_w1a_market_share_titles.py` | 566 | 10 | 專項回歸測試 |
| `test_g39_w1a_ai_difficulty_tuning.py` | 372 | 6 | 專項回歸測試 |
| `test_g43_p2_economy_and_ai_balance.py` | 334 | 6 | 專項回歸測試 |
| `test_g43_p3_safeguards_and_autoroute.py` | 336 | 4 | 專項回歸測試 |
| `test_g43_p4_combat_cooldown_and_steward.py` | 276 | 4 | 專項回歸測試 |
| `test_g43_p6_regional_boom_p2.py` | 248 | 3 | 專項回歸測試 |
| `test_g43_p8_batch1.py` | 297 | 3 | 專項回歸測試 |
| `test_g43_p8_batch2.py` | 322 | 3 | 專項回歸測試 |
| `test_golden_l2_phase1.py` | 170 | 1 | L2 多城市階段標準答案（Golden）回歸驗證 |
| `test_golden_l2_phase2.py` | 257 | 1 | L2 多城市階段標準答案（Golden）回歸驗證 |
| `test_golden_l2_phase3.py` | 274 | 1 | L2 多城市階段標準答案（Golden）回歸驗證 |
| `test_golden_l2_phase4.py` | 267 | 1 | L2 多城市階段標準答案（Golden）回歸驗證 |
| `test_golden_phase1.py` | 220 | 3 | L1 單城階段標準答案（Golden）回歸驗證 |
| `test_golden_phase2.py` | 208 | 2 | L1 單城階段標準答案（Golden）回歸驗證 |
| `test_golden_phase3.py` | 166 | 1 | L1 單城階段標準答案（Golden）回歸驗證 |
| `test_golden_phase4.py` | 153 | 1 | L1 單城階段標準答案（Golden）回歸驗證 |
| `test_golden_phase5.py` | 177 | 1 | L1 單城階段標準答案（Golden）回歸驗證 |
| `test_hull_repair.py` | 1387 | 9 | L4B 船體自然損耗、黃紅燈與進塢修船 |
| `test_l2_scenarios.py` | 82 | 4 | L2 多城市四大標準運輸情境驗證 |
| `test_l3a_baseline.py` | 83 | 1 | L3A 360 天體檢腳本短天數煙霧驗證 |
| `test_l3b_long_horizon.py` | 238 | 2 | L3B 長天期腳本、滾動封存與多里程碑驗證 |
| `test_l4a_diagnostic.py` | 456 | 4 | L4A 三組病因診斷腳本驗證 |
| `test_l4b2_ships_lighterage_accounting.py` | 1638 | 10 | 8 種船型、淺港駁船、會計 O(1) 歸集與群組直通 |
| `test_l4c_shipbuilding.py` | 2189 | 11 | L4C 動態造船、軍械外包、三段派班與三帳接口預留 |
| `test_ledger.py` | 1280 | 14 | 錢包分類帳、火星池與方案 A2 分段封存防呆 |
| `test_maritime_network.py` | 122 | 4 | 專項回歸測試 |
| `test_market.py` | 574 | 9 | 城市市場拉桿曲線積分成交與貿易稅分帳 |
| `test_merchant_advisor.py` | 268 | 3 | 高級商人跨城情報過濾與四象限判斷 |
| `test_merchant_owner_parity.py` | 903 | 3 | 專項回歸測試 |
| `test_naval_combat.py` | 844 | 10 | 專項回歸測試 |
| `test_official_procurement.py` | 219 | 3 | 專項回歸測試 |
| `test_official_staple_and_rival_evolver.py` | 338 | 7 | 專項回歸測試 |
| `test_pirate_director.py` | 129 | 3 | 專項回歸測試 |
| `test_polity_governance.py` | 170 | 3 | 專項回歸測試 |
| `test_population.py` | 487 | 10 | 階層滿意度、純整數最大餘數法與 5 步人口流動 |
| `test_pricing.py` | 737 | 13 | 每日消耗量、產能參考與五段價格曲線積分 |
| `test_property_acquisition.py` | 839 | 5 | 專項回歸測試 |
| `test_rival_tycoon_director.py` | 299 | 4 | 專項回歸測試 |
| `test_scenarios_phase5.py` | 648 | 7 | 單城五情境、地段住宅分配與 Step 8→10 異動標記 |
| `test_sea_chart.py` | 160 | 3 | 海圖路徑距離、要衝航道與航行 tick 計算 |
| `test_settlement.py` | 429 | 5 | 每日貨物結算、工坊缺料整數扣帳 0 漂移與守恆 |
| `test_tavern_and_armory.py` | 224 | 4 | 專項回歸測試 |
| `test_trader_advisor.py` | 2421 | 12 | L2 商會顧問循環生成與船隊委任派班 |
| `test_trader_ai.py` | 4630 | 33 | 散商混裝採購、7A 斬倉、7B 調度與帳本增量掃描 |
| `test_warehouse.py` | 176 | 6 | 倉庫雙帳面成本、均價計算與批次槽位介面 |
| `test_world.py` | 783 | 5 | 多城市 24 tick 時鐘與跨海全域雙重守恆 |
| `test_world_data.py` | 1649 | 27 | JSON 資料載入驗證與零 Magic Number／浮點紅線 |

### A5. 核心規格與驗收檔案索引（`docs/`・`config/`）
- **現行唯一經濟規格**：`docs/design/economy_v15.md`（含 §2 四帳業主、§4 八大錢包／方案 A 地租／`100%` 貿易稅、§7.7 城主雙分部會計、§8 D1 擴建與 `G1+G2`、§11.K 驗收紅線）。
- **視覺與歷史規格**：`docs/design/Project-Silver-Image-v1.md`（UI 與美術規格）；`docs/design/economy_v6.md` ～ `economy_v14.md`（歷史封存原檔）。
- **凍結參數設定層**：`config/economy_params.py`（L1/L2 舊單元／Golden 測試共用；L3 起所有世界數值一律由 `data/*.json` 載入）。
- **關鍵驗收報告**：`docs/reports/l4d_v15_verification.md`（L4D 四帳分離與 Python 終版 `l4d-accepted` 360d/5y/12y 驗證）、`docs/reports/perf_memory_opt_verification.md`（減負專項驗證）、`docs/reports/l4c_v14_verification.md`（L4C 基線）。
- **開發交接日誌**：`DEV_LOG.md`（開工僅讀頂端「給 AI 的使用與續寫規範」與最末尾最新驗收條目，省 Token 免掃全文）。

### A6. Godot 4.8 / GDScript 移植層（`godot/`）
| 路徑 | 行數 | 白話職責 |
|---|---:|---|
| `godot/config/city_grid_templates.json` | 20963 | Godot 設定檔 |
| `godot/config/m7_m72_rules.json` | 23 | M7-2 玩家商棧開辦費、六檔無冷卻調產與自動航線預設純整數設定檔 |
| `godot/config/m7_m73_rules.json` | 45 | Godot 設定檔 |
| `godot/config/m7_port_projects.json` | 76 | M7-1 港務大工程設定（疏浚轉深、船廠小→中→大規費／工期／建材與追價，零浮點） |
| `godot/ui/config/audio_config.json` | 164 | Godot 介面／服務模組 |
| `godot/ui/config/city_interior_vfx.json` | 989 | Godot 介面／服務模組 |
| `godot/ui/config/city_regional_biomes.json` | 120 | Godot 介面／服務模組 |
| `godot/ui/config/city_v2_manifest.json` | 3581 | Godot 介面／服務模組 |
| `godot/ui/config/new_game_defaults.json` | 159 | 開局商號預設、三檔本金規模與自動存檔槽數參數 |
| `godot/ui/config/npc_merchant_name_pool.json` | 465 | Godot 介面／服務模組 |
| `godot/ui/config/port_tier_rules.json` | 28 | Lv1～Lv5 港口地標升階建築棘輪規則 |
| `godot/ui/config/sea_map_layout.json` | 201 | 3200×2400 大海圖 16 港＋6 航點座標與尺度設定 |
| `godot/ui/config/ui_frame_specs.json` | 1373 | G8 邊框切片、safe_inset 安全區、三級彈窗尺寸與間距 Token 單一真相（純整數零浮點） |
| `godot/ui/config/ui_theme_palette.json` | 6095 | 44 項美術檔名色票、9-Slice/3-Slice 切片邊距與彈窗幾何 |
| `godot/core/economy/accounting.gd` | 5103 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/buy_orders.gd` | 1126 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/city_expansion.gd` | 2621 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/construction.gd` | 1532 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/ledger.gd` | 812 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/market.gd` | 636 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/market_share.gd` | 728 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/merchant_advisor.gd` | 259 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/population.gd` | 888 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/pricing.gd` | 1059 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/property_acquisition.gd` | 644 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/settlement.gd` | 1082 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/simulation.gd` | 3479 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/warehouse.gd` | 305 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/warehouse_keeper.gd` | 1554 | Godot Headless 純整數模擬核心模組 |
| `godot/core/economy/warehouse_registry.gd` | 101 | Godot Headless 純整數模擬核心模組 |
| `godot/core/io/repo_paths.gd` | 57 | Godot Headless 純整數模擬核心模組 |
| `godot/core/io/strict_json.gd` | 473 | Godot Headless 純整數模擬核心模組 |
| `godot/core/num/big_frac.gd` | 558 | Godot Headless 純整數模擬核心模組 |
| `godot/core/num/big_int.gd` | 848 | Godot Headless 純整數模擬核心模組 |
| `godot/core/num/fixed_point.gd` | 188 | Godot Headless 純整數模擬核心模組 |
| `godot/core/num/int128_math.gd` | 338 | Godot Headless 純整數模擬核心模組 |
| `godot/core/num/int_frac.gd` | 202 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/auto_route.gd` | 3516 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/broker_intel.gd` | 1332 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/broker_macro_stats.gd` | 1519 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/cargo_hold.gd` | 375 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/fleet.gd` | 1927 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/harbor_lighterage.gd` | 600 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/hull_repair.gd` | 679 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/hull_repair_manager.gd` | 562 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/official_staple_service.gd` | 993 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/rival_fleet_evolver.gd` | 1467 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/rival_tycoon_director.gd` | 2980 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/shipbuilding.gd` | 2017 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/trader_advisor.gd` | 1969 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/trader_ai.gd` | 5528 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/trader_intel.gd` | 2158 | Godot Headless 純整數模擬核心模組 |
| `godot/core/shipping/trader_route_planner.gd` | 2249 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/city_grid.gd` | 1978 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/maritime_network.gd` | 478 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/municipal_governance.gd` | 890 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/municipal_rules.gd` | 256 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/naval_combat.gd` | 2207 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/npc_name_pool.gd` | 135 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/official_procurement.gd` | 763 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/pirate_director.gd` | 520 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/player_industry_rules.gd` | 202 | M7-2 玩家商棧、工坊調產與自動航線純整數規則設定載入器 |
| `godot/core/world/polity_governance.gd` | 1605 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/port_projects.gd` | 1293 | M7-1 港務大工程兩階段籌料施工與升階管理器 |
| `godot/core/world/sea_chart.gd` | 783 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/tavern.gd` | 554 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/world.gd` | 5636 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/world_builder.gd` | 1886 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/world_data_loader.gd` | 2116 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/world_data_validator.gd` | 1957 | Godot Headless 純整數模擬核心模組 |
| `godot/core/world/world_save.gd` | 671 | 純整數無損存讀檔總協調器（支援 v1 向後相容與五大紅線校驗） |
| `godot/ui/common/save_load_modal.gd` | 1117 | Godot 介面／服務模組 |
| `godot/ui/components/layered_ship_sprite.gd` | 863 | Godot 介面／服務模組 |
| `godot/ui/components/ui_audio_settings_grid.gd` | 202 | Godot 介面／服務模組 |
| `godot/ui/components/ui_bead_gauge.gd` | 109 | Godot 介面／服務模組 |
| `godot/ui/components/ui_compact_coin_button.gd` | 83 | Godot 介面／服務模組 |
| `godot/ui/components/ui_income_statement.gd` | 251 | Godot 介面／服務模組 |
| `godot/ui/components/ui_ink_divider.gd` | 45 | Godot 介面／服務模組 |
| `godot/ui/components/ui_paper_grid_frame.gd` | 141 | Godot 介面／服務模組 |
| `godot/ui/components/ui_physical_bar.gd` | 297 | Godot 介面／服務模組 |
| `godot/ui/components/ui_plaque_header.gd` | 206 | Godot 介面／服務模組 |
| `godot/ui/components/ui_seal_badge.gd` | 70 | Godot 介面／服務模組 |
| `godot/ui/components/ui_tab_bar.gd` | 154 | Godot 介面／服務模組 |
| `godot/ui/main_menu/main_menu.gd` | 642 | Godot 介面／服務模組 |
| `godot/ui/main_menu/new_game_setup_modal.gd` | 2223 | Godot 介面／服務模組 |
| `godot/ui/services/ai_audit_logger.gd` | 1859 | Godot 介面／服務模組 |
| `godot/ui/services/asset_provider.gd` | 1657 | Godot 介面／服務模組 |
| `godot/ui/services/audio_manager.gd` | 906 | Godot 介面／服務模組 |
| `godot/ui/services/game_session.gd` | 19345 | UI 純整數／BigFrac 會話門面、市場／財報／城建／造船塢與自動航線資料組裝 |
| `godot/ui/services/livelihood_ui_helper.gd` | 1008 | Godot 介面／服務模組 |
| `godot/ui/services/save_slot_manager.gd` | 826 | user://saves/ 自動與手動槽位管理與原子寫入服務 |
| `godot/ui/services/theme_builder.gd` | 1060 | Godot 介面／服務模組 |
| `godot/ui/services/ui_motion.gd` | 415 | Godot 介面／服務模組 |
| `godot/ui/services/ui_registry.gd` | 53 | Godot 介面／服務模組 |
| `godot/ui/world_map/accounting_modal.gd` | 3694 | Godot 介面／服務模組 |
| `godot/ui/world_map/auto_route_map_canvas.gd` | 634 | Godot 介面／服務模組 |
| `godot/ui/world_map/auto_route_modal.gd` | 4079 | M7-2 ③ 自動循環航線雙欄配置彈窗（雙港範本、多站點／純字串限價買賣裝卸、自動修船與環形日誌） |
| `godot/ui/world_map/battle_report_modal.gd` | 565 | Godot 介面／服務模組 |
| `godot/ui/world_map/broker_guild_modal.gd` | 1575 | Godot 介面／服務模組 |
| `godot/ui/world_map/city_info_modal.gd` | 1061 | Godot 介面／服務模組 |
| `godot/ui/world_map/city_interior_view.gd` | 6106 | Godot 介面／服務模組 |
| `godot/ui/world_map/city_life_layer.gd` | 2760 | Godot 介面／服務模組 |
| `godot/ui/world_map/combat_status_tag.gd` | 77 | Godot 介面／服務模組 |
| `godot/ui/world_map/departure_confirm_popup.gd` | 316 | Godot 介面／服務模組 |
| `godot/ui/world_map/dev_console_panel.gd` | 885 | M7-1 開發者測試司浮動面板（反引號開關、合規股東注資＋天數快進） |
| `godot/ui/world_map/fleet_sidebar.gd` | 2062 | Godot 介面／服務模組 |
| `godot/ui/world_map/founding_booklet_panel.gd` | 445 | Godot 介面／服務模組 |
| `godot/ui/world_map/macro_stats_table_view.gd` | 1367 | Godot 介面／服務模組 |
| `godot/ui/world_map/market_trade_modal.gd` | 2268 | Godot 介面／服務模組 |
| `godot/ui/world_map/naval_combat_modal.gd` | 3290 | Godot 介面／服務模組 |
| `godot/ui/world_map/naval_tactical_readout.gd` | 199 | Godot 介面／服務模組 |
| `godot/ui/world_map/notification_feed.gd` | 1190 | Godot 介面／服務模組 |
| `godot/ui/world_map/placeholder_modal.gd` | 182 | 餘下 2 個未開放功能印匾彈窗（市舶司公庫、牙行商會） |
| `godot/ui/world_map/player_housing_modal.gd` | 2070 | M7-2 ⑧ 本號民居院落互動彈窗（三圈限額、立項興建、商棧／船艙雙源直投與 4 階租金明細） |
| `godot/ui/world_map/player_workshop_modal.gd` | 3749 | M7-2 ⑨ 本號工坊實業互動彈窗（特產白名單、建廠直投、六檔無冷卻調產封存與餘料可撐天數） |
| `godot/ui/world_map/port_info_popup.gd` | 1131 | Godot 介面／服務模組 |
| `godot/ui/world_map/price_trend_chart.gd` | 414 | Godot 介面／服務模組 |
| `godot/ui/world_map/sea_map_canvas.gd` | 2009 | Godot 介面／服務模組 |
| `godot/ui/world_map/shipyard_modal.gd` | 3007 | M7-1 ② 造船塢三分頁彈窗（7 款可造船型、修船／拆調併、疏浚／船廠擴建） |
| `godot/ui/world_map/stage2_ui_kit.gd` | 143 | Godot 介面／服務模組 |
| `godot/ui/world_map/system_menu_modal.gd` | 568 | Godot 介面／服務模組 |
| `godot/ui/world_map/tavern_modal.gd` | 498 | Godot 介面／服務模組 |
| `godot/ui/world_map/top_hud_bar.gd` | 485 | Godot 介面／服務模組 |
| `godot/ui/world_map/trade_circle_permit_modal.gd` | 566 | Godot 介面／服務模組 |
| `godot/ui/world_map/warehouse_modal.gd` | 2974 | M7-2 ⑥ 本號商棧貨倉雙分頁彈窗（外港設棧、18 貨倉船免稅互搬、16 港總覽與跳轉捷徑） |
| `godot/ui/world_map/world_map_screen.gd` | 4043 | 大海圖／城內景主控舞台與單一互斥彈窗調度器 |
| `godot/ui/world_map/yamen_treasury_modal.gd` | 2489 | Godot 介面／服務模組 |
| `godot/tests/g10_audio_system_smoke.gd` | 213 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g11_playtest_ux_fixes_smoke.gd` | 285 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g12_trade_map_and_ledger_ux_smoke.gd` | 308 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g13_autoroute_map_and_perf_smoke.gd` | 250 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g13_tick_perf_profiler.gd` | 272 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g14_core_hotspots_profiler.gd` | 472 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g15_dynamic_autoroute_parity_and_ui_smoke.gd` | 396 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g17a_city_grid_parity_and_ui_smoke.gd` | 239 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g17b_city_build_ui_smoke.gd` | 352 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g18_perf_and_fastsave_smoke.gd` | 404 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g20_playtest_polish_and_ui_subtraction_smoke.gd` | 320 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g21_smart_autoroute_parity_and_ui_smoke.gd` | 447 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g22_city_grid_80x40_and_rotation_smoke.gd` | 214 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g23_city_interior_visuals_and_life_smoke.gd` | 480 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g24_naval_combat_2_0_parity_and_ui_smoke.gd` | 411 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g25_city_road_depth_housing_and_livelihood_smoke.gd` | 276 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g26_three_tier_maritime_and_rival_setup_smoke.gd` | 346 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g27_rival_tycoon_director_and_urgent_ui_smoke.gd` | 187 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g27a_merchant_owner_parity_smoke.gd` | 739 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g27b_property_acquisition_ui_smoke.gd` | 157 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g27ba_property_acquisition_smoke.gd` | 589 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g28_governor_privileges_and_ui_smoke.gd` | 212 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g28a_governor_core_infra_smoke.gd` | 681 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g29_full_ecosystem_closeout_smoke.gd` | 384 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g30a_playtest_hotfix_smoke.gd` | 349 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g30b_standing_and_city_guide_smoke.gd` | 240 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g31a_warehouse_keeper_and_procurement_smoke.gd` | 324 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g31b_steward_comms_networth_and_ux_smoke.gd` | 291 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g32a_core_balance_rival_and_ux_smoke.gd` | 564 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g32b_living_world_setup_and_deai_ui_smoke.gd` | 188 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g33_ever_normal_balance_absorption_and_ux_smoke.gd` | 229 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g34a_core_mobility_economy_accounting_parity.gd` | 383 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g34b_seamap_maneuver_and_ledger2_smoke.gd` | 354 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g34c_trade_circle_and_full_deai_smoke.gd` | 289 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g36a_save_autoroute_ui_smoke.gd` | 365 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g36b_scarcity_payback_and_canal_smoke.gd` | 246 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g37_ui_subtraction_history_and_ai_logger_smoke.gd` | 408 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g38_w1a_dualcore_and_audit_smoke.gd` | 732 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g38_w1b_city_v3_render_smoke.gd` | 410 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g38_w1c_naval_spectacle_smoke.gd` | 548 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g38_w1d_ux_stopbleeding_smoke.gd` | 460 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g38_w2a_bridges_smoke.gd` | 538 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g38_w2b_market_share_ui_smoke.gd` | 328 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g38_w2c_workshop_ui_smoke.gd` | 480 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g39_w1a_ai_difficulty_tuning_smoke.gd` | 256 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g39_w1b_intel_demographics_demand_smoke.gd` | 315 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g39_w2a_market_broker_ui_smoke.gd` | 201 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g39_w2b_gazetteer_autoroute_ui_smoke.gd` | 248 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g39_w2c_citycard_seamap_demo_smoke.gd` | 264 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g40_founding_booklet_and_fixes_smoke.gd` | 169 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g41_balance_telemetry_v3_smoke.gd` | 294 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g42_p2_playtester_ux_smoke.gd` | 461 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g42_p4_native_geometry_gate.gd` | 319 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p1_ux_stopbleeding_smoke.gd` | 421 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p2_economy_and_ai_balance_smoke.gd` | 277 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p3_ux_polish_and_safeguards_smoke.gd` | 307 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p4_combat_autoroute_ui_smoke.gd` | 252 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p8_batch1_smoke.gd` | 303 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p8_batch2_smoke.gd` | 199 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p8_batch3_smoke.gd` | 316 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g43_p8_batch4_smoke.gd` | 197 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g6b_batch1_saveload_parity.gd` | 396 | G6B 純整數存讀檔 10 天逐位元 0 raw 對照與防竄改測試 |
| `godot/tests/g6b_batch2_ui_saveload_smoke.gd` | 454 | G6B 三商船開局設置、系統選單與存讀檔 UI 煙霧測試 |
| `godot/tests/g7a_batch1_port_projects_parity.gd` | 721 | M7-1 批次一：7 船資格、雙軌籌料疏浚擴建、直接調艦與 15 日 0 raw 對照 |
| `godot/tests/g7a_batch2_shipyard_ui_smoke.gd` | 840 | M7-1 批次二：造船塢三分頁、三入口、拆調併與存讀檔 UI 閉環煙霧測試 |
| `godot/tests/g7b_batch1_core_parity.gd` | 709 | M7-2 批次一：外港開棧、工地免稅直投原子撤單、六檔調產、自動航線日誌與 15 日 0 raw 對照 |
| `godot/tests/g7b_batch2_industry_warehouse_ui_smoke.gd` | 711 | M7-2 批次二：雙分頁商棧、本號住宅／工坊建構直投調產與隔離存讀檔 UI 煙霧測試 |
| `godot/tests/g7b_batch3_autoroute_ui_smoke.gd` | 456 | M7-2 批次三：自動循環航線雙欄、純字串限價、雙港範本、虛線預覽與隔離存讀檔 UI 煙霧測試 |
| `godot/tests/g7c_batch1_core_and_ui_stability.gd` | 1080 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g7c_batch2_yamen_mayor_ui_smoke.gd` | 415 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g7c_batch3_broker_guild_ui_smoke.gd` | 312 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g9b_batch3_stage2_ui_smoke.gd` | 243 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g9b_dev_naval_sandbox_smoke.gd` | 140 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g9b_stage2_core_parity.gd` | 471 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g9c_batch1_macro_stats_parity.gd` | 279 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g9c_stage3_dual_ledger_and_market_smoke.gd` | 253 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/g9d_stage4_autoroute_pipeline_and_ui_smoke.gd` | 477 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/golden_runner.gd` | 307 | 31 套／378,201 項核心黃金跨語言 0 誤差總回歸跑者 |
| `godot/tests/m1_suites.gd` | 365 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m2_suites.gd` | 584 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3a_hull_repair_suite.gd` | 312 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3a_lighterage_suite.gd` | 135 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3a_market_suite.gd` | 324 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3a_settlement_suite.gd` | 325 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3a_suites.gd` | 23 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3b_fleet_suite.gd` | 729 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3b_population_suite.gd` | 306 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3b_suites.gd` | 158 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m3b_trader_advisor_suite.gd` | 308 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4a_auto_route_suite.gd` | 587 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4a_buy_orders_suite.gd` | 700 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4a_construction_suite.gd` | 630 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4a_shipbuilding_suite.gd` | 929 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4a_suites.gd` | 23 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4b_suites.gd` | 18 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4b_trader_dispatch_suite.gd` | 1661 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4b_trader_liner_expansion_suite.gd` | 1536 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4b_trader_planner_suite.gd` | 915 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4c_accounting_suite.gd` | 789 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4c_broker_intel_suite.gd` | 630 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4c_merchant_advisor_suite.gd` | 263 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4c_simulation_suite.gd` | 1117 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m4c_suites.gd` | 23 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m5_city_expansion_suite.gd` | 822 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m5_scorecard_runner.gd` | 1104 | 16 城 Scorecard 總體檢報表器（360 天雲端長跑與 17 紅線驗證） |
| `godot/tests/m5_suites.gd` | 18 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m5_world_data_suite.gd` | 518 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m5_world_suite.gd` | 690 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m6_batch1_smoke.gd` | 427 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m6_batch2_seamap_smoke.gd` | 414 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m6_batch3_market_smoke.gd` | 479 | Godot 黃金比對或無頭 UI 煙霧測試 |
| `godot/tests/m6_ui_smoke_runner.gd` | 1462 | M6 + G6B + G7A + G7B 雲端 CI UI 煙霧總測試（godot-ui-smoke） |

### A7. 視覺與輔助工具鏈（`tools/`）
| 路徑 | 行數 | 白話職責 |
|---|---:|---|
| `tools/analyze_balance_log.py` | 777 | 視覺或開發輔助工具腳本 |
| `tools/calibrate_g36b_economy.py` | 455 | 視覺或開發輔助工具腳本 |
| `tools/visual/aesthetic_linter.py` | 720 | 量化審美 5 大紅綠燈閘門＋6 題是非自檢計分卡產生器（工具三＋工具七） |
| `tools/visual/aesthetic_thresholds.json` | 80 | Python 審美體檢獨立浮點閾值、核准色盤與動態渲染黑名單規則 |
| `tools/visual/blender_turntable_check.py` | 167 | Blender 3D 四宮格正交預覽、Z≈0 接地與 80% 巷弄退縮檢查器（工具六） |
| `tools/visual/check_gdscript_dynamic_calls.py` | 318 | 視覺或開發輔助工具腳本 |
| `tools/visual/check_strict_json.gd` | 58 | 視覺或開發輔助工具腳本 |
| `tools/visual/frame_stress_sheet.py` | 357 | 九宮格／三宮格極端比例拉伸壓力表 Contact Sheet 產生器（工具四） |
| `tools/visual/generate_ci_visual_summary.py` | 332 | 視覺或開發輔助工具腳本 |
| `tools/visual/process_g43_p8_batch4_art.py` | 431 | 視覺或開發輔助工具腳本 |
| `tools/visual/repo_hygiene_and_orphan_audit.py` | 253 | 視覺或開發輔助工具腳本 |
| `tools/visual/run_snapshots.sh` | 53 | 依最大解析度啟動 xvfb-run + Godot 4.8 軟體渲染截圖之薄封裝腳本 |
| `tools/visual/run_visual_gate.sh` | 103 | 一鍵雙解析度視覺自檢閘門（串聯截圖→X光→審美體檢，支援 --enforce 硬攔截） |
| `tools/visual/ui_asset_and_code_audit.py` | 800 | 美術貼圖像素／色盤／光影／9-Slice 實測、UI 壞味道／黑名單掃描與舊測試斷言盤點工具（工具 A） |
| `tools/visual/ui_snapshot_runner.gd` | 1211 | Godot 無頭 OpenGL3 真渲染截圖與可見 Control 節點樹 JSON 匯出器（支援 empty/normal/stress 三態） |
| `tools/visual/ui_xray_overlay.py` | 427 | UI X 光紅線除錯疊圖器（安全區綠框、越界／重疊／裁切紅塊、間距黃尺，工具二） |
| `tools/visual/verify_maritime_network.py` | 260 | 視覺或開發輔助工具腳本 |
| `tools/visual/visual_diff_gate.py` | 152 | 純 Pillow+NumPy 視窗化 SSIM/MAE 視覺回歸差異閘門與三聯熱力圖（工具五） |
| `tools/visual/widget_gallery_scene.gd` | 582 | 視覺或開發輔助工具腳本 |

## B. 每小時 Tick 與每日結算（Steps 1–11）呼叫拓撲

```text
MultiCityWorld.advance_tick (world.py:L2239) [每日 24 ticks]
 ├─ 0. 船塢待建排程啟動 -> ShipbuildingManager.activate_pending_orders (shipbuilding.py:L1395)
 ├─ 1. 海上航行與靠港 -> 郵袋雙向同步牙行 + HullRepair 損耗/進塢 + Lighterage 淺港駁船 + 船隊屬性快取檢查
 ├─ 2. 停港散商貿易決策 -> trader_ai.plan_trade_route (trader_ai.py:L2863) -> 市場/版本化急單成交 -> AccountingEngine
 └─ 3. 第 24 tick 同步日結 -> _run_world_daily_settlement (world.py:L1925)
     ├─ Steps 1–8: SingleCitySimulation.advance_day_steps_1_to_8 (simulation.py:L1742)
     │   ├─ Step 1: 鎖定開盤市價 ＋ 地段優先雙指標住宅住滿 (_build_housing_occupancies)
     │   ├─ Steps 2–5: 居民供應/付款 ＋ 工坊同配方批次領料整數扣帳/入庫 ＋ 活躍工地補料 ＋ 工資租金 (settlement.py:L305)
     │   ├─ Steps 6–7: 滿意度更新 ＋ 純整數 divmod 五步人口流動 (population.py:L432)
     │   └─ Step 8: 工地完工落成啟用 ＋ 暫行更新消耗參考（建立 Step 8→10 異動標記）
     ├─ Step 9: D1 每週錯開城市擴建/降產/重啟 (city_expansion.py:L2032)
     ├─ Step 9.5: L4C 造船本港直購/掛單/開工/完工 (shipbuilding.py:L1515)
     ├─ Step 10: finalize_day_step_10 (simulation.py:L2068)（未異動則沿用消耗參考，仍必重算開盤價 ＋ 單城守恆）
     └─ Step 11: 會計群組小計直通 (accounting.py:L2767) ＋ 船員日薪 ＋ 顧問週檢 (trader_advisor.py:L1235) ＋ 全世界雙重守恆
```

## C. 日後移植 Godot / GDScript 建議分層順序

依執行期實際依賴拓撲由底層（無依賴）往上搬遷，便於逐層對照 Python `0` 誤差驗證：
- **Layer 0（零依賴數值與海圖基石；GDScript 直接採用 64-bit 整數替代 Fraction）**：`city_grid`、`fixed_point`、`sea_chart`
- **Layer 1（錢包分類帳與分段封存、五段純有理數定價曲線、倉庫雙帳面均價）**：`ledger`、`maritime_network`、`pricing`、`warehouse`
- **Layer 2（淺港駁船、船體損耗維修、市場搓合、工坊批次日結、顧問循環生成）**：`harbor_lighterage`、`hull_repair`、`market`、`market_share`、`settlement`、`trader_advisor`
- **Layer 3（船隊屬性快取、純整數 5 步人口流動與平手規則）**：`fleet`、`population`
- **Layer 4（自動循環航線限價求解、版本化收購急單簿）**：`buy_orders`、`naval_combat`、`official_staple_service`、`tavern`
- **Layer 5（活躍工地管理、L4C 動態造船、跨城散商 AI 主決策）**：`construction`、`official_procurement`、`shipbuilding`
- **Layer 6（獨立會計、牙行延遲情報、高級商人情報過濾、單城每日模擬器）**：`accounting`、`auto_route`、`polity_governance`、`rival_fleet_evolver`、`simulation`、`warehouse_keeper`
- **Layer 7（D1 城市動態擴建、24 tick 世界總時鐘）**：`pirate_director`、`property_acquisition`、`trader_ai`
- **Layer 8（跨引擎 JSON 資料載入與世界組裝器（最末接線））**：`broker_intel`、`merchant_advisor`、`rival_tycoon_director`、`world`
- **Layer 9（高階組合與決策／資料組裝層（第 9 層））**：`broker_macro_stats`、`city_expansion`
- **Layer 10（高階組合與決策／資料組裝層（第 10 層））**：`world_data`

## D. 已驗證效能與記憶體護欄（後續專項勿破壞）

- **長跑分類帳滾動封存（`ledger.py`）**：啟用封存後保留獨立分段重播與單調全域序號游標，過期序號必拋例外。
- **工坊與急單防漂移（`settlement.py` / `buy_orders.py` / `fleet.py`）**：領料嚴守 `workshop_id` 順序逐座整數扣帳；調價／入出庫／損耗修船即時使版本或快取失效。
- **Step 8→10 異動標記（`simulation.py`）**：僅跳過無異動時的消耗／產能規模重算，開盤市價仍每日依最新庫存更新。
