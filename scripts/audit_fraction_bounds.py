"""Fraction 溢位唯讀審計（供 Godot int64 ＋ 128-bit 中間值移植決策）。

不修改任何核心檔案；只做兩件事：
1. 靜態掃描 src/silver_sim/*.py：列出「可變狀態類別」（非 frozen dataclass／一般類別）中宣告為 Fraction 的欄位。
2. 動態觀測：短天數（預設 10 天，Seed 42，16 城實盤）跑模擬，攔截 Fraction 建立，
   記錄分子／分母最大位元數，以及超過 62 位元（int64 風險）的建立位置。
並以 12 年終局規模（`docs/reports/l4d_v15_verification.md`：城主合計現金 ≈ 5.5×10^8 元、金庫 ≈ 1.23×10^8 元，
× money_scale 100 ≈ 1.32×10^11 raw ≈ 2^37）做代數上界推導。

執行時間目標 < 5 秒；嚴禁用於 360 天／12 年長測（長測交由 GitHub Actions）。
用法：PYTHONPATH=src python3 scripts/audit_fraction_bounds.py [--days 10]
"""

from __future__ import annotations

import argparse
import ast
import sys
import time
from collections import Counter
from fractions import Fraction
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
SRC_DIR = REPO_ROOT / "src" / "silver_sim"
DATA_DIR = REPO_ROOT / "data"

DEFAULT_DAYS = 10
DEFAULT_SEED = 42
# 12 年終局最大 raw 規模（用途：代數上界；單位：最小貨幣單位；來源：l4d_v15 驗證報告 1.32×10^11）。
TWELVE_YEAR_MAX_MONEY_RAW = 132_000_000_000
INT64_BITS = 63
INTERMEDIATE_BITS = 126
INT64_RISK_BITS = 62
TOP_SITES = 14
TIME_BUDGET_SECONDS = 5.0


def _annotation_mentions_fraction(node: ast.expr | None) -> bool:
    return node is not None and "Fraction" in ast.unparse(node)


def _is_frozen_dataclass(cls: ast.ClassDef) -> bool:
    for dec in cls.decorator_list:
        text = ast.unparse(dec)
        if "dataclass" in text and "frozen=True" in text:
            return True
    return False


def static_scan() -> list[tuple[str, str, list[str]]]:
    """回傳 (檔名, 類別名, Fraction 欄位) ——僅含可變狀態類別。"""
    out: list[tuple[str, str, list[str]]] = []
    for path in sorted(SRC_DIR.glob("*.py")):
        tree = ast.parse(path.read_text(encoding="utf-8"))
        for cls in [n for n in ast.walk(tree) if isinstance(n, ast.ClassDef)]:
            if _is_frozen_dataclass(cls):
                continue
            fields: list[str] = []
            for stmt in cls.body:
                if isinstance(stmt, ast.AnnAssign) and _annotation_mentions_fraction(stmt.annotation):
                    fields.append(ast.unparse(stmt.target))
            for node in ast.walk(cls):
                if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Attribute):
                    if _annotation_mentions_fraction(node.annotation):
                        fields.append(ast.unparse(node.target))
            if fields:
                out.append((path.name, cls.name, sorted(set(fields))))
    return out


class _Probe:
    def __init__(self) -> None:
        self.max_num_bits = 0
        self.max_den_bits = 0
        self.created = 0
        self.risk_sites: Counter[str] = Counter()
        self.site_max_bits: dict[str, int] = {}

    def record(self, n: int, d: int, depth: int) -> None:
        self.created += 1
        nb = abs(n).bit_length()
        db = d.bit_length()
        if nb > self.max_num_bits:
            self.max_num_bits = nb
        if db > self.max_den_bits:
            self.max_den_bits = db
        if nb > INT64_RISK_BITS or db > INT64_RISK_BITS:
            frame: Any = sys._getframe(depth)
            while frame is not None and Path(frame.f_code.co_filename).name == "fractions.py":
                frame = frame.f_back
            if frame is None:
                return
            site = f"{Path(frame.f_code.co_filename).name}:{frame.f_lineno} ({frame.f_code.co_name})"
            self.risk_sites[site] += 1
            self.site_max_bits[site] = max(self.site_max_bits.get(site, 0), nb, db)


def dynamic_observe(days: int) -> tuple[_Probe, float]:
    from silver_sim.world_data import build_world_from_data, load_world_data

    probe = _Probe()
    frac_cls: Any = Fraction
    orig_new: Any = frac_cls.__new__
    orig_coprime: Any = frac_cls._from_coprime_ints.__func__

    def patched_new(cls: Any, numerator: Any = 0, denominator: Any = None) -> Fraction:
        obj: Fraction = orig_new(cls, numerator, denominator)
        probe.record(obj.numerator, obj.denominator, 2)
        return obj

    def patched_coprime(cls: Any, numerator: int, denominator: int) -> Fraction:
        obj: Fraction = orig_coprime(cls, numerator, denominator)
        probe.record(numerator, denominator, 2)
        return obj

    bundle = load_world_data(DATA_DIR)
    built = build_world_from_data(bundle, seed_override=DEFAULT_SEED)
    t0 = time.perf_counter()
    frac_cls.__new__ = patched_new
    frac_cls._from_coprime_ints = classmethod(patched_coprime)
    try:
        for _ in range(days):
            built.world.advance_day()
    finally:
        frac_cls.__new__ = orig_new
        frac_cls._from_coprime_ints = classmethod(orig_coprime)
    return probe, time.perf_counter() - t0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--days", type=int, default=DEFAULT_DAYS)
    args = parser.parse_args()
    t_start = time.perf_counter()

    print("== 1. 靜態掃描：可變狀態類別中的 Fraction 欄位 ==")
    scan = static_scan()
    for fname, cname, fields in scan:
        print(f"  {fname}::{cname}: {', '.join(fields)}")
    print(f"  共 {len(scan)} 個類別（frozen dataclass 視為不可變值／設定，已排除）")

    print(f"== 2. 動態觀測：{args.days} 天、Seed {DEFAULT_SEED}、16 城實盤 ==")
    probe, sim_seconds = dynamic_observe(args.days)
    print(f"  建立 Fraction 次數：{probe.created}")
    print(f"  分子最大位元數：{probe.max_num_bits}；分母最大位元數：{probe.max_den_bits}")
    print(f"  超過 {INT64_RISK_BITS} 位元的建立位置（前 {TOP_SITES}）：")
    ranked = sorted(probe.risk_sites, key=lambda k: (-probe.site_max_bits[k], k))
    for site in ranked[:TOP_SITES]:
        print(f"    {site}: 次數 {probe.risk_sites[site]}，最大 {probe.site_max_bits[site]} 位元")
    if not probe.risk_sites:
        print("    （無）")

    print("== 3. 代數上界（12 年終局）==")
    money_bits = TWELVE_YEAR_MAX_MONEY_RAW.bit_length()
    print(f"  最大金額 raw ≈ {TWELVE_YEAR_MAX_MONEY_RAW} → {money_bits} 位元")
    print(f"  兩個金額 raw 相乘 ≤ {2 * money_bits} 位元（128-bit 中間值上限 {INTERMEDIATE_BITS}，"
          f"{'充裕' if 2 * money_bits <= INTERMEDIATE_BITS else '不足'}）")
    print(f"  三個金額 raw 連乘 ≤ {3 * money_bits} 位元（超過 {INTERMEDIATE_BITS} 者必須先約分或改用分段）")

    total = time.perf_counter() - t_start
    print(f"== 耗時：模擬 {sim_seconds:.2f}s／全程 {total:.2f}s（目標 < {TIME_BUDGET_SECONDS}s）==")
    return 0


if __name__ == "__main__":
    sys.exit(main())
