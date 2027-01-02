# 《白銀世紀》（Project-Silver）UI 器物母圖包（7 張定案版）使用與匯入說明

**適用範圍**：大海圖 HUD、港口市場、帳房財報、城內景及 M7 新增之船塢／市舶司／手動城建／總督選舉等所有正式彈窗。  
**對齊基準**：《美術與畫面架構規格書 v2.0》「淡底重器」雙軌媒材法則 ＋ 《UI 去 AI 塑膠感與手繪器物母圖補完規格備忘錄》。  
> **實機入庫路徑註記（2026-12-19）**：實際倉庫匯入統一將全部正式 UI PNG（含 7 張 `UI_EXT`、5 張預切圓珠與補生小零件）平放收斂於 `res://assets/art/UI/`（不另拆 `UI_EXT/` 或 `beads_sliced/` 子資料夾），並由 `godot/ui/config/ui_frame_specs.json` 統一索引。

---

## 一、背景說明：為何從原備忘錄「6 項」變為「7 張母圖」？

1. **問題背景（消除 AI 網頁塑膠感）** 在 M6 `9ed14c0` 實機 `2560 × 1440` 檢視中，外框與貨物已具備「工筆炭墨鐵線描＋礦物水彩」質感，但框內的標題條、分頁槽、交易按鍵、貨名下方進度方塊、分隔線與價格折線底框仍由引擎以 `StyleBoxFlat` 純色幾何塊繪製，導致框裡框外出現明顯畫風斷層與 SaaS 後台網頁感。

2. **為何本次實際交付 7 張獨立 PNG（而非 6 張）** 原備忘錄列出的 6 個編號（`UI_EXT_01`～`UI_EXT_06`）中，**`UI_EXT_02` 本身即包含「選中態」與「未選態」成對頁籤**：
   - `UI_Tab_Active_Bronze.png`（選中態：凸起鍛打青銅牌）
   - `UI_Tab_Inactive_WoodWell.png`（未選態：內凹深胡桃木卡槽）

   為避免在引擎內手動裁切或造成 `9-Slice` 邊距偏差，本次正式將 `UI_EXT_02` 拆為 **2 張獨立母圖 PNG**，並以共用外接框鎖死為**完全相同的像素尺寸（`1204 × 304 px`）**，確保在 Godot 切換分頁狀態時零位移、零抖動。

3. **本批次的品質與格式處理**
   - 本批次不經本機 ComfyUI，改以統一的明代實體器物（軌道 B）與古籍工筆水彩（軌道 A）基準重新定錨生成，全局鎖定**左上 45° 主光源**與**正面平拍無透視歪斜**。
   - 所有需透明的 6 張母圖皆已清除邊緣微弱半透明雜訊（`alpha < 10` 歸零）並零留白緊密裁切，無外投影殘留，通過**宣紙淺底（`#F2ECE0`）與墨褐深底（`#2B2623`）雙底板驗收**。
   - `UI_EXT_06`（滿版不透明古籍竹紙底板）已由原始預覽圖無損轉存為 RGBA 32-bit `.png`，全套統一為無損 PNG 格式。
   - `UI_EXT_04`（五態算盤圓珠）除提供嚴格等距重排的 `1600 × 320 px` 水平 5 格圖集外，另於 `beads_sliced/` 子資料夾附贈 5 張預切好的 `128 × 128 px` 單顆獨立 PNG，兩種匯入模式皆可即插即用。

---

## 二、壓縮包內容與 7 張母圖規格總覽

```text
Project-Silver_UI_EXT_Assets_7pcs.zip
├── UI_Plaque_Header_Ebony.png          # UI_EXT_01｜烏木青銅雕花標題橫匾
├── UI_Tab_Active_Bronze.png            # UI_EXT_02a｜選中態凸起鍛打青銅頁籤
├── UI_Tab_Inactive_WoodWell.png        # UI_EXT_02b｜未選態內凹深胡桃木頁籤槽
├── UI_Btn_Trade_Compact_Coin.png       # UI_EXT_03｜緊湊明代烏木青銅交易按鍵
├── UI_Gauge_Beads_5States.png          # UI_EXT_04｜五態礦物水彩算盤圓珠（5格等距橫條）
├── UI_Divider_InkRule_Brush.png        # UI_EXT_05｜明代古籍烏絲欄毛筆分隔線
├── UI_Chart_PaperGrid_Frame.png        # UI_EXT_06｜古籍朱絲方格帳紙折線底框
├── beads_sliced/                       # UI_EXT_04 預切單顆圓珠（每顆 128×128 px）
│   ├── UI_Gauge_Bead_0_EmptyWood.png
│   ├── UI_Gauge_Bead_1_CinnabarRed.png
│   ├── UI_Gauge_Bead_2_AmberOchre.png
│   ├── UI_Gauge_Bead_3_MalachiteGreen.png
│   └── UI_Gauge_Bead_4_CobaltPorcelain.png
└── 《白銀世紀》UI器物母圖包（7張定案版）使用與匯入說明.md
```

| 編號 | 檔名 | 像素尺寸 | 媒材軌道 | 縮放／切片模式 | 取代之現有電腦色塊 | 建議 Godot 切片邊距（px） |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **UI_EXT_01** | `UI_Plaque_Header_Ebony.png` | `1948 × 392` | 軌道 B（實體器物） | 水平 3-Slice | 彈窗內懸浮純黑褐標題條 | `Left: 210, Right: 210, Top: 36, Bottom: 36` |
| **UI_EXT_02a** | `UI_Tab_Active_Bronze.png` | `1204 × 304` | 軌道 B（實體器物） | 9-Slice | 扁平金灰選中分頁色塊 | `Left: 125, Right: 125, Top: 65, Bottom: 65` |
| **UI_EXT_02b** | `UI_Tab_Inactive_WoodWell.png` | `1204 × 304` | 軌道 B（實體器物） | 9-Slice | 扁平深褐未選分頁色塊 | `Left: 125, Right: 125, Top: 65, Bottom: 65` |
| **UI_EXT_03** | `UI_Btn_Trade_Compact_Coin.png` | `1349 × 489` | 軌道 B（實體器物） | 9-Slice | 市場內巨型雙行塑膠按鈕 | `Left: 190, Right: 190, Top: 120, Bottom: 120` |
| **UI_EXT_04** | `UI_Gauge_Beads_5States.png` | `1600 × 320` | 軌道 A（工筆水彩） | Keep Aspect | 貨名下方電子 LED 方塊 ■■■■ | 單格 `320 × 320`（或直用 `beads_sliced/ 128×128`） |
| **UI_EXT_05** | `UI_Divider_InkRule_Brush.png` | `2644 × 100` | 軌道 A（古籍版畫） | 水平 3-Slice | 表格與章節間 1px 電腦直線 | `Left: 180, Right: 180, Top: 0, Bottom: 0` |
| **UI_EXT_06** | `UI_Chart_PaperGrid_Frame.png` | `1344 × 756` | 軌道 A（古籍帳紙） | 9-Slice | 右側現代 Excel 折線底框 | `Left: 60, Right: 60, Top: 60, Bottom: 60` |

---

## 三、Godot 4 逐項使用方法與排版要點

### 1. `UI_Plaque_Header_Ebony.png`（彈窗標題木匾）

- **用法**：設為 `StyleBoxTexture`（或 `NinePatchRect`），搭配 `Axis Stretch Horizontal = Stretch`（或 `Tile Fit`），於 `1920 × 1080` 基準下顯示高度約 `52～56 px`。
- **去網頁感關鍵**：取消原本標題條上、左、右留宣紙白邊的「懸浮 Banner」排法，讓此烏木橫匾**直接貼齊並咬合外層烏木銅角框頂緣**（或騎跨於頂框中央），內部標題文字使用暖宣紙白（`#F7F2E7`）粗宋體。

### 2. `UI_Tab_Active_Bronze.png` & `UI_Tab_Inactive_WoodWell.png`（成對頁籤）

- **用法**：套用於 `TabContainer` / `TabBar` 或自製 `ButtonGroup` 的分頁按鈕：
  - 選中態（`tab_selected` / `pressed`）使用 `UI_Tab_Active_Bronze.png`，文字配深炭墨色（`#2B2623`）。
  - 未選態（`tab_unselected` / `normal`）使用 `UI_Tab_Inactive_WoodWell.png`，文字配降對比暖米灰（`#DFD6C3`）。
- **視覺權重微調（對齊規格書 §4.2）**：若頁籤與底部青銅主確認按鈕同框出現，可將選中態頁籤的 `Modulate` 稍微壓暗 `10%～15%`（例如 `Color(0.88, 0.88, 0.88, 1.0)`），將全畫面最高焦點留給確認操作鈕。

### 3. `UI_Btn_Trade_Compact_Coin.png`（緊湊交易按鍵）

- **用法**：套用於市場單列快按（如 `[◀ 122.6]`、`[102.3 ▶]`）或算盤交易台小按鍵，目標顯示高度 `32～36 px`，中央顯示單行暖白價格數字。
- **三態衍生（嚴禁另生貼圖）**：此檔為常態（Normal）母圖，其餘互動狀態直接由 Godot `StyleBoxTexture` 的 `modulate_color` 或 Shader 衍生：
  - **Hover**：提亮約 `10%～12%`（`Color(1.12, 1.10, 1.05, 1.0)`）
  - **Pressed**：壓暗約 `15%` 並下移內容 `1 px`（`Color(0.85, 0.83, 0.80, 1.0)`）
  - **Disabled（不可買賣）**：降透明度至 `0.30～0.35` 呈現極淡空槽，**絕不印出「無法購買／無現貨／銀不足」等冗長防呆字**。

### 4. `UI_Gauge_Beads_5States.png`（五態水彩算盤圓珠）

- **五態順序（由左至右，索引 `0`～`4`）**：
  - `0`：淺木凹孔（未亮／空位）
  - `1`：硃砂紅（高價／稀缺／警示）
  - `2`：琥珀赭（中高／偏緊）
  - `3`：松石綠（平穩／可買）
  - `4`：青花藍（充裕／特產）
- **兩種匯入方式（擇一即可）**：
  - **圖集切格**：直接載入 `UI_Gauge_Beads_5States.png`（`1600 × 320`），建立 5 個 `AtlasTexture`，區域分別為 `Rect2(i * 320, 0, 320, 320)`（`i = 0..4`）。
  - **單圖直用**：直接引用 `beads_sliced/` 內 5 張已縮放對齊的 `128 × 128 px` 單顆 PNG。
- **顯示規格**：`TextureRect` 設為 `Expand Mode = Ignore Size`、`Stretch Mode = Keep Aspect Centered`，顯示尺寸鎖定 `20×20` 至 `24×24 px`。

### 5. `UI_Divider_InkRule_Brush.png`（古籍烏絲欄分隔線）

- **用法**：取代所有 `HSeparator` 與 `1px` 純色分隔線。設為 `NinePatchRect`（`Left: 180, Right: 180, Top: 0, Bottom: 0`），控制項高度設為 `8～12 px`，直接壓在宣紙內頁（`#F7F2E7`）上。
- **延伸用法**：拔除原本機械重複的 `[市]`、`[勢]`、`[牙]` 等紅方印後，各小標題改為「粗宋體文字 ＋ 下方緊貼一條 `UI_Divider_InkRule_Brush.png`」，可大幅還原明代古籍帳冊氣質。

### 6. `UI_Chart_PaperGrid_Frame.png`（古籍朱絲方格折線底框）

- **用法**：作為右側 30 天價格走勢圖底板（建議 `NinePatchRect` 或 `TextureRect`）。
- **折線繪製建議**：底板刻意留白不帶折線，請在 Godot 上層以 `Line2D`（或 `_draw()` 抗鋸齒折線）繪製價格走勢：
  - 線條顏色：炭墨色（`#2B2623`）為主曲線、暗朱紅（`#A63D33`）標記急單／均價參考線。
  - 線寬：`2.0～3.0 px`，`Joint Mode = Round`、`Begin/End Cap Mode = Round`、`Antialiased = true`，即可與手繪朱絲方格自然融合。

---

## 四、Godot 4 匯入參數快速檢核

1. **貼圖匯入（Import Dock）**：
   - `Compress / Mode`：建議選 **`Lossless`**（UI 貼圖檔案小，可徹底杜絕青銅高光與朱絲細線出現壓縮色塊）。
   - `Mipmaps / Generate`：**建議勾選 `true`**（因母圖為 2K/高解析度製作，在 `1920 × 1080` 與 `2560 × 1440` 縮小顯示時開啟 Mipmap 可避免細墨線閃爍與鋸齒）。
2. **外部投影分離原則**：
   - 所有去背母圖均不含外部陰影，懸浮陰影請統一由 Godot 依**左上 45° 光源**往右下方即時渲染（建議陰影色 `rgba(30, 24, 20, 0.35)`）。

---

## 五、G8D 試玩定案擴充總清冊（全庫共 88 張正式 UI / 美術 PNG，統一平放於 `res://assets/art/UI/`）

2026-12-20（G8D Batch 1）併入 `assets-g8-patch29` 批次共 **29 張**（3 張同名覆蓋升級 ＋ 26 張全新器物母圖／圖示），全庫正式 PNG 總數由 `62` 張升級為 **`88` 張**（100% 登錄於 `godot/ui/config/ui_theme_palette.json` 單一 `"assets"` 總表並受 `m6_batch1_smoke.gd` 與 `m6_ui_smoke_runner.gd` 雙向零孤兒／零缺圖契約守門）：

| 類別 | 檔名（均位於 `res://assets/art/UI/`） | 像素尺寸 | 用途與專物專用契約 |
| :--- | :--- | :--- | :--- |
| **覆蓋升級（3 張）** | `UI_Badge_Fleet_Player.png` | `512 × 160` | 我方船隊亮青銅主牌（`我方（N）`） |
| | `UI_Badge_Fleet_Merchant.png` | `448 × 128` | 往來商船低調胡桃木次牌（`商船（N）`） |
| | `UI_Badge_Fleet_Hostile.png` | `512 × 160` | 海寇焦木黑鐵赤漆戰損警牌（`海寇（N）`） |
| **素雅底框與翼籤（2 張）** | `UI_Frame_Paper_Plain_Ruled.png` | `1344 × 756` | 全庫預設素雅無格雙重朱絲框（`UIPaperGridFrame` 預設） |
| | `UI_Badge_Port_Wing.png` | `320 × 112` | 大海圖港口懸停滑出之水深／港稅翼籤 |
| **交易雙色牌與圖示（6 張）** | `UI_Btn_Trade_Buy_Plate.png` / `Sell_Plate.png` | `720 × 216` | 松石青玉買入牌／暗赤銅硃砂賣出牌 |
| | `UI_Icon_Trade_Buy.png` / `Sell.png` | `128 × 128` | 秤銀買入圖示／白銀元寶賣出圖示 |
| | `UI_Icon_Cargo_Load.png` / `Unload.png` | `128 × 128` | 貨箱登船裝載／貨箱卸入商棧圖示 |
| **物理木槽量表（7 張）** | `UI_Bar_Frame_WoodTrough.png` | `512 × 64` | 內凹胡桃木物理量表外槽（`UIPhysicalBar`） |
| | `UI_Bar_Fill_Hull_Timber.png` / `Cargo_Crate.png` / `Progress_Ruler.png` | `384 × 40` | 船體耐久柚木條／貨艙樟木箱條／工程魯班尺條 |
| | `UI_Icon_Stat_Hull.png` / `Cargo.png` / `Build.png` | `128 × 128` | 物理木槽左端專屬屬性頭標（護甲盾／捆繩箱／矩尺木槌） |
| **造船台槽位（2 張）** | `UI_Icon_Slipway_Empty.png` / `Busy.png` | `128 × 128` | 空閒乾船台／施工中龍骨船台（造船塢頂條槽位） |
| **船隊 6 態圖示（6 張）** | `UI_Icon_Fleet_Docked.png` / `Sailing.png` / `AutoRoute.png` / `Repairing.png` / `Damaged.png` / `Combat.png` | `128 × 128` | 停泊、航行、自動巡航、維修中、危船禁航、海戰專屬圖示 |
| **城市牌匾狀態（3 張）** | `UI_Icon_City_Warehouse.png` / `UrgentOrder.png` / `Governor.png` | `128 × 128` | 已設商棧、港口急單、本號主政圖示（掛於 `UIPlaqueHeader` 右側） |

> **防眼花與專物專用提醒**：`UI_Chart_PaperGrid_Frame.png`（滿格紅方格紙）**僅限雙價市場「30 日價格走勢折線圖」單一處使用**；`UI_Gauge_Beads_5States.png`（及 5 張預切圓珠）**僅限雙價市場與城情特產之「價格／供需熱度階梯」兩處使用**，其餘耐久、艙容、施工、船台與人口／財政比例一律採用 `UIPhysicalBar`、船台槽位或 `UIIncomeStatement`。

