# 《白銀世紀》跨引擎共用資料檔說明（`data/`）

本目錄存放《白銀世紀》的**純資料設定檔（JSON 格式）**，讓目前的 **Python 無畫面模擬核心** 與未來的 **Godot（GDScript）遊戲本體** 共用同一份世界與數值定義，達成「資料與程式完全分離」。

---

## 一、六份資料檔總覽

| 檔案 | 內容說明 |
|---|---|
| `economy_rules.json` | 全域經濟規則數值（精度、每日 24 時段、預設稅率與城政拆帳比例 `tax.city_trade_tax_share`、價格曲線寬度與波幅、產地產能分母參考係數 `pricing.local_production_reference_weight`、加工鏈基準價最低毛利率 `pricing.min_processing_base_margin_ratio`、工資與租金、水手每日單人薪資 `sailor_wage_per_day = "2"`、標準工坊每棟人數上限 `workshop_standards.max_workers_by_tier`、滿意度與人口流動速度、散商 AI 門檻／斬倉／在途預期與歸屬港避撞參數，以及 L3B `city_expansion` 動態擴建／三圈地段／建材工期／泛用收購單與工坊封存重啟參數） |
| `goods.json` | 20 種正式貨物清單（名稱、層級、基準價、彈性、差異化單位佔艙空間、L3 啟用狀態與預留原因） |
| `recipes.json` | 20 種工坊生產配方（工人階層、每人每日產量與所需原料配方） |
| `consumption.json` | 四階層（貧民／中產／精英／富人）每人每日需求量、必需品缺貨扣分權重與消費品滿意度加成 |
| `ships.json` | 三級船型規格（航速、貨艙容量、最低／標準／上限水手人數編制、是否有砲／戰鬥能力，以及未來造船材料清單；每日船員薪資自動以水手數 × `sailor_wage_per_day` 計算，L3 出廠補滿標準水手且不從城市扣人） |
| `world_map.json` | 12 個政權（保留香港 `gov_hongkong` 獨立政權結構，L3A-3 暫設與其他港一致之 `2%` 稅率以排除稅率干擾）、16 座歷史港口 ＋ 6 個海上要衝節點、連通航道格數、各城特產、標準化小棟工坊與幼苗開局配置，以及 22 支混合散商船隊（19 支歸屬港船隊＋3 支自由散商，透過 `bound_to_home_port` 控制） |

---

## 二、給 Python 與 Godot 開發的共通約定

1. **所有小數一律用文字（字串）儲存，禁止 JSON 浮點數**：
   - 凡是比率、單價、彈性、佔艙、每日消耗量與距離（例如 `"0.35"`、`"10"`、`"0.005"`），在 JSON 裡一律寫成雙引號包住的文字。
   - Python 載入器會拒絕任何 JSON 浮點數（`float`），強制轉為精確有理數（`Fraction`）與定點整數（`Money` / `Quantity`），確保不同電腦與不同引擎算出來一模一樣。
   - 未來 Godot（GDScript）讀取時，也應依相同定點分母（`money_scale = 100`、`qty_scale = 1000`）解析這些十進位字串。
2. **「預留貨物」開關設計（武器、火炮）**：
   - `weapons`（武器，城防用）與 `cannons`（火炮，三級大船造船用）已完整寫入 `goods.json`、`recipes.json`、`ships.json` 與各城特產，但標記為 `"active_in_simulation": false`（`"status": "L3預留"`）。
   - L3 模擬只會把 `"active_in_simulation": true` 的 18 種貨物放進城市市場，避免沒有消耗口的軍火變成地板價死貨；待未來 L4／L5 城防與造船系統上線後，將該開關改為 `true` 即可無痛啟用。
3. **「標準化小棟工坊」與「混合船隊（歸屬港 vs 自由散商）」約定**：
   - 工坊一律為獨立小棟建築，依產品層級統一每棟 `max_workers` 上限：`T1 = 30`、`T2 = 15`、`T3 = 10`（設定於 `economy_rules.json` 的 `workshop_standards.max_workers_by_tier`）。
   - `traders[].fleets[].bound_to_home_port` 為布林旗標：`true` 表示城市歸屬商隊（`home_port_id` 同時作為起點港與歸屬母港，會在保證不虧本前提下優先補母港缺口與賺取往返利潤），`false` 表示自由散商（只以 `home_port_id` 作為開局停靠起點港，出航後全海圖自由跑商）。
   - `economy_rules.json` 的 `trader_ai` 區塊包含 L3A-3／L3A-4 排程與避撞參數：`include_port_stay_in_score`、`compare_empty_reposition_against_local`、`in_transit_cargo_discount_ratio`、`planned_return_reservation_ratio`、`home_port_return_priority_multiplier`、`home_port_max_away_hops`、`allow_reposition_piggyback_cargo`、`empty_reposition_vs_local_min_ratio`、`reposition_origin_reservation_ratio`。
4. **「待定」數值標註**：
   - `data/` 目錄下目前主要數值標記為 `L3A-5 基準價校準`、`L3A-3 初版平衡` 或 `待定`，供 L3A 基礎結構校準與後續 L3B 動態擴建階段驗證後再正式定版。

---

## 三、靜態防呆驗證檢查項目

載入 `data/` 時，[world_data.py](file:///home/antigravity/wayung0217/Project-Silver/src/silver_sim/world_data.py) 會自動檢查以下紅線，任一條違反即拒絕建世：
- 不得出現 JSON 浮點數或重複編號；
- 不得出現「雞生蛋」違法消費（貧民消費品必須由貧民自己生產，依此類推）；
- 配方不得形成循環依賴，啟用配方不得引用預留未啟用原料；
- 全部 20 種貨物皆須滿足防刷錢鐵律：`地板價 < 全世界最低理論生產成本 < 基準價 < 天花板價`；
- 全部有原料投入之二、三級加工配方（含預留 `weapons` 與 `cannons`）皆須滿足基準價加工正毛利鐵律：`成品基準價 >= (工資 + 原料基準價總和) / 日產出 × (1 + min_processing_base_margin_ratio)`，防止加工城與玩家開工坊倒掛虧損；
- 一級小船造船材料必須全數為貧民產出；一、二級船禁止配置火炮；三級大船必須配置火炮；
- 各城工坊每棟 `max_workers` 必須嚴格符合 `workshop_standards.max_workers_by_tier`（T1=30、T2=15、T3=10）；
- 全海圖 16 座港口必須經由海上要衝兩兩連通，絕不允許孤立島嶼或單向死胡同；
- 每種啟用貨物在全海圖至少要有 1 座城市能生產；每座城在職人數不得超過該階層開局人口，總人口不得超過總床位數。
