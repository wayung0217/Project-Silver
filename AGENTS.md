# AGENTS.md — 《白銀世紀》（Project-Silver）開發規範

本檔案定義 AI 代理人在本專案中的硬性工作規則，所有開發、測試與匯報皆須嚴格遵守。

## 一、規格遵循

1. **唯一規格來源**：`docs/design/economy_v15.md` 是經濟、居民、多城船運、城市動態擴建、F2 牙行延遲情報系統、散商 AI 模組化重構、L4B 船體自然損耗／船塢維修、L4B.2 史實船型／吃水淺港駁船／獨立會計損益模組、L4C 船塢吃實體建材動態造船系統與 L4D 市政金庫四帳分離／方案 A 定額地租／P2-A/R1 地產校準／`100%` 貿易稅進公庫／城主雙分部會計系統的唯一規格（保留 `docs/design/economy_v6.md`、`docs/design/economy_v7.md`、`docs/design/economy_v8.md`、`docs/design/economy_v9.md`、`docs/design/economy_v10.md`、`docs/design/economy_v11.md`、`docs/design/economy_v12.md`、`docs/design/economy_v13.md` 與 `docs/design/economy_v14.md` 原檔不覆蓋）。規格中標記【已定】的內容不得更改。另 `docs/design/Project-Silver-Image-v2_1.md`、`docs/design/ui_assembly_contract.md`、`docs/design/ui_ux_overhaul_master_spec.md`、`docs/design/ui_ext_masters_import_guide.md` 與 `docs/design/ui_visual_toolchain_spec.md` 為專案視覺美術、器物積木組裝、去 AI 感重構與視覺自檢工具鏈之正式規格（保留 `docs/design/Project-Silver-Image-v1.md` 歷史原檔不覆蓋），與上述經濟／模擬唯一規格分開管理。
2. **嚴禁自行假設**：凡規格未寫明、有歧義或互相矛盾之處，必須先向使用者提問，不得自行假設或替使用者決定。
3. **提問必附建議**：每次向使用者提問時，必須同時附上你的建議及理由。
4. **範圍外機制須停下確認**：市長選舉流程、市政金庫依盈餘上貢政權（`CITY_TREASURY -> GOV`）、玩家手動城建介面、擴建城牆、城市主動疏浚航道或升級造船廠決策介面、海上中途改道、海盜／海戰與火器火炮內部機制、修船實體耗材開啟、長期破產後果（D2）與玩家倉庫容量上限（D3）不在本階段（L4D / Python 核心終版）規格範圍內；開發做到相關部分時，必須停下來詢問使用者（並於 Godot 移植階段依核定路線圖分期推進）。

## 二、禁止 Magic Number

5. **禁止硬編碼遊戲數值**：程式碼中不得直接寫入任何具有遊戲意義的數值，包括但不限於門檻、比率、彈性、稅率、速度、上限、初始值等。
6. **集中管理與標註**：所有這類數值必須定義為有意義命名的常數或參數——L1／L2 凍結分支置於 `config/`，L3 起集中放置於 `data/`（JSON 嚴禁使用浮點數，一律採整數或十進位字串）——並註明**用途**、**單位**及**來源**（標註為「規格已定」或「待定」佔位）。`godot/config/*.json` 與 `godot/ui/config/*.json`（含後續新增之 `ui_frame_specs.json`）同樣受零浮點紅線約束，嚴禁出現任何 JSON 浮點數（邊距、毫秒如 `duration_ms: 180`、透明度百分比如 `alpha_pct: 55` 一律存為整數，由 `godot/ui/` 表現層 GDScript 執行期換算；Python 視覺審美體檢閾值獨立置於 `tools/visual/`）。
7. **唯一例外範圍**：只有 `0` 和 `1` 在純數學或程式邏輯用途時可以例外（例如迴圈起點、計數加一、空值初始化）。若它們代表遊戲規則（例如「每人一份勞力」），同樣必須命名並集中管理。
8. **未定數值一律佔位**：規格未提供的數值一律以「待定」佔位，不得自行決定數值。
9. **嚴禁偷懶與捷徑（Anti-Hack）**：嚴禁為了省事而使用硬湊的全局固定值、priority hack 或臨時捷徑替代結構正確的設計（例如：明明各貨物應隨基準價按比例或個別設定，就不得用單一固定金額敷衍佔位）。

## 三、實作規範

10. **Headless 優先與分支定位**：於 `L1-Testing`（單城核心，已凍結）、`L2-MultiCity-Shipping`（多城與船運擴充，已凍結）、`L3-WorldData-Balance`（資料檔與靜態校準，已封存）、`L3B-City-Expansion`（D1 動態擴建與封存重啟，已驗收封存）、`L4A-Broker-Intel`（F2 牙行延遲情報完整版基線，已封存於 `l4a-intel-baseline`）、`L4A-Trader-Refactor`（散商 AI 模組化重構、防扎堆與邊陲港穩糧，已驗收封存於 `l4a-accepted`）、`L4B-Hull-Wear-Repair`（船體自然損耗與進港船塢維修，已驗收封存於 `l4b-accepted`）、`L4B2-Ships-Lighterage-Accounting`（8 種史實特色船型、吃水與淺港駁船系統、獨立會計損益模組與經濟重測，已驗收封存於 `l4b2-accepted`）、`L4C-Dynamic-Shipbuilding`（船塢吃實體建材動態造船、軍械過渡規則、三級船廠錨點、市政金庫預留與吃水三段派班，已驗收封存於 `l4c-accepted`）、`L4C-Perf-Memory-Optimization`（效能與記憶體模組化減負專項、帳本分段滾動封存、工坊批次扣帳與倉庫地圖建置，已驗收封存於 `perf-opt-accepted`）及 `L4D-Municipal-Treasury-Split`（市政金庫四帳分離、方案 A 定額地租、P2-A/R1 地產校準、`100%` 貿易稅進公庫與城主雙分部會計，已驗收封存於 `l4d-accepted`）實作不帶畫面的 Python 參考模擬核心（Python 參考模擬核心已於 `l4d-accepted` 完成最終定版並凍結為跨語言黃金對照基準，後續將於同倉庫 `godot/` 子資料夾正式以 GDScript 開發），結算順序嚴格按照 `docs/design/economy_v15.md`。Godot 核心模擬層 `godot/core/**` 已於 `g7c-accepted`（`0e18514`）完成零浮點移植封存，與 `src/silver_sim/**`、`tests/**`、`data/**`、`.github/**` 同列凍結保護區；UI 一律透過 `godot/ui/services/game_session.gd` 純整數／`BigFrac` 門面讀寫業務資料（嚴禁將業務金額轉 `float`），且任何 UI 重構**嚴禁退化 M7-3「動態列表鍵值／物件池原地更新（跨 Tick 清單鍵值未變時禁 `_clear_children()` / `queue_free()` 拆毀按鈕，亦禁在 `OptionButton` 展開時 `.clear()`）」與 `LineEdit` 聚焦時對反引號 `DevConsolePanel` 的防搶鍵保護**。
11. **完整測試覆蓋**：每個系統都要有測試，並必須覆蓋 `docs/design/economy_v15.md` 第 11 節的全部核對項。
12. **每輪自動檢查金錢與貨物守恆**：每一輪模擬都必須自動檢查並驗證：`所有錢包淨變動 + 火星池淨變動 = 0`（並同步檢查全海圖倉庫、在港／在途船艙與建築施工消耗之全世界貨物守恆）。
13. **分階段驗收**：每次只做一個階段；完成並經使用者驗收後，才能進入下一階段。
14. **長天數模擬優先使用 GitHub Actions**：凡屬長天數模擬、多組壓測或完整 360 天／多年期體檢驗證，盡可能交由 GitHub Actions（`.github/workflows/ci-and-stress.yml`）於雲端執行並讀取產出報告／Artifacts，避免在 Antigravity 本地環境長時間跑模擬，以節省 Antigravity 的使用額度與運算流量；本地僅保留快速單元測試、靜態型別檢查與必要的小規模短天數排查。分批開發時，中間小批次僅做本地測試與本地 `git commit`，整個 `"G*"` 分支收官時才執行唯一一次 `git push`；嚴禁執行 `gh run watch` 輪詢等待；更新 `DEV_LOG.md` 時僅准讀取檔頭與檔尾各 25 行（禁讀全文）。
14a. **優先查閱倉庫地圖（省 Token 導航）**：新對話開工做唯讀盤點時，**優先閱讀 `docs/REPO_MAP.md`** 定位目標檔案、關鍵符號與精確行號（避免對數千行大檔進行無謂全檔掃描）；若該階段新增、刪除或拆分模組（含 `tools/` 工具腳本），結案前必須重跑 `PYTHONPATH=src python3 scripts/gen_repo_map.py` 同步更新 `docs/REPO_MAP.md`（`tools/` 亦須納入自動索引）。

## 四、匯報規範

15. **語言**：一律使用繁體中文。
16. **誠實區分驗證狀態**：匯報時必須清楚區分以下四類內容，沒有實際執行過的項目不得寫成已驗證：
    - 已執行並通過的測試
    - 推論
    - 假設
    - 未完成的工作

    若未解釋的結果可能改變本階段的驗收結論，須在建議驗收前說明它影響哪項驗收目標，以及哪些判斷仍未驗證。
17. **淺白溝通**：使用者沒有編程底子，所有匯報、解釋與提問一律使用淺白言語，避免堆砌程式術語；提問時必須同時提出建議方案並附帶理由。

## 五、UI 美術組裝、文案禁忌與視覺自檢契約

18. **禁裸寫樣式與強制器物積木**：正式遊戲介面嚴禁臨時建立無材質的 `StyleBoxFlat`、純色 `ColorRect`（僅中央彈窗暖深墨壓暗遮罩 `#0E0A07` 與場景過場暖暗幕 `#14100C` 例外）、純黑底白字表頭、CSS 亮黃頂線頁籤或原生黑底 `OptionButton`；所有字體、字色與控制項必須繼承全域 `Theme` 並由專案核定母圖與 7 張 `UI_EXT` 器物母圖封裝之核心積木（`PanelFrame`、`ModalHeader`、`InsetWell`、`TactileButton`、`SectionDivider`、`StatBadge`）組裝，統一維持左上 45° 受光與右下柔和落地陰影，嚴禁覆寫純黑 `#000000` 或刺眼純白 `#FFFFFF`。所有邊框貼圖之 `texture_margin` 與 `safe_inset` 統一鎖定於 `godot/ui/config/ui_frame_specs.json`（純整數），純背景與裝飾貼圖節點必加入 `ui_decorative` 群組，動態排版嚴禁將內容邊距縮減至低於 `safe_inset`（反引號開發者測試面板 `dev_console_panel.gd` 豁免器物換裝與 `UIMotion`）。
19. **去網頁清單化與空間呼吸契約**：同一區塊內嚴禁連續出現超過 3 行「左側純文字標題＋右側純數字」清單；比例／上限類數據強制使用包於 `InsetWell` 內的實體進度條（健康／滿載態採松石綠 `#3B6E5C` 或鍛打青銅金，低值轉琥珀赭／硃砂紅，嚴禁死灰色滿血條），基礎屬性類使用 `StatBadge`，庫存／槽位與建材需求強制使用商品小圖示＋固定凹槽格陣列（空位顯示凹陷空槽，缺料數字標暗朱紅 `#A63D33` 並自動置灰立項按鈕）。彈窗依內容分為大／中／小三級尺寸，嚴守三級間距階梯（微間距 `4~6px`、組內 `10~12px`、組間 `20~24px`）、外框 `safe_inset` 內額外 `10~14px` 留白、`InsetWell` 內距 `8~10px`、正文最小 `14px`／輔助字最小 `12px`（文字對底板 WCAG 對比度 `>= 4.5:1`）；單一面板常態與滿載（`normal` / `stress`）底板留白率須介於 `25%～65%`（極端空倉 `empty` 態上限放寬至 `<= 70%`）。
20. **禁 AI 式囉嗦文案與標點黑名單**：《港口雙價市場》鎖定路線 1B 單行銅牌快按（`UI_EXT_03`），不可買賣時直接降透明度至 `0.30～0.35` 呈極淡空槽（細節僅放滑鼠懸停 Tooltip），**嚴禁在按鈕上印出 `無法購買`、`無現貨`、`銀不足`、`滿艙`、`無持倉` 等防呆原因廢字**（須同時保留切換「停泊船艙／本號商棧 `CHANNEL_MARKET_WH`」交易目標之核心功能）。全遊戲正式視窗嚴禁出現：管線 `|` 串接屬性文字牆、`•` 簡報圓點條列、機械複製紅方印（如 `[市][勢][編][貨]`）、現代網頁左側 `3px` 紅豎線、「一、二、三、四」國字公文雙重前綴、WinForms 式底部 `就緒` 狀態列、關閉鈕 `(Esc)` 贅字、外露內部變數（如 `player_fleet_1`）及正式畫面外露之 QA 對帳除錯字串（如 `現金調解`、`無誤`，此類僅限 Debug 層）。
21. **集中化 `UIMotion` 與視口焦點互斥**：嚴禁在業務腳本直接以 `visible = true/false` 硬切面板；所有側欄、中央彈窗、同面板分頁與大場景過場統一呼叫 `UIMotion`（強制先 `kill()` 舊 Tween、縮放前鎖定中心 `pivot_offset`、退場瞬間鎖定滑鼠輸入、結束回呼強制歸零；嚴禁卡通彈跳 `TRANS_BOUNCE` / `TRANS_ELASTIC`，並支援 `UIMotion.instant_mode = true` 供無頭測試瞬間到位）。開啟中央彈窗時必鋪設 `55%` 暖深墨背景壓暗遮罩（`#0E0A07`）並自動壓暗或收折右側船隊欄；大海圖相機安全視口右界須扣除右側常駐船隊欄寬度，且當前已處於大海圖時頂欄「大海圖」按鈕不得常亮搶焦。
22. **G8 階段排除與凍結邊界**：`city_interior_view.gd` 現有城內等角程序化網格與左上／左下底圖浮框，以及市舶司「去西式市長選舉化」之官商／甲必丹玩法制度重設計，於本階段維持凍結不改（`yamen_treasury_modal.gd` 僅執行相同器物母圖換裝與版面／文案去 AI 感重構）。
23. **無頭幾何斷言與視覺 X 光必過閘門**：任何 UI 改動在匯報完成前，必須開啟 `UIMotion.instant_mode = true` 於 `1920×1080` 與 `2560×1440` 雙解析度通過 5 條自動化斷言（`safe_inset` 安全區內包、同層互動元件零重疊、`size >= get_combined_minimum_size()` 零文字擠壓、視口防溢位、黑名單禁用廢字零殘留），並完整執行 `tools/visual/` 視覺回饋閉環（`empty / normal / stress` 三態截圖、X 光紅線標註疊圖、量化審美體檢全綠，以及 6 題是非自檢計分卡全數 `YES`）。未實際跑過上述工具閉環之項目，依第 16 條一律列為「未完成的工作」。

