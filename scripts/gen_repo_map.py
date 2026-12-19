"""使用 Python AST 與 JSON 掃描自動產出《白銀世紀》輕量倉庫地圖（docs/REPO_MAP.md）。

用途：讓新對話 AI 先讀一份 ~160–200 行的結構導航圖直達目標檔案與符號行號，
避免對數千行模組全檔掃描而消耗過多 Token，並讓非程式背景製作人快速掌握全局。
"""

from __future__ import annotations

import argparse
import ast
import json
from dataclasses import dataclass
from pathlib import Path

# === 格式與輸出常數（非遊戲規則參數） ===
REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT_PATH = REPO_ROOT / "docs" / "REPO_MAP.md"
MAX_SYMBOLS_PER_ROW = 4  # 單列最多呈現的核心符號數，維持地圖精簡可讀

# 資料檔白話職責對照表
DATA_ROLES: dict[str, str] = {
    "consumption.json": "居民四階層每人每日消耗與缺貨扣減／滿足獎勵設定",
    "economy_rules.json": "全域機制規則、D1 城建門檻、四帳分離與方案 A 地租、牙行、船損、駁船與造船總開關參數",
    "goods.json": "全海圖商品基準價、供需彈性、重量／體積、啟用旗標（含軍械保留）",
    "recipes.json": "工坊生產配方（原料清單、每日滿編產量、就業階層）與建築建材需求",
    "ships.json": "8 種史實船型屬性（倉容、航速、水手、吃水深淺、造船工期／料單／價格）",
    "world_map.json": "16 座歷史港口初始人口、工坊、住宅、冷啟動庫存與航道網絡拓撲",
}

# 核心模組白話職責與重點符號挑選清單（依字母序對應 src/silver_sim/*.py）
MODULE_METADATA: dict[str, tuple[str, tuple[str, ...]]] = {
    "__init__.py": ("套件公開匯出入口", ()),
    "accounting.py": (
        "獨立會計損益模組（O(1) 歸集、城主雙分部與全帳 0 誤差對帳）",
        (
            "AccountingEngine",
            "PnLBucket",
            "WorkshopGroupPnLBucket",
            "AccountingEngine.verify_city_lord_division_reconciliation",
        ),
    ),
    "auto_route.py": (
        "玩家自動循環航線價格曲線限價可買賣量求解",
        ("PlayerAutoRoute", "execute_player_auto_route_at_port"),
    ),
    "broker_intel.py": (
        "牙行雙向延遲情報簿、業主私簿、郵袋同步與純整數均值回歸",
        ("BrokerIntelNetwork", "BrokerIntelConfig"),
    ),
    "buy_orders.py": (
        "港口臨時收購急單簿（城建與造船共用，含單調版本號）",
        ("PortBuyOrderBook", "PortBuyOrder"),
    ),
    "city_expansion.py": (
        "D1 每週錯開城市動態擴建、住宅三圈選址、減產與重啟引擎",
        ("CityExpansionEngine", "CityExpansionConfig"),
    ),
    "construction.py": (
        "住宅三圈土地配額與兩階段工地施工管理器（籌料／完工）",
        ("ConstructionManager", "ConstructionProject"),
    ),
    "fixed_point.py": (
        "定點小數 Money／Quantity 基礎型別、捨入模式與快速整數建構",
        ("Money", "Quantity", "MoneyRounding"),
    ),
    "fleet.py": (
        "船型規格、船隊編制、屬性快取、船艙貨帳與停港交易裝卸",
        ("Fleet", "Ship", "ShipTypeSpec", "FleetRegistry"),
    ),
    "harbor_lighterage.py": (
        "港口水深分級、深吃水船靠淺水港駁船轉運計費與專戶收支",
        ("HarborDepth", "compute_lighterage_fee"),
    ),
    "hull_repair.py": (
        "船體自然損耗、黃燈降速／紅燈強制進塢與船塢純現金修船",
        ("HullRepairManager", "HullRepairConfig"),
    ),
    "ledger.py": (
        "八大錢包分類帳（含 CITY_LORD、CITY_TREASURY、DOCKYARD、LIGHTERAGE）、火星池、方案 A2 滾動封存與金錢守恆",
        ("AccountType", "Ledger", "MoneyFlowCategory"),
    ),
    "market.py": (
        "城市市場交易櫃檯（拉桿價格積分成交、貿易稅分帳、倉價聯動）",
        ("CityMarket",),
    ),
    "merchant_advisor.py": (
        "高級商人外部情報過濾、產銷交叉判讀與四象限評分顧問",
        ("classify_good_quadrant", "analyze_external_good_view"),
    ),
    "population.py": (
        "階層共用滿意度更新、純整數最大餘數分配與 5 步同日人口流動",
        ("allocate_largest_remainder", "run_daily_population_flow"),
    ),
    "pricing.py": (
        "城市日消耗量、產能參考與五段折線價格模型（預快取斜率積分）",
        ("FiveBandPriceModel", "compute_city_daily_consumption"),
    ),
    "sea_chart.py": (
        "16 港與海上要衝海圖、航道、最短路徑與航行時間計算",
        ("SeaChart", "compute_voyage_ticks"),
    ),
    "settlement.py": (
        "單城每日貨物結算、同配方工坊批次扣帳、薪租與雙重守恆",
        ("run_daily_settlement", "SettlementReport", "WorkshopGroupSettlementSummary"),
    ),
    "shipbuilding.py": (
        "L4C 船塢吃實體建材動態造船、軍械外包過渡與三級船廠接口",
        ("ShipbuildingManager", "ShipyardTier"),
    ),
    "simulation.py": (
        "單城完整每日迴圈整合器（含四帳分離屬性與 Step 8→10 異動標記）",
        ("SingleCitySimulation", "WorkshopState"),
    ),
    "trader_advisor.py": (
        "L2 商會戰略顧問（無狀態循環生成、三段吃水派班與航線分配）",
        ("assign_guild_mandates", "generate_candidate_loops"),
    ),
    "trader_ai.py": (
        "跨城散商 AI 主決策（雙端積分混裝買貨、7A 斬倉、7B 調度）",
        ("plan_trade_route", "capture_live_city_intel"),
    ),
    "warehouse.py": (
        "城市／玩家倉庫、雙帳面成本均價與純整數批次槽位讀寫介面",
        ("Warehouse", "InventorySlot"),
    ),
    "world.py": (
        "24 tick 多城市推進時鐘、同步日結調度、船員日薪與全圖守恆",
        ("MultiCityWorld", "WorldSimulationConfig"),
    ),
    "world_data.py": (
        "跨引擎 JSON 資料載入器、靜態防呆驗證與完整世界組裝器",
        ("load_world_data", "validate_world_data", "build_world_from_data"),
    ),
}

# 腳本用途說明
SCRIPT_ROLES: dict[str, str] = {
    "__init__.py": "腳本套件標記",
    "acceptance_scorecard.py": "360 日／多年期體檢 JSON 20 項紅線、三大賽道對標與 16 城四帳計分板萃取",
    "gen_repo_map.py": "Python AST 自動掃描腳本（產生本份 docs/REPO_MAP.md）",
    "l4b2_report_helpers.py": "駁船、船型生態與獨立會計報表共用萃取器",
    "l4c_report_helpers.py": "造船五段等待、建材全鏈路與桐油歸因萃取器",
    "run_1yr_sim.py": "L1 早期單城 360 天示範跑批腳本",
    "run_l2_verification.py": "L2 四情境暨 B4 大規模 360 天壓測腳本",
    "run_l3a_baseline.py": "真實世界 16 城 360 天診斷＋實盤體檢腳本",
    "run_l3b_long_horizon.py": "多種子多年期（5 年／12 年）體檢與滾動帳本壓測腳本",
    "run_l4a_diagnostic.py": "L4A 三組病因唯讀 360 天診斷腳本",
    "summarize_l3b_long_horizon.py": "多種子多年期跨里程碑彙總報表產生器",
}

# 測試檔案白話覆蓋說明
TEST_ROLES: dict[str, str] = {
    "test_auto_route.py": "自動循環航線價格限價與可買賣量求解",
    "test_broker_intel.py": "F2 牙行延遲情報簿、郵袋雙向同步與純整數回歸",
    "test_buy_orders.py": "港口收購急單簿、版本號更新與優先交貨",
    "test_city_expansion.py": "D1 城市動態擴建、住宅三圈選址與封存／重啟",
    "test_config.py": "L1/L2 凍結設定表參數合法性檢查",
    "test_construction.py": "兩階段工地施工籌料、完工落成與活躍工地索引",
    "test_fixed_point.py": "定點小數 Money/Quantity 精度與捨入規則",
    "test_fleet.py": "船型、船隊屬性快取與港口裝卸守恆",
    "test_four_account_treasury.py": "L4D 四帳分離、方案 A 定額地租、100% 貿易稅、G1/G2 護欄與城主雙分部 0 誤差對帳",
    "test_hull_repair.py": "L4B 船體自然損耗、黃紅燈與進塢修船",
    "test_l2_scenarios.py": "L2 多城市四大標準運輸情境驗證",
    "test_l3a_baseline.py": "L3A 360 天體檢腳本短天數煙霧驗證",
    "test_l3b_long_horizon.py": "L3B 長天期腳本、滾動封存與多里程碑驗證",
    "test_l4a_diagnostic.py": "L4A 三組病因診斷腳本驗證",
    "test_l4b2_ships_lighterage_accounting.py": "8 種船型、淺港駁船、會計 O(1) 歸集與群組直通",
    "test_l4c_shipbuilding.py": "L4C 動態造船、軍械外包、三段派班與三帳接口預留",
    "test_ledger.py": "錢包分類帳、火星池與方案 A2 分段封存防呆",
    "test_market.py": "城市市場拉桿曲線積分成交與貿易稅分帳",
    "test_merchant_advisor.py": "高級商人跨城情報過濾與四象限判斷",
    "test_population.py": "階層滿意度、純整數最大餘數法與 5 步人口流動",
    "test_pricing.py": "每日消耗量、產能參考與五段價格曲線積分",
    "test_scenarios_phase5.py": "單城五情境、地段住宅分配與 Step 8→10 異動標記",
    "test_sea_chart.py": "海圖路徑距離、要衝航道與航行 tick 計算",
    "test_settlement.py": "每日貨物結算、工坊缺料整數扣帳 0 漂移與守恆",
    "test_trader_advisor.py": "L2 商會顧問循環生成與船隊委任派班",
    "test_trader_ai.py": "散商混裝採購、7A 斬倉、7B 調度與帳本增量掃描",
    "test_warehouse.py": "倉庫雙帳面成本、均價計算與批次槽位介面",
    "test_world.py": "多城市 24 tick 時鐘與跨海全域雙重守恆",
    "test_world_data.py": "JSON 資料載入驗證與零 Magic Number／浮點紅線",
}


@dataclass(frozen=True, slots=True)
class ModuleAstInfo:
    filename: str
    lines: int
    runtime_deps: tuple[str, ...]
    symbol_lines: dict[str, int]


def _count_lines(text: str) -> int:
    if not text:
        return 0
    return text.count("\n") + (0 if text.endswith("\n") else 1)


def _is_type_checking_guard(node: ast.If) -> bool:
    test = node.test
    return (isinstance(test, ast.Name) and test.id == "TYPE_CHECKING") or (
        isinstance(test, ast.Attribute) and test.attr == "TYPE_CHECKING"
    )


def _collect_runtime_deps(node: ast.AST, self_filename: str, deps: set[str]) -> None:
    if isinstance(node, ast.If) and _is_type_checking_guard(node):
        return
    if isinstance(node, ast.ImportFrom) and node.module:
        if node.module.startswith("silver_sim."):
            dep_file = f"{node.module.split('.')[1]}.py"
            if dep_file != self_filename:
                deps.add(dep_file)
    for child in ast.iter_child_nodes(node):
        _collect_runtime_deps(child, self_filename, deps)


def _scan_python_module(path: Path) -> ModuleAstInfo:
    src = path.read_text(encoding="utf-8")
    tree = ast.parse(src, filename=str(path))
    deps: set[str] = set()
    symbol_lines: dict[str, int] = {}

    for node in tree.body:
        if isinstance(node, (ast.ClassDef, ast.FunctionDef)):
            symbol_lines[node.name] = node.lineno
            if isinstance(node, ast.ClassDef):
                for item in node.body:
                    if isinstance(item, ast.FunctionDef):
                        symbol_lines[f"{node.name}.{item.name}"] = item.lineno

    _collect_runtime_deps(tree, path.name, deps)

    return ModuleAstInfo(
        filename=path.name,
        lines=_count_lines(src),
        runtime_deps=tuple(sorted(deps)),
        symbol_lines=symbol_lines,
    )


def _compute_porting_layers(modules: dict[str, ModuleAstInfo]) -> list[tuple[int, list[str]]]:
    """依執行期內部依賴拓撲分層（Layer 0 為零依賴底層；排除 __init__.py）。"""
    core_names = sorted(name for name in modules if name != "__init__.py")
    layer_of: dict[str, int] = {}

    def resolve_layer(name: str, visiting: set[str]) -> int:
        if name in layer_of:
            return layer_of[name]
        visiting.add(name)
        max_dep = -1
        for dep in modules[name].runtime_deps:
            if dep in modules and dep not in visiting and dep != "__init__.py":
                dep_layer = resolve_layer(dep, visiting)
                if dep_layer > max_dep:
                    max_dep = dep_layer
        visiting.remove(name)
        resolved = max_dep + 1
        layer_of[name] = resolved
        return resolved

    for mod_name in core_names:
        resolve_layer(mod_name, set())

    buckets: dict[int, list[str]] = {}
    for mod_name, lyr in layer_of.items():
        buckets.setdefault(lyr, []).append(mod_name)
    return [(lyr, sorted(names)) for lyr, names in sorted(buckets.items())]


def _describe_json_summary(path: Path) -> str:
    raw = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(raw, dict):
        keys = list(raw.keys())
        preview = ", ".join(keys[:MAX_SYMBOLS_PER_ROW])
        suffix = "..." if len(keys) > MAX_SYMBOLS_PER_ROW else ""
        return f"Keys({len(keys)}): {preview}{suffix}"
    if isinstance(raw, list):
        return f"Array({len(raw)} items)"
    return type(raw).__name__


GODOT_ROLES: dict[str, str] = {
    "godot/config/m7_port_projects.json": "M7-1 港務大工程設定（疏浚轉深、船廠小→中→大規費／工期／建材與追價，零浮點）",
    "godot/config/m7_m72_rules.json": "M7-2 玩家商棧開辦費、六檔無冷卻調產與自動航線預設純整數設定檔",
    "godot/ui/config/new_game_defaults.json": "開局商號預設、三檔本金規模與自動存檔槽數參數",
    "godot/ui/config/port_tier_rules.json": "Lv1～Lv5 港口地標升階建築棘輪規則",
    "godot/ui/config/sea_map_layout.json": "3200×2400 大海圖 16 港＋6 航點座標與尺度設定",
    "godot/ui/config/ui_theme_palette.json": "44 項美術檔名色票、9-Slice/3-Slice 切片邊距與彈窗幾何",
    "godot/ui/config/ui_frame_specs.json": "G8 邊框切片、safe_inset 安全區、三級彈窗尺寸與間距 Token 單一真相（純整數零浮點）",
    "godot/core/world/player_industry_rules.gd": "M7-2 玩家商棧、工坊調產與自動航線純整數規則設定載入器",
    "godot/core/world/port_projects.gd": "M7-1 港務大工程兩階段籌料施工與升階管理器",
    "godot/core/world/world_save.gd": "純整數無損存讀檔總協調器（支援 v1 向後相容與五大紅線校驗）",
    "godot/ui/services/game_session.gd": "UI 純整數／BigFrac 會話門面、市場／財報／城建／造船塢與自動航線資料組裝",
    "godot/ui/services/save_slot_manager.gd": "user://saves/ 自動與手動槽位管理與原子寫入服務",
    "godot/ui/world_map/shipyard_modal.gd": "M7-1 ② 造船塢三分頁彈窗（7 款可造船型、修船／拆調併、疏浚／船廠擴建）",
    "godot/ui/world_map/warehouse_modal.gd": "M7-2 ⑥ 本號商棧貨倉雙分頁彈窗（外港設棧、18 貨倉船免稅互搬、16 港總覽與跳轉捷徑）",
    "godot/ui/world_map/player_housing_modal.gd": "M7-2 ⑧ 本號民居院落互動彈窗（三圈限額、立項興建、商棧／船艙雙源直投與 4 階租金明細）",
    "godot/ui/world_map/player_workshop_modal.gd": "M7-2 ⑨ 本號工坊實業互動彈窗（特產白名單、建廠直投、六檔無冷卻調產封存與餘料可撐天數）",
    "godot/ui/world_map/auto_route_modal.gd": "M7-2 ③ 自動循環航線雙欄配置彈窗（雙港範本、多站點／純字串限價買賣裝卸、自動修船與環形日誌）",
    "godot/ui/world_map/placeholder_modal.gd": "餘下 2 個未開放功能印匾彈窗（市舶司公庫、牙行商會）",
    "godot/ui/world_map/dev_console_panel.gd": "M7-1 開發者測試司浮動面板（反引號開關、合規股東注資＋天數快進）",
    "godot/ui/world_map/world_map_screen.gd": "大海圖／城內景主控舞台與單一互斥彈窗調度器",
    "godot/tests/golden_runner.gd": "31 套／378,201 項核心黃金跨語言 0 誤差總回歸跑者",
    "godot/tests/m5_scorecard_runner.gd": "16 城 Scorecard 總體檢報表器（360 天雲端長跑與 17 紅線驗證）",
    "godot/tests/m6_ui_smoke_runner.gd": "M6 + G6B + G7A + G7B 雲端 CI UI 煙霧總測試（godot-ui-smoke）",
    "godot/tests/g6b_batch1_saveload_parity.gd": "G6B 純整數存讀檔 10 天逐位元 0 raw 對照與防竄改測試",
    "godot/tests/g6b_batch2_ui_saveload_smoke.gd": "G6B 三商船開局設置、系統選單與存讀檔 UI 煙霧測試",
    "godot/tests/g7a_batch1_port_projects_parity.gd": "M7-1 批次一：7 船資格、雙軌籌料疏浚擴建、直接調艦與 15 日 0 raw 對照",
    "godot/tests/g7a_batch2_shipyard_ui_smoke.gd": "M7-1 批次二：造船塢三分頁、三入口、拆調併與存讀檔 UI 閉環煙霧測試",
    "godot/tests/g7b_batch1_core_parity.gd": "M7-2 批次一：外港開棧、工地免稅直投原子撤單、六檔調產、自動航線日誌與 15 日 0 raw 對照",
    "godot/tests/g7b_batch2_industry_warehouse_ui_smoke.gd": "M7-2 批次二：雙分頁商棧、本號住宅／工坊建構直投調產與隔離存讀檔 UI 煙霧測試",
    "godot/tests/g7b_batch3_autoroute_ui_smoke.gd": "M7-2 批次三：自動循環航線雙欄、純字串限價、雙港範本、虛線預覽與隔離存讀檔 UI 煙霧測試",
}


def _collect_godot_entries(root: Path) -> list[tuple[str, int, str]]:
    godot_dir = root / "godot"
    if not godot_dir.is_dir():
        return []
    entries: list[tuple[str, int, str]] = []
    targets: list[Path] = []
    targets.extend(sorted((godot_dir / "config").glob("*.json")))
    targets.extend(sorted((godot_dir / "ui" / "config").glob("*.json")))
    for sub in ("core", "ui", "tests"):
        sub_dir = godot_dir / sub
        if sub_dir.is_dir():
            targets.extend(sorted(sub_dir.rglob("*.gd")))
    for p in targets:
        rel = p.relative_to(root).as_posix()
        lines = _count_lines(p.read_text(encoding="utf-8"))
        if rel in GODOT_ROLES:
            role = GODOT_ROLES[rel]
        elif rel.startswith("godot/core/"):
            role = "Godot Headless 純整數模擬核心模組"
        elif rel.startswith("godot/ui/"):
            role = "Godot 介面／服務模組"
        elif rel.startswith("godot/tests/"):
            role = "Godot 黃金比對或無頭 UI 煙霧測試"
        else:
            role = "Godot 設定檔"
        entries.append((rel, lines, role))
    return entries


TOOLS_ROLES: dict[str, str] = {
    "tools/visual/ui_asset_and_code_audit.py": "美術貼圖像素／色盤／光影／9-Slice 實測、UI 壞味道／黑名單掃描與舊測試斷言盤點工具（工具 A）",
    "tools/visual/ui_snapshot_runner.gd": "Godot 無頭 OpenGL3 真渲染截圖與可見 Control 節點樹 JSON 匯出器（支援 empty/normal/stress 三態）",
    "tools/visual/run_snapshots.sh": "依最大解析度啟動 xvfb-run + Godot 4.8 軟體渲染截圖之薄封裝腳本",
    "tools/visual/run_visual_gate.sh": "一鍵雙解析度視覺自檢閘門（串聯截圖→X光→審美體檢，支援 --enforce 硬攔截）",
    "tools/visual/ui_xray_overlay.py": "UI X 光紅線除錯疊圖器（安全區綠框、越界／重疊／裁切紅塊、間距黃尺，工具二）",
    "tools/visual/aesthetic_thresholds.json": "Python 審美體檢獨立浮點閾值、核准色盤與動態渲染黑名單規則",
    "tools/visual/aesthetic_linter.py": "量化審美 5 大紅綠燈閘門＋6 題是非自檢計分卡產生器（工具三＋工具七）",
    "tools/visual/frame_stress_sheet.py": "九宮格／三宮格極端比例拉伸壓力表 Contact Sheet 產生器（工具四）",
    "tools/visual/visual_diff_gate.py": "純 Pillow+NumPy 視窗化 SSIM/MAE 視覺回歸差異閘門與三聯熱力圖（工具五）",
    "tools/visual/blender_turntable_check.py": "Blender 3D 四宮格正交預覽、Z≈0 接地與 80% 巷弄退縮檢查器（工具六）",
}


def _collect_tools_entries(root: Path) -> list[tuple[str, int, str]]:
    tools_dir = root / "tools"
    if not tools_dir.is_dir():
        return []
    targets: list[Path] = []
    for ext in ("*.py", "*.gd", "*.sh", "*.json"):
        targets.extend(tools_dir.rglob(ext))
    entries: list[tuple[str, int, str]] = []
    for p in sorted(targets):
        rel = p.relative_to(root).as_posix()
        lines = _count_lines(p.read_text(encoding="utf-8", errors="replace"))
        role = TOOLS_ROLES.get(rel, "視覺或開發輔助工具腳本")
        entries.append((rel, lines, role))
    return entries


def build_repo_map_markdown(root: Path = REPO_ROOT) -> str:
    """掃描倉庫並產生 docs/REPO_MAP.md 完整 Markdown 字串。"""
    data_files = sorted((root / "data").glob("*.json"))
    src_files = sorted((root / "src" / "silver_sim").glob("*.py"))
    script_files = sorted((root / "scripts").glob("*.py"))
    test_files = sorted((root / "tests").glob("test_*.py"))
    godot_entries = _collect_godot_entries(root)
    tools_entries = _collect_tools_entries(root)

    src_infos: dict[str, ModuleAstInfo] = {
        p.name: _scan_python_module(p) for p in src_files
    }
    test_stats: dict[str, tuple[int, int]] = {}
    for p in test_files:
        txt = p.read_text(encoding="utf-8")
        tree = ast.parse(txt, filename=str(p))
        cnt = sum(
            1
            for n in tree.body
            if isinstance(n, ast.FunctionDef) and n.name.startswith("test_")
        )
        test_stats[p.name] = (_count_lines(txt), cnt)

    total_src_lines = sum(info.lines for info in src_infos.values())
    total_script_lines = sum(_count_lines(p.read_text(encoding="utf-8")) for p in script_files)
    total_test_lines = sum(v[0] for v in test_stats.values())
    total_test_cases = sum(v[1] for v in test_stats.values())
    total_godot_lines = sum(item[1] for item in godot_entries)
    total_tools_lines = sum(item[1] for item in tools_entries)

    out: list[str] = [
        "# 《白銀世紀》（Project-Silver）倉庫地圖（REPO MAP）",
        "",
        f"> 自動掃描統計：`data/` {len(data_files)} 檔 ｜ `src/silver_sim/` {len(src_infos)} 檔 ({total_src_lines:,} 行) ｜ `scripts/` {len(script_files)} 檔 ({total_script_lines:,} 行) ｜ `tests/` {len(test_files)} 檔 ({total_test_lines:,} 行, {total_test_cases} 項頂層測試) ｜ `godot/` {len(godot_entries)} 檔 ({total_godot_lines:,} 行) ｜ `tools/` {len(tools_entries)} 檔 ({total_tools_lines:,} 行)。新增／拆分模組請重跑 `PYTHONPATH=src python3 scripts/gen_repo_map.py`。",
        "",
        "## A. 模組、資料檔、腳本與測試一覽表",
        "",
        "### A1. 世界資料層（`data/`）",
        "| 檔案 | 行數 | 結構摘要 | 白話職責 |",
        "|---|---:|---|---|",
    ]
    for dp in data_files:
        d_lines = _count_lines(dp.read_text(encoding="utf-8"))
        d_summary = _describe_json_summary(dp)
        d_role = DATA_ROLES.get(dp.name, "世界資料定義檔")
        out.append(f"| `{dp.name}` | {d_lines} | {d_summary} | {d_role} |")

    out.extend([
        "",
        "### A2. 模擬核心（`src/silver_sim/`）",
        "| 模組 | 行數 | 白話職責 | 核心符號與行號 | 執行期依賴 |",
        "|---|---:|---|---|---|",
    ])
    for fname in sorted(src_infos.keys()):
        info = src_infos[fname]
        role, wanted = MODULE_METADATA.get(fname, ("模擬子模組", ()))
        sym_parts: list[str] = []
        for sym in wanted[:MAX_SYMBOLS_PER_ROW]:
            ln = info.symbol_lines.get(sym)
            sym_parts.append(f"`{sym}`:L{ln}" if ln else f"`{sym}`")
        syms_str = " / ".join(sym_parts) if sym_parts else "—"
        deps_str = (
            ", ".join(f"`{d[:-3]}`" for d in info.runtime_deps)
            if info.runtime_deps
            else "無（底層）"
        )
        out.append(f"| `{fname}` | {info.lines} | {role} | {syms_str} | {deps_str} |")

    sim_info = src_infos.get("simulation.py")
    ledger_info = src_infos.get("ledger.py")
    mkt_info = src_infos.get("market.py")
    stl_info = src_infos.get("settlement.py")
    ce_info = src_infos.get("city_expansion.py")
    acct_info = src_infos.get("accounting.py")
    sb_info = src_infos.get("shipbuilding.py")
    hl_info = src_infos.get("harbor_lighterage.py")
    wd_info = src_infos.get("world_data.py")

    def _sym_ref(mod: ModuleAstInfo | None, sym: str) -> str:
        if mod is None:
            return f"`{sym}`"
        ln = mod.symbol_lines.get(sym)
        return f"`{mod.filename}:L{ln}`" if ln else f"`{mod.filename}`"

    out.extend([
        "",
        "#### 四帳分離與市政金庫快查座標（L4D 已定案）",
        f"- **錢包與帳戶型別**：{_sym_ref(ledger_info, 'AccountType')}（八大錢包 `CITY`、`CITY_LORD`、`CITY_TREASURY`、`GOV`、`PLAYER`、`TRADER`、`DOCKYARD`、`LIGHTERAGE` ＋ `MARS_POOL`、11 類金錢流含 `LAND_RENT` 與滾動分段重播）。",
        f"- **單城四帳屬性**：城主 {_sym_ref(sim_info, 'SingleCitySimulation.city_lord_account')} ／ 城市金庫 {_sym_ref(sim_info, 'SingleCitySimulation.municipal_treasury_account')} ／ 市長私庫 {_sym_ref(sim_info, 'SingleCitySimulation.governor_account')}（僅限 `PLAYER`／`TRADER`，嚴格公私分離）。",
        f"- **稅租與市場結算入口**：市場貿易稅 {_sym_ref(mkt_info, 'CityMarket')}（四帳設 `1.00` 全進公庫、`GOV` 零元略過）；方案 A 地租與工坊鎖價日結 {_sym_ref(stl_info, 'run_daily_settlement')}；駁船 {_sym_ref(hl_info, 'compute_lighterage_fee')} 與造船 {_sym_ref(sb_info, 'ShipbuildingManager')}。",
        f"- **城建財政與世界旗標**：D1 擴建 {_sym_ref(ce_info, 'CityExpansionEngine')}（護欄 `G1 + G2`）；旗標 `separate_city_treasury_enabled` 與世界組裝 {_sym_ref(wd_info, 'build_world_from_data')}。",
        f"- **零誤差會計對帳**：{_sym_ref(acct_info, 'AccountingEngine')} 與 {_sym_ref(acct_info, 'AccountingEngine.verify_city_lord_division_reconciliation')}（現金調節與城主雙分部對總帳皆 `0 raw`）。",
        "",
        "### A3. 驗證、壓測與工具腳本（`scripts/`）",
        "| 腳本 | 行數 | 用途說明 |",
        "|---|---:|---|",
    ])
    for sp in script_files:
        s_lines = _count_lines(sp.read_text(encoding="utf-8"))
        s_role = SCRIPT_ROLES.get(sp.name, "輔助腳本")
        out.append(f"| `{sp.name}` | {s_lines} | {s_role} |")

    out.extend([
        "",
        "### A4. 自動化測試清單（`tests/`）",
        "| 測試檔案 | 行數 | 測試數 | 覆蓋模組／主題 |",
        "|---|---:|---:|---|",
    ])
    for tname in sorted(test_stats.keys()):
        t_lines, t_cnt = test_stats[tname]
        if tname.startswith("test_golden_l2_"):
            t_role = "L2 多城市階段標準答案（Golden）回歸驗證"
        elif tname.startswith("test_golden_"):
            t_role = "L1 單城階段標準答案（Golden）回歸驗證"
        else:
            t_role = TEST_ROLES.get(tname, "專項回歸測試")
        out.append(f"| `{tname}` | {t_lines} | {t_cnt} | {t_role} |")

    out.extend([
        "",
        "### A5. 核心規格與驗收檔案索引（`docs/`・`config/`）",
        "- **現行唯一經濟規格**：`docs/design/economy_v15.md`（含 §2 四帳業主、§4 八大錢包／方案 A 地租／`100%` 貿易稅、§7.7 城主雙分部會計、§8 D1 擴建與 `G1+G2`、§11.K 驗收紅線）。",
        "- **視覺與歷史規格**：`docs/design/Project-Silver-Image-v1.md`（UI 與美術規格）；`docs/design/economy_v6.md` ～ `economy_v14.md`（歷史封存原檔）。",
        "- **凍結參數設定層**：`config/economy_params.py`（L1/L2 舊單元／Golden 測試共用；L3 起所有世界數值一律由 `data/*.json` 載入）。",
        "- **關鍵驗收報告**：`docs/reports/l4d_v15_verification.md`（L4D 四帳分離與 Python 終版 `l4d-accepted` 360d/5y/12y 驗證）、`docs/reports/perf_memory_opt_verification.md`（減負專項驗證）、`docs/reports/l4c_v14_verification.md`（L4C 基線）。",
        "- **開發交接日誌**：`DEV_LOG.md`（開工僅讀頂端「給 AI 的使用與續寫規範」與最末尾最新驗收條目，省 Token 免掃全文）。",
        "",
        "### A6. Godot 4.8 / GDScript 移植層（`godot/`）",
        "| 路徑 | 行數 | 白話職責 |",
        "|---|---:|---|",
    ])
    for rel_g, lines_g, role_g in godot_entries:
        out.append(f"| `{rel_g}` | {lines_g} | {role_g} |")
    out.extend([
        "",
        "### A7. 視覺與輔助工具鏈（`tools/`）",
        "| 路徑 | 行數 | 白話職責 |",
        "|---|---:|---|",
    ])
    for rel_t, lines_t, role_t in tools_entries:
        out.append(f"| `{rel_t}` | {lines_t} | {role_t} |")
    out.extend([
        "",
        "## B. 每小時 Tick 與每日結算（Steps 1–11）呼叫拓撲",
        "",
        "```text",
        f"MultiCityWorld.advance_tick ({_sym_ref(src_infos.get('world.py'), 'MultiCityWorld.advance_tick').strip('`')}) [每日 24 ticks]",
        f" ├─ 0. 船塢待建排程啟動 -> ShipbuildingManager.activate_pending_orders ({_sym_ref(sb_info, 'ShipbuildingManager.activate_pending_orders').strip('`')})",
        f" ├─ 1. 海上航行與靠港 -> 郵袋雙向同步牙行 + HullRepair 損耗/進塢 + Lighterage 淺港駁船 + 船隊屬性快取檢查",
        f" ├─ 2. 停港散商貿易決策 -> trader_ai.plan_trade_route ({_sym_ref(src_infos.get('trader_ai.py'), 'plan_trade_route').strip('`')}) -> 市場/版本化急單成交 -> AccountingEngine",
        f" └─ 3. 第 24 tick 同步日結 -> _run_world_daily_settlement ({_sym_ref(src_infos.get('world.py'), 'MultiCityWorld._run_world_daily_settlement').strip('`')})",
        f"     ├─ Steps 1–8: SingleCitySimulation.advance_day_steps_1_to_8 ({_sym_ref(sim_info, 'SingleCitySimulation.advance_day_steps_1_to_8').strip('`')})",
        f"     │   ├─ Step 1: 鎖定開盤市價 ＋ 地段優先雙指標住宅住滿 (_build_housing_occupancies)",
        f"     │   ├─ Steps 2–5: 居民供應/付款 ＋ 工坊同配方批次領料整數扣帳/入庫 ＋ 活躍工地補料 ＋ 工資租金 ({_sym_ref(src_infos.get('settlement.py'), 'run_daily_settlement').strip('`')})",
        f"     │   ├─ Steps 6–7: 滿意度更新 ＋ 純整數 divmod 五步人口流動 ({_sym_ref(src_infos.get('population.py'), 'run_daily_population_flow').strip('`')})",
        f"     │   └─ Step 8: 工地完工落成啟用 ＋ 暫行更新消耗參考（建立 Step 8→10 異動標記）",
        f"     ├─ Step 9: D1 每週錯開城市擴建/降產/重啟 ({_sym_ref(ce_info, 'CityExpansionEngine.on_daily_settlement_step9').strip('`')})",
        f"     ├─ Step 9.5: L4C 造船本港直購/掛單/開工/完工 ({_sym_ref(sb_info, 'ShipbuildingManager.run_daily_settlement_step').strip('`')})",
        f"     ├─ Step 10: finalize_day_step_10 ({_sym_ref(sim_info, 'SingleCitySimulation.finalize_day_step_10').strip('`')})（未異動則沿用消耗參考，仍必重算開盤價 ＋ 單城守恆）",
        f"     └─ Step 11: 會計群組小計直通 ({_sym_ref(acct_info, 'AccountingEngine.record_city_daily_settlement').strip('`')}) ＋ 船員日薪 ＋ 顧問週檢 ({_sym_ref(src_infos.get('trader_advisor.py'), 'assign_guild_mandates').strip('`')}) ＋ 全世界雙重守恆",
        "```",
        "",
        "## C. 日後移植 Godot / GDScript 建議分層順序",
        "",
        "依執行期實際依賴拓撲由底層（無依賴）往上搬遷，便於逐層對照 Python `0` 誤差驗證：",
    ])

    layers = _compute_porting_layers(src_infos)
    layer_notes: dict[int, str] = {
        0: "零依賴數值與海圖基石；GDScript 直接採用 64-bit 整數替代 Fraction",
        1: "錢包分類帳與分段封存、五段純有理數定價曲線、倉庫雙帳面均價",
        2: "淺港駁船、船體損耗維修、市場搓合、工坊批次日結、顧問循環生成",
        3: "船隊屬性快取、純整數 5 步人口流動與平手規則",
        4: "自動循環航線限價求解、版本化收購急單簿",
        5: "活躍工地管理、L4C 動態造船、跨城散商 AI 主決策",
        6: "獨立會計、牙行延遲情報、高級商人情報過濾、單城每日模擬器",
        7: "D1 城市動態擴建、24 tick 世界總時鐘",
        8: "跨引擎 JSON 資料載入與世界組裝器（最末接線）",
    }
    for lyr, mod_list in layers:
        note = layer_notes.get(lyr, f"高階組合與決策／資料組裝層（第 {lyr} 層）")
        mods_fmt = "、".join(f"`{m[:-3]}`" for m in mod_list)
        out.append(f"- **Layer {lyr}（{note}）**：{mods_fmt}")

    out.extend([
        "",
        "## D. 已驗證效能與記憶體護欄（後續專項勿破壞）",
        "",
        "- **長跑分類帳滾動封存（`ledger.py`）**：啟用封存後保留獨立分段重播與單調全域序號游標，過期序號必拋例外。",
        "- **工坊與急單防漂移（`settlement.py` / `buy_orders.py` / `fleet.py`）**：領料嚴守 `workshop_id` 順序逐座整數扣帳；調價／入出庫／損耗修船即時使版本或快取失效。",
        "- **Step 8→10 異動標記（`simulation.py`）**：僅跳過無異動時的消耗／產能規模重算，開盤市價仍每日依最新庫存更新。",
        "",
    ])
    return "\n".join(out)


def main() -> int:
    parser = argparse.ArgumentParser(description="自動掃描並產生 docs/REPO_MAP.md")
    parser.add_argument(
        "--output",
        type=Path,
        default=DEFAULT_OUTPUT_PATH,
        help="輸出 Markdown 檔案路徑（預設 docs/REPO_MAP.md）",
    )
    args = parser.parse_args()
    content = build_repo_map_markdown(REPO_ROOT)
    out_path: Path = args.output
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(content, encoding="utf-8")
    print(f"Wrote {out_path} ({_count_lines(content)} lines)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
