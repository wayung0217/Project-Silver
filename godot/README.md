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

## 路線圖
- `M0` 地基（分支、CI、嚴格 JSON、黃金比對器）
- `M1` Layer 0：`fixed_point`、`sea_chart`（含 128-bit 中間值安全 `mul_div` 與精確有理數輔助）
- `M2` Layer 1：`ledger`、`pricing`、`warehouse`
- `M3A` Layer 2 核心：`market`、`settlement`、`harbor_lighterage`、`hull_repair`
- `M3B` Layer 2–3：`fleet`、`population`、`trader_advisor`
- `M4A` Layer 4–5a：`buy_orders`、`auto_route`、`construction`、`shipbuilding`
- `M4B` Layer 5b：`trader_ai`（獨立驗收）
- `M4C` Layer 6：`accounting`（含城主雙分部第 20 紅線）、`broker_intel`、`merchant_advisor`、`simulation`（單城 60 天 Golden）
- `M5` Layer 7–8：`city_expansion`、`world`、`world_data`（16 城對帳）
- `M6` 海圖航行＋雙價市場買賣＋急單提示＋結構化財務報表 MVP
- `M7` 新玩法分批：疏浚／船廠升級 → 手動城建／擴城 → 金庫上貢／市長選舉（每項開工前先確認規格）
