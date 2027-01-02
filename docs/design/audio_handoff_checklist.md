# 《白銀世紀》（Project-Silver）音樂與音效實作交接清單（MVP 定案版）

> **文件定位**：供主架構師與 Antigravity 執行音訊系統接線之**最終定案音檔清冊與實作契約**（請連同 `audio_spec_v1.md` 一併閱讀；若兩者有差異，以本定案清單為準）。
> **更新日期**：2026-12-22
> **保護區紅線**：本系統 100% 屬於 Godot 表現層（`godot/ui/services/` 與 `godot/ui/config/`），**嚴禁修改凍結之 `godot/core/**` 與 `src/silver_sim/**`**；所有設定值嚴守專案**零浮點紅線**（音量存 `0..100` 整數、時間存毫秒 `ms` 整數）。

## 一、正式入庫資產總覽（共 26 檔，另有 2 項環境音已取消）

所有音檔正式入庫後置於 `godot/assets/audio/` 下三個子目錄：

| 類型 | 目標路徑 | 正式檔案數 | 格式標準 | 響度目標 | 備註 |
| :--- | :--- | :---: | :--- | :--- | :--- |
| **背景配樂（BGM）** | `godot/assets/audio/bgm/` | **5 檔** | `.ogg`（Vorbis, 44.1kHz 立體聲） | `-16 LUFS` | 全部純器樂國風管弦融合（ACE-Step 1.5XL SFT 生成） |
| **環境底噪（Ambience）** | `godot/assets/audio/ambience/` | **1 檔** | `.ogg`（Vorbis, 44.1kHz 立體聲） | `-20 LUFS` | 僅啟用 10 秒酒館環境音；`AMB_01`、`AMB_02` 已取消 |
| **器物與海戰音效（SFX）** | `godot/assets/audio/sfx/` | **20 檔** | `.wav`（16-bit PCM, 44.1kHz） | `-14 LUFS` | 已裁切前導靜音確保點擊 0 延遲回饋 |

## 二、全量音檔點名與觸發對照表

### 2.1 背景配樂（BGM — 5 檔）

| 編號 | 原始 FLAC 檔名 | Godot 正式檔名（`bgm/`） | 循環模式 | 播放場景與切換邏輯 |
| :--- | :--- | :--- | :---: | :--- |
| `BGM_01` | `BGM_01.flac` | `BGM_MainMenu.ogg` | 單曲循環 | 主選單獨立主題曲；點選「開始新遊戲／繼續遊戲／讀取進度」進大海圖時 `1000ms` 淡出 |
| `BGM_02` | `BGM_02.flac` | `BGM_World_01.ogg` | 歌單輪播 | 大海圖＋城內共用巡航歌單曲目 1（進出城市、開關彈窗皆不斷歌、不重播） |
| `BGM_03` | `BGM_03.flac` | `BGM_World_02.ogg` | 歌單輪播 | 大海圖＋城內共用巡航歌單曲目 2 |
| `BGM_04` | `BGM_04.flac` | `BGM_World_03.ogg` | 歌單輪播 | 大海圖＋城內共用巡航歌單曲目 3（三首不重複洗牌，曲終留白 `8000~12000ms`） |
| `BGM_05` | `BGM_05.flac` | `BGM_NavalCombat.ogg` | 單曲循環 | 海戰指揮覆蓋曲；點開 `NavalCombatModal` 時 `500ms` 淡入、關閉或戰畢時 `800ms` 淡出並原秒數接續巡航曲 |

### 2.2 環境音（Ambience — 1 檔啟用，2 檔已取消）

| 編號 | 原始 FLAC 檔名 | Godot 正式檔名（`ambience/`） | 狀態 | 播放規則與容錯要求 |
| :--- | :--- | :--- | :---: | :--- |
| `AMB_01` | — | `AMB_Ocean.ogg` | **已取消** | 大海圖不播環境底噪，直接由配樂托底；`AudioManager` 需支援空路徑安全忽略，方便未來補檔 |
| `AMB_02` | — | `AMB_HarborCity.ogg` | **已取消** | 城內視角不播環境底噪，直接由配樂托底；`AudioManager` 需支援空路徑安全忽略 |
| `AMB_03` | `AMB_Tavern.flac` | `AMB_Tavern.ogg` | **已定案** | 10 秒即時人聲酒館環境音；僅於開啟 `TavernModal` 時 `500ms` 淡入循環播放，關閉時 `500ms` 淡出停止 |

### 2.3 器物、商貿、航海與海戰音效（SFX — 20 檔）

| 編號 | 分類 | Godot 正式檔名（`sfx/`） | 觸發時機與接線位置 |
| :--- | :--- | :--- | :--- |
| `SFX_01` | 介面觸感 | `SFX_UI_BronzeClick.wav` | 點擊青銅主鈕、確認按鈕、一般操作按鈕 |
| `SFX_02` | 介面觸感 | `SFX_UI_WoodDrawer.wav` | 開啟／關閉中央彈窗、右側或底部面板 |
| `SFX_03` | 介面觸感 | `SFX_UI_PaperFlip.wav` | 切換主頁籤、翻看帳冊、城情或歷史紀錄 |
| `SFX_04` | 介面觸感 | `SFX_UI_TabWood.wav` | 切換子分頁、下拉選單選擇項目 |
| `SFX_05` | 介面觸感 | `SFX_UI_BlockedWood.wav` | 銀兩不足、滿艙、船隊忙線、無效操作提示 |
| `SFX_06` | 商貿帳務 | `SFX_Trade_Buy.wav` | 市場買入貨物（撥算盤＋碎銀） |
| `SFX_07` | 商貿帳務 | `SFX_Trade_Sell.wav` | 市場賣出貨物、急單統銷收銀 |
| `SFX_08` | 商貿帳務 | `SFX_Stamp_Seal.wav` | 下單造船、城建立項、簽署商引、存檔成功 |
| `SFX_09` | 商貿帳務 | `SFX_Cargo_Transfer.wav` | 商棧與船艙免稅裝卸貨物 |
| `SFX_10` | 商貿帳務 | `SFX_Notice_Alert.wav` | 訊息匣彈出急單、船隊抵港或背景海戰戰報通知 |
| `SFX_11` | 航海酒館 | `SFX_Ship_Depart.wav` | 商船起航、離港指令（揚帆吃風聲） |
| `SFX_12` | 航海酒館 | `SFX_Ship_Arrive.wav` | 我方艦隊抵達港口停泊（兩聲青銅船鐘） |
| `SFX_13` | 航海酒館 | `SFX_Ship_Repair.wav` | 船塢修船、修復船體 |
| `SFX_14` | 航海酒館 | `SFX_Ship_Launch.wav` | 新船竣工領船入隊、重大設施落成 |
| `SFX_15` | 航海酒館 | `SFX_Tavern_Recruit.wav` | 酒館招募水手、配發軍械 |
| `SFX_16` | 海戰專屬 | `SFX_Combat_Cannon.wav` | 火砲齊射（實心彈／鏈彈／霰彈共用，靠隨機音高變化） |
| `SFX_17` | 海戰專屬 | `SFX_Combat_WoodHit.wav` | 船體中彈受損 |
| `SFX_18` | 海戰專屬 | `SFX_Combat_SailTear.wav` | 鏈彈擊中帆索、船帆受損 |
| `SFX_19` | 海戰專屬 | `SFX_Combat_Board.wav` | 切換「接舷衝鋒」或進入接舷白刃戰（水手喊殺＋刀劍交鋒） |
| `SFX_20` | 海戰專屬 | `SFX_Combat_Victory.wav` | 海戰大捷、生擒海寇或剿匪領賞 |

## 三、Godot 4.8 音訊系統實作規格（供 Antigravity 拆解任務）

### 1. 檔案與 Autoload 結構
- `godot/default_bus_layout.tres`：建立 4 條匯流排 `Master`、`BGM`、`Ambience`、`SFX`（後三者皆匯入 `Master`）。
- `godot/ui/config/audio_config.json`：集中管理所有檔名映射、預設音量百分比（`0..100` 整數）與淡入淡出毫秒數（純整數，禁止任何浮點數）。
- `godot/ui/services/audio_manager.gd`：註冊為 Autoload（`AudioManager`），集中管理配樂狀態機、環境音切換、SFX 播放池（建議 8 聲道輪詢避免截斷）與設定讀寫。
- 玩家個人音量設定獨立儲存於 `user://audio_settings.json`，**絕不寫入模擬存檔或影響存檔雜湊**。

### 2. 配樂與海戰原處接續狀態機（核心驗收項）
- **狀態 A（`MAIN_MENU`）**：循環播放 `BGM_MainMenu.ogg`；離開主選單時 `1000ms` 淡出停止。
- **狀態 B（`WORLD_PLAYLIST`）**：大海圖與所有城市畫面共用 `BGM_World_01~03.ogg` 洗牌輪播（每輪播完 3 首才重新洗牌，且不與上一輪尾曲重複）；曲終後靜默 `8000~12000ms` 再播下一首。進出城市與開關一般彈窗不得重設或中斷播放。
- **狀態 C（`NAVAL_COMBAT_OVERLAY`）**：
  - **點開 `NavalCombatModal`**：巡航曲 `800ms` 淡出至靜音後設定 `stream_paused = true`（保留精確播放位置）；同時 `BGM_NavalCombat.ogg` 於 `500ms` 淡入循環。
  - **關閉 `NavalCombatModal` 或戰鬥結束**：海戰曲 `800ms` 淡出並停止；巡航曲解除 `stream_paused = false` 並於 `1000ms` 內從**暫停原秒數**淡入接續，嚴禁從 0 秒重播。
  - **背景自動海戰（未點開面板）**：維持巡航曲不變，僅於戰報彈出時播 `SFX_Notice_Alert.wav`。

### 3. 防連點、微隨機與無頭模式護欄
- **SFX 節流與音高微調**：相同 `sfx_id` 設 `50ms` 觸發冷卻，並支援可選音高微調（以整數千分比表示，如 `970..1030` 對應 ±3%，避免連點買賣鈕產生機械回音）。
- **缺檔安全容錯**：若設定中的音檔路徑不存在（如已取消的 `AMB_01`、`AMB_02`），靜默略過不拋錯、不刷 warning。
- **無頭測試保護**：偵測 `DisplayServer.get_name() == "headless"` 時自動靜默空跑（no-op），確保現有所有無頭測試與雙解析度視覺閘門零報錯通過。
- **UI 音量設定入口**：於 `SystemMenuModal`（與主選單設定區）加入 4 條音量滑桿（主音量／配樂／環境／音效，步進 `5%` 或 `1%` 整數）與即時試聽回饋（放開音效滑桿時播一次 `SFX_UI_BronzeClick.wav`）。

## 四、主架構師與 Antigravity 驗收檢查表

- [ ] 26 個轉檔完成音檔已依目錄置入 `godot/assets/audio/{bgm,ambience,sfx}/`（`AMB_01`、`AMB_02` 不入庫）。
- [ ] `godot/core/**` 與 `src/silver_sim/**` 零改動，`audio_config.json` 零浮點數。
- [ ] 實測「主選單 → 大海圖 → 進城／出城（不斷歌）→ 開啟酒館（淡入 `AMB_Tavern.ogg` 並於關閉淡出）→ 點開海戰（淡入海戰曲）→ 關掉海戰（原秒數接續大海圖配樂）」全流程順暢無爆音。
- [ ] `SystemMenuModal` 音量滑桿可即時生效，重開遊戲後能自 `user://audio_settings.json` 正確還原。
- [ ] 無頭 CI 回歸與視覺閘門全綠。
