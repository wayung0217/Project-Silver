"""產生 Godot 移植專項 M0 煙霧黃金檔（godot/tests/golden/m0_smoke.json）。

內容：根目錄 data/*.json 的 SHA-256 與頂層鍵數、64-bit 整數邊界值與來源標記。
用法：
    python3 scripts/gen_godot_golden.py          # 重新寫出黃金檔
    python3 scripts/gen_godot_golden.py --check  # 僅驗證倉庫內黃金檔未被手改（供 CI 使用）
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "data"
GOLDEN_PATH = REPO_ROOT / "godot" / "tests" / "golden" / "m0_smoke.json"

# 來源封存標籤與提交（規格已定：Python 核心凍結於 l4d-accepted）。
SOURCE_TAG = "l4d-accepted"
SOURCE_COMMIT = "73c24cbd5e54b37dde58e4203c42c74377ce5299"
SCHEMA_VERSION = 1

# 64-bit 邊界測試值（用途：驗證 GDScript 解析不經 float 截斷；單位：無）。
TWO_POW_53 = 2**53
INT64_MAX = 2**63 - 1
INT64_MIN = -(2**63)
INT_BOUNDARIES: dict[str, int] = {
    "zero": 0,
    "minus_one": -1,
    "two_pow_53_plus_1": TWO_POW_53 + 1,
    "minus_two_pow_53_minus_1": -(TWO_POW_53 + 1),
    "int64_max": INT64_MAX,
    "int64_min": INT64_MIN,
}


def build_golden() -> dict[str, object]:
    data_files: dict[str, dict[str, object]] = {}
    for path in sorted(DATA_DIR.glob("*.json")):
        raw = path.read_bytes()
        parsed = json.loads(raw.decode("utf-8"))
        data_files[path.name] = {
            "sha256": hashlib.sha256(raw).hexdigest(),
            "top_level_key_count": len(parsed),
        }
    return {
        "schema_version": SCHEMA_VERSION,
        "source_tag": SOURCE_TAG,
        "source_commit": SOURCE_COMMIT,
        "int_boundaries": INT_BOUNDARIES,
        "data_files": data_files,
    }


def render(golden: dict[str, object]) -> str:
    return json.dumps(golden, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="只檢查不寫檔")
    args = parser.parse_args()
    text = render(build_golden())
    if args.check:
        if not GOLDEN_PATH.exists():
            print(f"黃金檔不存在：{GOLDEN_PATH}", file=sys.stderr)
            return 1
        if GOLDEN_PATH.read_bytes().decode("utf-8") != text:
            print("黃金檔與重新產生結果不一致（可能被手改或 data/ 已變動）", file=sys.stderr)
            return 1
        print("黃金檔檢查通過")
        return 0
    GOLDEN_PATH.parent.mkdir(parents=True, exist_ok=True)
    GOLDEN_PATH.write_bytes(text.encode("utf-8"))
    print(f"已寫出 {GOLDEN_PATH}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
