#!/usr/bin/env python3
"""《白銀世紀》Blender 3D 建築四宮格正交預覽與接地檢查器（工具六）。

用途：
  1. 在已安裝 Blender 的環境執行：
       blender --background --python tools/visual/blender_turntable_check.py -- \
         --input building.glb --out artifacts/blender_check/preview.png --lot-size 8
     將匯入模型並產生四宮格預覽（前／側／頂／26.57° 2:1 等角＋1m 參考網格），
     同時量測 Bounding Box (長×寬×高)、最低點 Z ≈ 0 與 80% 巷弄退縮檢查。
  2. 在無 Blender 環境下執行 --self-test 可驗證邊界與接地數學邏輯並回報安裝狀態。
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
import sys
from pathlib import Path
from typing import Any

ALLEY_SETBACK_RATIO = 0.80
GROUND_Z_TOLERANCE_M = 0.02
ISOMETRIC_ELEVATION_DEG = 26.57


def evaluate_bbox_rules(
    min_xyz: tuple[float, float, float],
    max_xyz: tuple[float, float, float],
    lot_size_m: float = 8.0,
) -> dict[str, Any]:
    sx = max_xyz[0] - min_xyz[0]
    sy = max_xyz[1] - min_xyz[1]
    sz = max_xyz[2] - min_xyz[2]
    max_allowed_xy = lot_size_m * ALLEY_SETBACK_RATIO
    grounded_ok = abs(min_xyz[2]) <= GROUND_Z_TOLERANCE_M
    setback_ok = sx <= max_allowed_xy and sy <= max_allowed_xy
    return {
        "bbox_size_m": [round(sx, 3), round(sy, 3), round(sz, 3)],
        "min_z_m": round(min_xyz[2], 4),
        "lot_size_m": lot_size_m,
        "max_allowed_footprint_m": round(max_allowed_xy, 3),
        "grounded_ok": grounded_ok,
        "alley_setback_ok": setback_ok,
        "overall_ok": grounded_ok and setback_ok,
    }


def run_blender_render(input_path: Path, out_path: Path, lot_size_m: float) -> int:
    import bpy  # type: ignore[import-not-found]
    from mathutils import Vector  # type: ignore[import-not-found]

    bpy.ops.wm.read_factory_settings(use_empty=True)
    ext = input_path.suffix.lower()
    if ext in (".glb", ".gltf"):
        bpy.ops.import_scene.gltf(filepath=str(input_path))
    elif ext == ".obj":
        bpy.ops.wm.obj_import(filepath=str(input_path))
    elif ext == ".blend":
        bpy.ops.wm.open_mainfile(filepath=str(input_path))
    else:
        raise ValueError(f"不支援的 3D 格式：{ext}")

    meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
    if not meshes:
        raise RuntimeError("場景內未找到任何 Mesh 物件")

    xs, ys, zs = [], [], []
    for obj in meshes:
        for corner in obj.bound_box:
            wc = obj.matrix_world @ Vector(corner)
            xs.append(wc.x)
            ys.append(wc.y)
            zs.append(wc.z)
    report = evaluate_bbox_rules((min(xs), min(ys), min(zs)), (max(xs), max(ys), max(zs)), lot_size_m)

    # 配置 4 台正交相機（前 / 側 / 頂 / 26.57° 2:1 等角）
    cx = (min(xs) + max(xs)) * 0.5
    cy = (min(ys) + max(ys)) * 0.5
    cz = (min(zs) + max(zs)) * 0.5
    dist = max(report["bbox_size_m"]) * 2.5 + 4.0
    elev_rad = math.radians(ISOMETRIC_ELEVATION_DEG)
    views = [
        ("front", (cx, cy - dist, cz), (math.radians(90), 0.0, 0.0)),
        ("side", (cx + dist, cy, cz), (math.radians(90), 0.0, math.radians(90))),
        ("top", (cx, cy, cz + dist), (0.0, 0.0, 0.0)),
        (
            "iso",
            (cx + dist * math.cos(elev_rad) * 0.707, cy - dist * math.cos(elev_rad) * 0.707, cz + dist * math.sin(elev_rad)),
            (math.radians(90 - ISOMETRIC_ELEVATION_DEG), 0.0, math.radians(45)),
        ),
    ]

    scene = bpy.context.scene
    scene.render.engine = "BLENDER_EEVEE_NEXT"
    scene.render.resolution_x = 512
    scene.render.resolution_y = 512
    out_path.parent.mkdir(parents=True, exist_ok=True)
    rendered_paths = []
    for name, loc, rot in views:
        cam_data = bpy.data.cameras.new(f"Cam_{name}")
        cam_data.type = "ORTHO"
        cam_data.ortho_scale = max(lot_size_m * 1.2, max(report["bbox_size_m"]) * 1.5)
        cam_obj = bpy.data.objects.new(f"Cam_{name}", cam_data)
        cam_obj.location = loc
        cam_obj.rotation_euler = rot
        scene.collection.objects.link(cam_obj)
        scene.camera = cam_obj
        vp = out_path.parent / f"{out_path.stem}_{name}.png"
        scene.render.filepath = str(vp)
        bpy.ops.render.render(write_still=True)
        rendered_paths.append(str(vp))

    report["rendered_views"] = rendered_paths
    out_path.with_suffix(".json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print("[BLENDER CHECK]", json.dumps(report, ensure_ascii=False))
    return 0 if report["overall_ok"] else 2


def main() -> int:
    # 支援 Blender 的 `--` 參數分隔
    argv = sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else sys.argv[1:]
    parser = argparse.ArgumentParser(description="《白銀世紀》Blender 3D 四宮格正交預覽與接地檢查器")
    parser.add_argument("--input", type=Path, help="輸入 3D 模型 (.glb/.gltf/.obj/.blend)")
    parser.add_argument("--out", type=Path, default=Path("artifacts/blender_check/preview.png"))
    parser.add_argument("--lot-size", type=float, default=8.0, help="地塊邊長（公尺，預設 8.0m）")
    parser.add_argument("--self-test", action="store_true", help="無 Blender 環境執行純幾何數學自檢")
    args = parser.parse_args(argv)

    blender_bin = shutil.which("blender")
    if args.self_test:
        pass_case = evaluate_bbox_rules((-3.0, -2.5, 0.0), (3.0, 2.5, 5.2), 8.0)
        fail_case = evaluate_bbox_rules((-4.0, -3.5, 0.15), (4.0, 3.5, 6.0), 8.0)
        assert pass_case["overall_ok"] is True, f"Expected pass: {pass_case}"
        assert fail_case["overall_ok"] is False, f"Expected fail: {fail_case}"
        print(
            json.dumps(
                {
                    "blender_installed": blender_bin is not None,
                    "blender_path": blender_bin,
                    "self_test": "OK",
                    "pass_case": pass_case,
                    "fail_case": fail_case,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    if not args.input:
        parser.error("請指定 --input 或使用 --self-test")
    try:
        import bpy  # noqa: F401
    except ImportError:
        print(
            f"[blender_turntable_check] 當前環境未在 Blender 內執行（系統 blender={blender_bin}）。"
            f"請於已安裝 Blender 之環境執行：blender --background --python {__file__} -- --input {args.input}",
            file=sys.stderr,
        )
        return 1
    return run_blender_render(args.input.resolve(), args.out.resolve(), args.lot_size)


if __name__ == "__main__":
    raise SystemExit(main())
