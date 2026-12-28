# AI 視覺回饋與審美自檢工具鏈規格（讓 Agent 長出眼睛）

Coding Agent 在開發 UI 與 3D 資產時最大的盲區是「寫完代碼看不到畫面」。本文件定義一套在本地自動執行的**視覺診斷工具鏈（`tools/visual/`）**，將抽象的「好不好看、有沒有壓線、有沒有殘留廢字」轉化為**可讀的截圖、X 光紅線標註圖與量化體檢分數**。

---

## 一、核心運作閉環（Visual Feedback Loop）

Agent 每次修改 UI 或 3D 腳本後，**不得直接回報完成**，必須先跑完以下自動閉環並親自讀取檢視產出圖檔：

1. 修改程式碼或版面配置
2. `[工具 1]` 無頭渲染多狀態截圖與節點座標樹（`ui_snapshot_runner.gd`）
3. `[工具 2]` 輸出「X 光紅線」除錯標註圖（`ui_xray_overlay.py`）
4. `[工具 3]` 執行量化審美與黑名單體檢儀（`aesthetic_linter.py`）
5. `[工具 4]` 執行基準圖像素差異對比（`visual_diff.py`）
6. 若有任何紅燈或目視瑕疵 → 直接讀取報錯與標註圖自行修復 → 重跑閉環直到全綠

統一一鍵入口：`tools/visual/run_visual_gate.sh`（所有暫存圖與 JSON 統一輸出至 `artifacts/`，不污染 Git 倉庫）。

---

## 二、六大診斷工具規格

### 1. 多狀態自動截圖拍攝器（`tools/visual/ui_snapshot_runner.gd`）
- **實作方式**：在 `xvfb-run` 虛擬顯示下以非 `--headless` 模式啟動 Godot 真實渲染管線，透過 `Viewport.get_texture().get_image().save_png()` 擷取真實畫面，並同步匯出所有可見 `Control` 節點的 `Rect2` 全域座標、字級、顏色、貼圖路徑與實際渲染文字至同名 `.json`。
- **強制拍攝矩陣**：雙解析度（`1920x1080` 與 `2560x1440`）× 三種極端資料狀態（`empty` 空態、`normal` 標準態、`stress` 極限長文爆倉態）。

### 2. UI「X 光紅線」除錯疊圖器（`tools/visual/ui_xray_overlay.py`）
- **實作方式**：結合截圖 `.png`、節點樹 `.json` 與 `godot/ui/config/ui_frame_specs.json`，在畫面上疊加三色診斷圖層：
  - **亮綠框**：面板與母圖扣除 `safe_inset` 後的合法內容安全區（不可壓到青銅回字包角與內緣凹陷陰影）。
  - **半透明紅塊＋粗紅框＋像素誤差值**：越過安全區（壓框）、兄弟節點非法重疊（撞字）或文字超出容器寬高（擠扁裁切）。
  - **黃色間距標尺**：檢核元件間距是否對齊 `6px / 12px / 24px` 階梯。

### 3. 量化審美與廢字黑名單體檢儀（`tools/visual/aesthetic_linter.py`）
針對每張截圖與節點樹輸出結構化體檢報告，任一硬指標失敗即回傳非零退出碼：
- **畫面呼吸感（留白率）**：`normal / stress` 合法區間 `25%～72%`（`empty` 空態上限放寬至 `<= 75%`）。
- **文字可讀性**：正文 `>= 14px`、輔助說明 `>= 12px`、標題 `>= 20px`，文字與底板 WCAG 對比度 `>= 4.5:1`。
- **色盤合規度**：核對「淡底重器」（古宣紙 `#F7F2E7` / `#F2ECE0`、舊竹紙 `#EFE6D5`、深炭墨 `#2B2623`、青銅金 `#9C7A44`、暗朱紅 `#A63D33`、青瓷綠 `#4A6B5D`），高飽和霓虹色或大面積純黑 `#000000`／純白 `#FFFFFF` 超過 `1%` 亮紅燈。
- **反扁平／反清單化檢測**：攔截未授權的大面積純色 `StyleBoxFlat`（如黑底表頭、原生黑底 `OptionButton`／`LineEdit`）與連續超過 3 行的純文字 `Key: Value` 流水帳。
- **渲染文字黑名單必殺**：攔截所有可見元件上的開發期廢字、教學提示、快捷鍵括號與符號，包含 `/`、`／`、`|`、`｜`、`Tab:`、`空白鍵:`、`Space:`、`[1]`、`[2]`、`[3]`、`[-]`、`[+]`、`[Enter]`、`[Esc]`、`點擊任意處`、`（教學）`、`TODO`、`DEBUG` 等。

### 4. 基準圖像素差異對比器（`tools/visual/visual_diff.py`）
- 比對當前截圖與核准基準圖（Golden Baseline），輸出並排差異熱力圖（`diff_heatmap.png`），防止修改單一彈窗時意外破壞全域頂欄、右側船隊欄或字體設定。

### 5. 九宮格／三宮格拉伸壓力測試表（`tools/visual/frame_stress_sheet.py`）
- 讀取 `godot/ui/config/ui_frame_specs.json`，將所有框體、按鈕、木匾、頁籤與橫樑母圖疊上 `texture_margin`（藍線）與 `safe_inset`（紅虛線），並一次模擬極扁橫條、極窄直欄與大彈窗三種極限比例拉伸，供匯入新母圖時一眼確認包角零變形、邊框零白邊。

### 6. 貼圖資產與 UI 程式碼靜態審計器（`tools/visual/ui_asset_and_code_audit.py`）
- 批次掃描 `godot/assets/art/UI/` 所有 PNG 的尺寸、Alpha 通道、邊緣半透明白霧（De-halo）與左上 45° 受光梯度，並靜態掃描 `godot/ui/` 內殘留的 `StyleBoxFlat`、未貼皮原生控制項與硬編碼舊色碼。
