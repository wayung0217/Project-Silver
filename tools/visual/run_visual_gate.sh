#!/usr/bin/env bash
# 《白銀世紀》一鍵雙解析度視覺自檢閘門（串聯 run_snapshots.sh → ui_xray_overlay.py → aesthetic_linter.py）
# 用法範例：
#   tools/visual/run_visual_gate.sh --scenes=market_trade,warehouse --res=1280x720,1920x1080 --states=normal
#   tools/visual/run_visual_gate.sh --scenes=all --res=1280x720,1920x1080 --states=empty,normal,stress --enforce
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SCENES="all"
RES="1280x720,1920x1080"
STATES="empty,normal,stress"
OUT_ROOT="artifacts"
ENFORCE=0

for arg in "$@"; do
  case "${arg}" in
    --scenes=*) SCENES="${arg#--scenes=}" ;;
    --res=*) RES="${arg#--res=}" ;;
    --states=*) STATES="${arg#--states=}" ;;
    --out-root=*) OUT_ROOT="${arg#--out-root=}" ;;
    --enforce) ENFORCE=1 ;;
    -h|--help)
      sed -n '2,5p' "$0"
      exit 0
      ;;
    *)
      echo "[run_visual_gate] 未知參數: ${arg}" >&2
      exit 2
      ;;
  esac
done

SNAP_DIR="${OUT_ROOT}/ui_snapshots"
XRAY_DIR="${OUT_ROOT}/ui_xray"
LINT_DIR="${OUT_ROOT}/aesthetic_lint"

rm -rf "${SNAP_DIR}" "${XRAY_DIR}" "${LINT_DIR}"
mkdir -p "${SNAP_DIR}" "${XRAY_DIR}" "${LINT_DIR}"

echo "[1/3] 拍攝真渲染快照: scenes=${SCENES} res=${RES} states=${STATES}"
"${SCRIPT_DIR}/run_snapshots.sh" \
  --scenes="${SCENES}" \
  --res="${RES}" \
  --states="${STATES}" \
  --out-dir="${SNAP_DIR}"

echo "[2/3] 產生 UI X 光紅線疊圖"
python3 "${SCRIPT_DIR}/ui_xray_overlay.py" \
  --snapshots-dir "${SNAP_DIR}" \
  --out-dir "${XRAY_DIR}"

echo "[3/3] 執行量化審美 5 大閘門＋6 題計分卡"
python3 "${SCRIPT_DIR}/aesthetic_linter.py" \
  --snapshots-dir "${SNAP_DIR}" \
  --xray-summary "${XRAY_DIR}/xray_summary.json" \
  --out-dir "${LINT_DIR}"

echo "=== 雙解析度紅綠燈總覽 (${OUT_ROOT}) ==="
python3 - "${XRAY_DIR}/xray_summary.json" "${LINT_DIR}/lint_summary.json" "${ENFORCE}" << 'PY'
import json
import sys

xr = json.load(open(sys.argv[1], encoding="utf-8"))
al = json.load(open(sys.argv[2], encoding="utf-8"))
enforce = sys.argv[3] == "1"

xr_defects = (
    xr["total_breaches"]
    + xr["total_overlaps"]
    + xr["total_clips"]
    + xr["total_viewport_overflows"]
)
print(
    f"{'快照檔名':42s} {'留白率':>8s} {'最低對比':>8s} {'偏色%':>6s} "
    f"{'扁平(黑表頭)/Opt/KV':>18s} {'黑名單':>6s} {'X光':>4s} {'總判':>10s}"
)
print("-" * 112)
for r in al["results"]:
    sc = r["scorecard_6q"]
    yn = sum(1 for v in sc.values() if v == "YES")
    ws_mark = "" if r.get("whitespace_ok", True) else "!"
    fw = r["flat_web"]
    pal = r["palette"]
    ty = r["typography"]
    print(
        f"{r['snapshot']:42s} {r['whitespace_pct']:6.1f}%{ws_mark:1s} "
        f"{ty['min_contrast']:6.2f}:1 {pal['off_palette_pct']:5.2f}% "
        f"{fw['large_zero_grad_flat_blocks']:3d}({fw['flat_black_header_blocks']:2d})/{fw['option_button_count']:2d}/{fw['kv_list_gt3_count']:2d}     "
        f"{r['blacklist_hit_count']:6d} {'OK' if r['xray_geometry_ok'] else 'RED':>4s} "
        f"{r['overall']} ({yn}/6)"
    )
print("-" * 112)
print(
    f"合計: snapshots={al['snapshot_count']} pass={al['pass_count']} fail={al['fail_count']} "
    f"ws_warn={al.get('total_whitespace_warnings', 0)} "
    f"xray_defects={xr_defects} flat={al['total_flat_blocks']}(dark_hdr={al['total_dark_headers']}) "
    f"blacklist={al['total_blacklist_hits']} kv_gt3={al['total_kv_gt3']}"
)
if enforce and (xr_defects > 0 or al["fail_count"] > 0):
    print("[ENFORCE] 閘門未通過（存在幾何違規或審美 FAIL），以退出碼 1 攔截。")
    sys.exit(1)
PY
