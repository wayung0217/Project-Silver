#!/usr/bin/env bash
# 《白銀世紀》無頭 OpenGL3 截圖薄封裝啟動器（搭配 tools/visual/ui_snapshot_runner.gd）
# 用法範例：
#   tools/visual/run_snapshots.sh --res=1920x1080 --states=normal --scenes=all --out-dir=artifacts/ui_snapshots
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

if [[ -n "${GODOT_BIN:-}" && -x "${GODOT_BIN}" ]]; then
  BIN="${GODOT_BIN}"
elif [[ -x "${HOME}/godot-bin/Godot_v4.8-stable_linux.x86_64" ]]; then
  BIN="${HOME}/godot-bin/Godot_v4.8-stable_linux.x86_64"
elif command -v godot >/dev/null 2>&1; then
  BIN="$(command -v godot)"
elif command -v godot4 >/dev/null 2>&1; then
  BIN="$(command -v godot4)"
else
  echo "[run_snapshots] 找不到 Godot 4.8 執行檔（可透過 GODOT_BIN 指定）" >&2
  exit 1
fi

# 依參數中最大解析度自動決定虛擬螢幕尺寸（至少 2880x1620，並預留視窗外框餘量，避免 2K 截圖遭 X11 壓縮裁切）
MAX_W=2880
MAX_H=1620
for arg in "$@"; do
  if [[ "${arg}" == --res=* ]]; then
    RES_VAL="${arg#--res=}"
    IFS=',' read -ra ITEMS <<< "${RES_VAL}"
    for it in "${ITEMS[@]}"; do
      if [[ "${it}" =~ ^([0-9]+)[xX]([0-9]+)$ ]]; then
        W="${BASH_REMATCH[1]}"
        H="${BASH_REMATCH[2]}"
        NEED_W=$(( W + 320 ))
        NEED_H=$(( H + 180 ))
        (( NEED_W > MAX_W )) && MAX_W="${NEED_W}"
        (( NEED_H > MAX_H )) && MAX_H="${NEED_H}"
      fi
    done
  fi
done

# 若系統無硬體 DRI，使用軟體 Mesa OpenGL 渲染以確保在 headless 容器下穩定出圖
export LIBGL_ALWAYS_SOFTWARE="${LIBGL_ALWAYS_SOFTWARE:-1}"

xvfb-run -a -s "-screen 0 ${MAX_W}x${MAX_H}x24 -ac +extension GLX +render -noreset" \
  "${BIN}" \
  --rendering-driver opengl3 \
  --windowed \
  --resolution 1920x1080 \
  --path "${REPO_ROOT}/godot" \
  --script "${SCRIPT_DIR}/ui_snapshot_runner.gd" \
  -- "$@"
