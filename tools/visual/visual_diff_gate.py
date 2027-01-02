#!/usr/bin/env python3
"""《白銀世紀》視覺回歸差異閘門（工具五，純 Pillow + NumPy）。

用途：
以分塊視窗化 SSIM（8×8 區塊均值／變異數／共變異數）與像素 MAE 比較基準圖與新圖：
  - --save-baseline：將指定快照目錄的 PNG 複製封存為基準目錄
  - --compare：比對基準目錄與新目錄同名 PNG；若低於 SSIM 閾值或高於 MAE 閾值，
    自動輸出 [Baseline | Current | Diff Heatmap] 三聯對照 PNG 至 --out-dir。

範例：
    python3 tools/visual/visual_diff_gate.py --save-baseline --src artifacts/ui_snapshots --baseline artifacts/visual_diff/baseline_0e18514
    python3 tools/visual/visual_diff_gate.py --compare --baseline artifacts/visual_diff/baseline_0e18514 --current artifacts/ui_snapshots --out-dir artifacts/visual_diff/report
"""

from __future__ import annotations

import argparse
import json
import shutil
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

SSIM_C1 = (0.01 * 255.0) ** 2
SSIM_C2 = (0.03 * 255.0) ** 2


def compute_windowed_ssim(a: np.ndarray, b: np.ndarray, block: int = 8) -> float:
    """純 NumPy 8×8 非重疊視窗 SSIM（灰階亮度通道）。"""
    la = 0.2126 * a[..., 0] + 0.7152 * a[..., 1] + 0.0722 * a[..., 2]
    lb = 0.2126 * b[..., 0] + 0.7152 * b[..., 1] + 0.0722 * b[..., 2]
    h = (la.shape[0] // block) * block
    w = (la.shape[1] // block) * block
    if h == 0 or w == 0:
        return 1.0
    la = la[:h, :w].reshape(h // block, block, w // block, block).transpose(0, 2, 1, 3).reshape(-1, block * block)
    lb = lb[:h, :w].reshape(h // block, block, w // block, block).transpose(0, 2, 1, 3).reshape(-1, block * block)

    mu_a = la.mean(axis=1)
    mu_b = lb.mean(axis=1)
    var_a = la.var(axis=1)
    var_b = lb.var(axis=1)
    cov_ab = ((la - mu_a[:, None]) * (lb - mu_b[:, None])).mean(axis=1)

    num = (2.0 * mu_a * mu_b + SSIM_C1) * (2.0 * cov_ab + SSIM_C2)
    den = (mu_a ** 2 + mu_b ** 2 + SSIM_C1) * (var_a + var_b + SSIM_C2)
    return float((num / np.maximum(den, 1e-8)).mean())


def make_diff_triptych(base_img: Image.Image, cur_img: Image.Image, out_path: Path, title: str) -> None:
    ba = np.array(base_img.convert("RGB"), dtype=np.float32)
    ca = np.array(cur_img.convert("RGB"), dtype=np.float32)
    diff = np.abs(ca - ba).mean(axis=2)
    amp = np.clip(diff * 4.0, 0.0, 255.0).astype(np.uint8)
    heat = np.stack([amp, np.clip(255 - amp, 0, 255).astype(np.uint8) // 2, np.zeros_like(amp)], axis=2)
    heat_img = Image.fromarray(heat, mode="RGB")

    # 縮放到 640 寬三聯並列方便人眼快審
    tw = 640
    th = int(round(base_img.height * (tw / base_img.width)))
    canvas = Image.new("RGB", (tw * 3 + 16, th + 36), (24, 20, 17))
    canvas.paste(base_img.resize((tw, th), Image.Resampling.BILINEAR), (0, 36))
    canvas.paste(cur_img.resize((tw, th), Image.Resampling.BILINEAR), (tw + 8, 36))
    canvas.paste(heat_img.resize((tw, th), Image.Resampling.BILINEAR), (tw * 2 + 16, 36))
    draw = ImageDraw.Draw(canvas)
    draw.text((8, 10), f"{title}   [Baseline | Current | Diff Heatmap x4]", fill=(246, 227, 186))
    out_path.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(out_path)


def main() -> int:
    parser = argparse.ArgumentParser(description="《白銀世紀》視覺回歸差異閘門（SSIM + MAE）")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--save-baseline", action="store_true", help="封存基準 PNG")
    mode.add_argument("--compare", action="store_true", help="比對基準與新圖")
    parser.add_argument("--src", type=Path, help="--save-baseline 來源目錄")
    parser.add_argument("--baseline", type=Path, required=True, help="基準圖目錄")
    parser.add_argument("--current", type=Path, help="--compare 新圖目錄")
    parser.add_argument("--out-dir", type=Path, default=Path("artifacts/visual_diff/report"))
    parser.add_argument("--ssim-threshold", type=float, default=0.98)
    parser.add_argument("--mae-threshold", type=float, default=2.0)
    args = parser.parse_args()

    if args.save_baseline:
        if not args.src:
            parser.error("--save-baseline 需要 --src")
        src = args.src.resolve()
        dst = args.baseline.resolve()
        dst.mkdir(parents=True, exist_ok=True)
        cnt = 0
        for p in sorted(src.glob("*.png")):
            shutil.copy2(p, dst / p.name)
            cnt += 1
        print(f"Baseline saved: {cnt} PNG(s) -> {dst}")
        return 0

    if not args.current:
        parser.error("--compare 需要 --current")
    base_dir = args.baseline.resolve()
    cur_dir = args.current.resolve()
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    results = []
    regressed = 0
    for bp in sorted(base_dir.glob("*.png")):
        cp = cur_dir / bp.name
        if not cp.is_file():
            results.append({"file": bp.name, "status": "MISSING_CURRENT"})
            regressed += 1
            continue
        bi = Image.open(bp).convert("RGB")
        ci = Image.open(cp).convert("RGB")
        if bi.size != ci.size:
            ci = ci.resize(bi.size, Image.Resampling.BILINEAR)
            size_mismatch = True
        else:
            size_mismatch = False
        ba = np.array(bi, dtype=np.float32)
        ca = np.array(ci, dtype=np.float32)
        mae = float(np.abs(ca - ba).mean())
        ssim = compute_windowed_ssim(ba, ca)
        ok = (not size_mismatch) and (ssim >= args.ssim_threshold) and (mae <= args.mae_threshold)
        entry = {
            "file": bp.name,
            "status": "OK" if ok else "DIFF",
            "ssim": round(ssim, 5),
            "mae": round(mae, 4),
            "size_mismatch": size_mismatch,
        }
        if not ok:
            regressed += 1
            tri_path = out_dir / f"diff_{bp.stem}.png"
            make_diff_triptych(bi, ci, tri_path, f"{bp.name} SSIM={ssim:.4f} MAE={mae:.2f}")
            entry["triptych_png"] = str(tri_path)
        results.append(entry)

    summary = {
        "compared_count": len(results),
        "regressed_count": regressed,
        "ssim_threshold": args.ssim_threshold,
        "mae_threshold": args.mae_threshold,
        "results": results,
    }
    (out_dir / "diff_summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"Visual diff complete: compared={len(results)} regressed={regressed} out={out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
