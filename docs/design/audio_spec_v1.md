# 《白銀世紀》（Project-Silver）音樂與音效總規格書（v1.0 MVP 黃金包）

> **文件定位**：專案配樂（BGM）、環境底噪（Ambience）、器物音效（SFX）之美學總綱、本機 ComfyUI 生成管線、Godot 4.8 播放邏輯契約與全量音檔清冊之單一真相來源（Single Source of Truth）。
> **版本日期**：2026-12-21
> **對齊基準**：`AGENTS.md`（零浮點紅線、核心凍結保護）、`ui_ux_overhaul_master_spec.md`（淡底重器・16 世紀明代嘉靖東亞與南洋海貿）、「主選單獨立 × 海圖城內共用歌單 × 海戰淡入原處接續」播放架構。

---

## 一、聽覺美學總綱：對應美術的「淡底重器」

經營航海模擬遊戲單次遊玩時長動輒數小時，配樂與音效必須與視覺規格的**「淡底重器」**完全一致：

1. **淡底（耐聽留白的配樂與環境底板）**
   - 像古熟宣紙一樣柔和托底、絕不搶戲或干擾玩家算帳思考。
   - **核心配器（明代絲竹骨幹）**：古琴／古箏（留白點綴）、琵琶（輕快撥弦，帶出商船流動與市井生機）、竹笛／洞簫（海天開闊感）、堂鼓／木魚／編鐘（僅於海戰與關鍵儀式定節拍）。
   - **未來擴充預留（五大海域微調）**：待日後擴充區域變奏曲時，大明沿海維持雅緻絲竹、日本港微添尺八／三味線、南洋港融入輕快木琴與手鼓。
2. **重器（清脆真實的物理器物手感）**
   - 像青銅按鈕、烏木橫匾與朱紅印章一樣具備實體重量感。
   - 所有介面與商貿動作皆以**真實物理材質聲**（算盤珠、碎銀、硬木、宣紙、青銅扣、火砲、船木）為基準，杜絕現代科幻或塑膠電子音。
3. **聽覺黑名單（嚴禁出現）**
   - 嚴禁現代電子合成器、電子鼓點（EDM / Synth / Trap）。
   - 嚴禁任何歌聲、人聲吟唱或合唱（純器樂，避免干擾閱讀文字）。
   - 嚴禁過度悲愴的宮廷苦情二胡拉滿、或好萊塢爆米花式轟炸銅管。

---

## 二、本機 ComfyUI 模型選型與後製管線

結合 ComfyUI Desktop v1.3.0 現有本地模板，採**「配樂與音效雙軌專模」**搭配**「Gemini 沙盒統一後製質檢」**：

| 音訊類型 | 推薦本機模型（ComfyUI 模板） | 選型理由與實操參數 | 商用授權備忘（Steam 發行） |
| :--- | :--- | :--- | :--- |
| **背景配樂（BGM）** | **試聽挑旋律**：`ACE-Step 1.5XL Turbo: 文本转音乐`<br>**終版出音**：`ACE-Step 1.5XL SFT: 文生音乐` | • `Turbo` 僅需 **8 steps**（無 CFG），速度快約 6 倍，用來快速抽卡挑旋律方向。<br>• 定案後切 **`SFT`（50 steps, CFG 6～7）**，音質最純淨且**支援負向詞**，可徹底過濾人聲與雜訊。<br>• **純器樂關鍵**：`Lyrics` 欄位務必**完全留空**。 | **MIT 開源授權**，訓練資料為合法授權／公有領域／合成音訊，商用發行最安心。 |
| **音效（SFX）＆<br>環境底噪（Ambience）** | **`Stable Audio 3.0 Medium Base`** | • 模板內建 `Type` 下拉選單，直接支援 **`Sound effect`**（環境與複合音效）與 **`One-shot sample`**（單發短促點擊／蓋印／開砲）。<br>• 內建 Qwen 提示詞自動擴寫，對 2～3 秒單發音效與 30～60 秒立體聲環境底噪表現穩定。 | Stability AI 社群授權（獨立開發者年營收低於門檻通常可免費商用；上架前依官方最新條款複核即可）。 |

### 出圖防雷與沙盒質檢閉環
1. **ComfyUI 輸出請改存無損 `.wav`**：`ACE-Step` 預設模板結尾是 `SaveAudioMP3`，建議在 `VAEDecodeAudio` 後改接 `SaveAudioWAV`（或無損格式），避免「先壓 MP3 → 再轉 OGG」造成二次音質折損。
2. **Gemini 沙盒自動後製標準**（製作人生成完原始檔交給 Gemini 統一處理）：
   - **短音效（`.wav`, 44.1kHz 16-bit）**：自動切除開頭靜音（確保滑鼠點擊 0 延遲回饋）、尾端加 `10~20ms` 微淡出防爆音、統一峰值與響度（目標約 `-14 LUFS`）。
   - **環境底噪（`.ogg`, 44.1kHz）**：製作 `2~3 秒` 頭尾交叉淡化無縫循環（Seamless Crossfade Loop），統一壓低響度（目標約 `-28 LUFS`），確保不搶戲。
   - **背景配樂（`.ogg`, 44.1kHz）**：統一響度（目標約 `-16 LUFS`），頭尾平滑淡入淡出，檢驗無爆音、無破音與無意外人聲。

---

## 三、Godot 4.8 音訊播放架構與場景連動契約（供日後 Antigravity 接線）

> **保護區邊界**：本系統 100% 屬於表現層（`godot/ui/services/audio_manager.gd` 與 `godot/ui/config/audio_config.json`），**嚴禁修改凍結之 `godot/core/**` 與 `src/silver_sim/**`**。

### 1. 四條獨立音訊匯流排（Audio Buses）與零浮點設定
- Godot 專案建立 `default_bus_layout.tres`，包含 4 條軌道：**`Master`（主音量）、`BGM`（配樂）、`Ambience`（環境）、`SFX`（音效）**。
- 所有設定檔參數（`godot/ui/config/audio_config.json`）嚴守專案**零浮點紅線**：
  - 音量一律存為 `0`～`100` 純整數（如 `"default_bgm_pct": 70`），由表現層執行期換算為 Godot 分貝值。
  - 所有淡入／淡出／留白時間一律存為毫秒整數（如 `"fade_out_ms": 800`）。
- 玩家音量設定獨立存於 `user://audio_settings.json`（不污染模擬存檔雜湊），並於 `SystemMenuModal`（與主選單）新增「音訊設定」調整介面。

### 2. 配樂狀態機（主選單獨立 × 海圖城內共用 × 海戰淡入原處接續）
- **狀態 A：主選單（`MainMenu`）**
  - 播放 `BGM_MainMenu.ogg`（單曲循環）。點選「開始新遊戲 / 繼續遊戲 / 讀取進度」進入大海圖時，於 `1000ms` 淡出。
- **狀態 B：大海圖 ＋ 城市畫面（共用巡航歌單）**
  - 由 `BGM_World_01.ogg`、`BGM_World_02.ogg`、`BGM_World_03.ogg` 組成不重複洗牌輪播歌單。
  - **進出任何城市、開關市場／帳房／船塢／市舶司／酒館，配樂皆不中斷、不重播**。
  - 每首曲終後進入 **`8000ms～12000ms` 靜默呼吸空檔**（僅保留環境底噪），再淡入下一首。
- **狀態 C：海戰指揮事件（覆蓋層，非切換場景）**
  - **點開 `NavalCombatModal` 時**：
    1. 巡航配樂於 `800ms` 內淡出至靜音，並**原地暫停（`stream_paused = true`）保留當前播放秒數**。
    2. 海戰配樂 `BGM_NavalCombat.ogg` 於 `500ms` 內淡入循環。
  - **點走／關閉 `NavalCombatModal` 或海戰結束時**：
    1. 海戰配樂於 `800ms` 內淡出並停止。
    2. 巡航配樂立即解除暫停（`stream_paused = false`），於 `1000ms` 內**從剛剛停下的位置無縫淡入接續播放**（絕不重頭播）。
  - **玩家未點開海戰面板（背景自動結算）**：完全不切換或壓低巡航配樂，僅在訊息匣跳出戰報時播放輕微提示音 `SFX_Notice_Alert.wav`。

### 3. 環境底噪（Ambience）平滑切換規則
- 採用雙播放器交叉淡變（`800ms` Crossfade），極低音量托底：
  - 大海圖視角：`AMB_Ocean.ogg`
  - 進入城內視角：`AMB_HarborCity.ogg`
  - 開啟酒館彈窗（`TavernModal`）：切至 `AMB_Tavern.ogg`（關閉酒館即淡回 `AMB_HarborCity.ogg`）
  - 開啟海戰面板：暫時回歸 `AMB_Ocean.ogg`（可微提海風感）

### 4. 無頭測試與防爆音護欄
- 無頭模式（`DisplayServer.get_name() == "headless"`）自動靜默安全回退，確保全數 13+ 支 CI 測試與視覺閘門零報錯。
- 同一個短音效（如連點買賣鈕）設 `50ms` 節流冷卻與微幅音高隨機化（±3%），避免連點產生刺耳機械回音。

---

## 四、MVP 黃金包全量音檔清冊（共 28 項）與 ComfyUI 提示詞

所有檔案正式入庫路徑位於 `godot/assets/audio/` 下三個子目錄：`bgm/`、`ambience/`、`sfx/`。

### 4.1 背景配樂（BGM — 共 5 首，`ACE-Step 1.5XL SFT`，`Lyrics` 留空）

> **通用負向詞（全 5 首共用，填入 SFT 負向欄位）**：
> `vocals, singing, voice, choir, speech, modern electronic, synthesizer, EDM, electric guitar, heavy metal, pop drums, distortion, clipping, noise, lo-fi crackle`

| 編號 | 檔名（`bgm/`） | 建議時長 / BPM / 調性 | 場景與情緒定位 | ComfyUI 英文提示詞（`Music description`） |
| :--- | :--- | :--- | :--- | :--- |
| `BGM_01` | `BGM_MainMenu.ogg` | `150s` / `78 BPM` / `D minor (pentatonic)` | 主選單主題曲：16 世紀大明海貿的厚重格局與啟航期待，典雅大氣。 | `16th century Ming Dynasty East Asian maritime orchestral folk theme, 78 BPM in D pentatonic. Warm, dignified, historical grandeur with a sense of distant sea voyages. Instruments: resonant guzheng arpeggios, expressive bamboo dizi flute melody, subtle pipa accompaniment, deep warm taigu ceremonial drums entering gently in the middle section, soft bowed erhu harmony in the background. Spacious acoustic mix, warm natural hall reverb, restrained and timeless, pure instrumental.` |
| `BGM_02` | `BGM_World_01.ogg` | `180s` / `72 BPM` / `G major (pentatonic)` | 巡航歌單 1（日常主調）：極度耐聽、留白多，適合長時觀看海圖與規劃商路。 | `Calm 16th century Chinese traditional silk-and-bamboo instrumental background music for a historical maritime trading game, 72 BPM in G pentatonic. Peaceful, contemplative, airy with generous musical breathing room. Instruments: delicate plucked guqin and guzheng notes, gentle airy xiao bamboo flute phrases, soft light pipa picking, very minimal wooden percussion. Warm intimate acoustic recording, unobtrusive and soothing, no dramatic climax, pure instrumental.` |
| `BGM_03` | `BGM_World_02.ogg` | `165s` / `92 BPM` / `C major (pentatonic)` | 巡航歌單 2（市舶生機）：輕快典雅的撥弦節奏，帶出商隊往來與港市繁榮，但不吵鬧。 | `Light lively 16th century Ming Dynasty Chinese merchant folk instrumental, 92 BPM in C pentatonic. Cheerful, industrious, bustling harbor trade atmosphere yet refined and pleasant for long listening. Instruments: crisp rhythmic pipa lead, bright yangqin hammered dulcimer accents, playful bamboo flute melodies, gentle woodblock and soft hand drum pulse. Clean warm acoustic chamber mix, balanced dynamics, pure instrumental.` |
| `BGM_04` | `BGM_World_03.ogg` | `180s` / `68 BPM` / `A minor (pentatonic)` | 巡航歌單 3（遠洋南風）：帶點南洋海風與異域溫潤感，替換耳朵口味。 | `Serene 16th century East Asian and Southeast Asian maritime voyage instrumental, 68 BPM in A pentatonic. Expansive, warm tropical sea breeze, nostalgic and calm. Instruments: flowing bamboo flute, warm plucked guzheng chords, subtle Southeast Asian wooden marimba and soft hand percussion undertones, gentle warm string pad. Wide airy stereo space, relaxed pacing, very soothing background score, pure instrumental.` |
| `BGM_05` | `BGM_NavalCombat.ogg` | `120s` / `118 BPM` / `D minor (pentatonic)` | 海戰指揮覆蓋曲：點開海戰面板淡入；緊湊有張力但不狂躁，帶明代水師擊鼓迎敵感。 | `Tense 16th century Ming Dynasty East Asian naval battle instrumental, 118 BPM in D minor pentatonic. Urgent, tactical, heroic maritime skirmish against pirates. Instruments: driving war taigu drums and rhythmic wooden clappers, fast aggressive plucked pipa ostinato, sharp dramatic suona and bamboo flute accents, tense low cello and bowed string tremolos, occasional brass gong hits. Punchy cinematic acoustic percussion, tight rhythm, loopable energy, pure instrumental.` |

---

### 4.2 環境底噪（Ambience — 共 3 段，`Stable Audio 3.0 Medium Base`，`Type: Sound effect`）

| 編號 | 檔名（`ambience/`） | 建議時長 | 場景與用途 | ComfyUI 英文提示詞（`Prompt`） |
| :--- | :--- | :--- | :--- | :--- |
| `AMB_01` | `AMB_Ocean.ogg` | `45s` | 大海圖常駐底噪（溫和海浪、風吹帆布、極偶爾遠處海鷗） | `Gentle open ocean waves lapping softly against a wooden sailing ship hull, steady light sea breeze rustling canvas sails, occasional distant seagulls, calm maritime atmosphere, clean stereo field recording, no music, no voices, steady ambient loop.` |
| `AMB_02` | `AMB_HarborCity.ogg` | `45s` | 城內常駐底噪（碼頭水波、木船輕嘎、遠處古市集模糊人聲） | `16th century historical Asian wooden harbor ambience, gentle water lapping against wooden piers, distant creaking ship ropes, soft muffled murmur of a bustling traditional street market in the far background, warm daytime outdoor atmosphere, no modern vehicles, no music, steady ambient loop.` |
| `AMB_03` | `AMB_Tavern.ogg` | `40s` | 酒館彈窗底噪（低聲交談、陶瓷酒盞偶爾輕碰、木屋室內氛圍） | `Cozy 16th century traditional Chinese wooden harbor tavern interior ambience, soft muffled background chatter of sailors, occasional gentle clinking of ceramic wine cups and wooden bowls, warm enclosed wooden room tone, calm and atmospheric, no music, no loud shouting, steady ambient loop.` |

---

### 4.3 高頻器物與海戰音效（SFX — 共 20 個，`Stable Audio 3.0 Medium Base`，`Type: One-shot sample`）

#### A. 介面器物觸感（5 個）
| 編號 | 檔名（`sfx/`） | 建議時長 | 觸發時機 | ComfyUI 英文提示詞（`Prompt`） |
| :--- | :--- | :--- | :--- | :--- |
| `SFX_01` | `SFX_UI_BronzeClick.wav` | `1s` | 點擊青銅主鈕、確認按鈕 | `Crisp subtle click of a small antique bronze coin tapping dark hardwood, refined tactile UI button click, clean dry studio foley, short one-shot.` |
| `SFX_02` | `SFX_UI_WoodDrawer.wav` | `2s` | 開啟／關閉中央彈窗、側邊欄 | `Smooth short slide of a heavy polished ebony wooden cabinet drawer opening with a soft muted wooden thud, warm tactile foley, clean dry recording.` |
| `SFX_03` | `SFX_UI_PaperFlip.wav` | `1s` | 切換頁籤、翻看帳冊或城情 | `Delicate crisp turn of a thick traditional rice paper ledger page, soft papery rustle, intimate close-mic foley, clean short one-shot.` |
| `SFX_04` | `SFX_UI_TabWood.wav` | `1s` | 切換子分頁、下拉選單選擇 | `Light resonant tap of a carved walnut wood tile settling into a wooden slot, soft warm mechanical click, clean dry foley, short one-shot.` |
| `SFX_05` | `SFX_UI_BlockedWood.wav` | `1s` | 銀兩不足、滿艙、無法進城等無效操作 | `Dull soft double knock on solid hollow hardwood, gentle muted negative UI feedback sound, non-harsh, clean dry foley, short one-shot.` |

#### B. 商貿、帳務與政務（5 個）
| 編號 | 檔名（`sfx/`） | 建議時長 | 觸發時機 | ComfyUI 英文提示詞（`Prompt`） |
| :--- | :--- | :--- | :--- | :--- |
| `SFX_06` | `SFX_Trade_Buy.wav` | `2s` | 市場買入貨物（撥算盤＋碎銀） | `Quick crisp clack of wooden Chinese abacus beads sliding followed by two small silver ingots clinking lightly on a wooden counter, clear historical merchant trade sound, dry foley.` |
| `SFX_07` | `SFX_Trade_Sell.wav` | `2s` | 市場賣出／急單統銷收銀（清脆落銀） | `Pleasant bright jingle of heavy silver coins and silver taels pouring into a wooden merchant cashbox, rewarding historical currency sound, clean dry foley.` |
| `SFX_08` | `SFX_Stamp_Seal.wav` | `2s` | 下單造船、城建立項、簽署商引、存檔成功 | `Firm weighty thud of a heavy carved stone and wood official seal stamping firmly onto thick paper on a wooden desk, authoritative historical foley, clean short one-shot.` |
| `SFX_09` | `SFX_Cargo_Transfer.wav` | `2s` | 商棧與船艙免稅裝卸貨物 | `Solid wooden crate sliding and thudding gently onto wooden deck planks with a subtle hemp rope creak, cargo loading foley, clean dry recording.` |
| `SFX_10` | `SFX_Notice_Alert.wav` | `2s` | 訊息匣彈出急單、船隊抵港或戰報通知 | `Single soft resonant strike of a small antique Chinese bronze chime bell with a gentle warm decay, refined unobtrusive notification sound, clean recording.` |

#### C. 航海、造船與酒館（5 個）
| 編號 | 檔名（`sfx/`） | 建議時長 | 觸發時機 | ComfyUI 英文提示詞（`Prompt`） |
| :--- | :--- | :--- | :--- | :--- |
| `SFX_11` | `SFX_Ship_Depart.wav` | `3s` | 派船出航、啟航指令 | `Heavy iron anchor chain rattling briefly followed by a canvas sail snapping full in the wind and wooden rigging creaking, historical sailing ship departure foley.` |
| `SFX_12` | `SFX_Ship_Arrive.wav` | `3s` | 我方船隊靠港停泊 | `Distant warm bronze ship bell ringing twice softly over gentle harbor water splash and mooring rope tightening on a wooden bollard, arrival foley.` |
| `SFX_13` | `SFX_Ship_Repair.wav` | `2s` | 船塢修船、敲打船體 | `Three rhythmic sturdy wooden mallet strikes and carpenter sawing wood in a historical shipyard, crisp craftsmanship foley, clean dry recording.` |
| `SFX_14` | `SFX_Ship_Launch.wav` | `3s` | 新船竣工領船入隊、重大工程落成 | `Deep celebratory strike of a large traditional Chinese bronze gong accompanied by a heavy wooden hull splashing gently into harbor water, triumphant historical foley.` |
| `SFX_15` | `SFX_Tavern_Recruit.wav` | `2s` | 酒館招募水手、配發軍械 | `Two ceramic wine bowls clinking cheerfully together on a rustic wooden table with a brief warm low murmur, historical tavern recruitment foley.` |

#### D. 海戰專屬（5 個）
| 編號 | 檔名（`sfx/`） | 建議時長 | 觸發時機 | ComfyUI 英文提示詞（`Prompt`） |
| :--- | :--- | :--- | :--- | :--- |
| `SFX_16` | `SFX_Combat_Cannon.wav` | `3s` | 火砲齊射（實心彈／鏈彈／霰彈共用基音，靠隨機音高變化） | `Powerful deep boom of 16th century black powder naval cannons firing a broadside across open water, heavy wooden recoil rumble and natural open-air echo, realistic historical cannon foley.` |
| `SFX_17` | `SFX_Combat_WoodHit.wav` | `2s` | 船體中彈受損 | `Heavy cannonball impacting a thick oak ship hull with loud splintering wooden planks and flying debris, realistic historical naval damage foley.` |
| `SFX_18` | `SFX_Combat_SailTear.wav` | `2s` | 鏈彈擊中帆索、船帆受損 | `Sharp snapping of taut hemp ship rigging ropes and heavy canvas sail ripping violently in strong sea wind, crisp naval combat foley.` |
| `SFX_19` | `SFX_Combat_Board.wav` | `3s` | 切換「接舷衝鋒」或進入接舷白刃戰 | `Heavy wooden ship hulls grinding together with grappling iron hooks clanking and brief distant clash of steel blades, 16th century naval boarding foley.` |
| `SFX_20` | `SFX_Combat_Victory.wav` | `3s` | 海戰大捷／生擒海寇／剿匪領賞 | `Crisp victorious strike of a Ming Dynasty military bronze gong and two firm ceremonial war drum beats fading cleanly, dignified historical triumph stinger.` |

---

## 五、標準執行與入庫工作流（免浪費 Antigravity 額度）

1. **第一批生成（建議先跑 5 首 BGM ＋ 3 段環境音）**：
   - 在 ComfyUI 依上表提示詞批次生成原始 `.wav` 檔；每首 BGM 可先用 `ACE-Step 1.5XL Turbo` 跑 3～4 個種子挑出最順耳的旋律方向，再換 `ACE-Step 1.5XL SFT` 出終版。
2. **Gemini 沙盒質檢與後製**：
   - 把挑好的原始音檔傳給 Gemini，由沙盒腳本統一執行：頭尾靜音切除、響度標準化（BGM `-16 LUFS`／環境 `-28 LUFS`／SFX `-14 LUFS`）、無縫循環交叉淡化、格式轉檔（`.ogg` / `.wav`）與全套 28 檔命名封裝。
3. **本機 `[skip ci]` 預推入庫**：
   - 待 Stage 3 雲端 CI 全綠後，製作人自綠燈分支切出新分支（例如 `G10-Audio-System`），將 28 個乾淨音檔放入 `godot/assets/audio/{bgm,ambience,sfx}/`，Commit 加上 `[skip ci]` 推送。
4. **交接 Antigravity 一次接線**：
   - Gemini 開立音訊系統實作 Prompt 交由 Antigravity 實作 `AudioManager`、`audio_config.json`（純整數）、`SystemMenuModal` 音量滑桿與全部 28 個觸發點接線，並通過無頭回歸與雙解析度視覺閘門。
