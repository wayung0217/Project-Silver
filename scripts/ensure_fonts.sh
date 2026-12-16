#!/usr/bin/env bash
# 下載並快取 SIL OFL 1.1 開源繁中刻本／明體字型（Noto Serif CJK TC）至 godot/assets/fonts/。
# 注意：*.otf 已納入 .gitignore，嚴禁將大型字型二進位提交進 Git；下載失敗時亦不致命，
# ThemeBuilder 會自動優雅回退至系統內建繁中明體（PMingLiU / MingLiU）或 CJK 字型。
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FONTS_DIR="${REPO_ROOT}/godot/assets/fonts"
mkdir -p "${FONTS_DIR}"

BASE_URL="https://github.com/notofonts/noto-cjk/raw/main/Serif/OTF/TraditionalChinese"
CONNECT_TIMEOUT_SECONDS=12
MAX_TIME_SECONDS=45

download_one() {
  local fname="$1"
  local target="${FONTS_DIR}/${fname}"
  if [ -s "${target}" ]; then
    echo "[OK] 字型已快取：${target}"
    return 0
  fi
  local tmp="${target}.tmp"
  echo "[INFO] 嘗試下載開源字型 ${fname}（SIL OFL 1.1）..."
  if curl --connect-timeout "${CONNECT_TIMEOUT_SECONDS}" --max-time "${MAX_TIME_SECONDS}" --retry 1 -fsSL -o "${tmp}" "${BASE_URL}/${fname}" 2>/dev/null && [ -s "${tmp}" ]; then
    mv -f "${tmp}" "${target}"
    echo "[OK] 下載完成：${target}"
  else
    rm -f "${tmp}"
    echo "[WARN] 無法取得 ${fname}（可能為離線環境），遊戲將由 ThemeBuilder 自動回退至系統繁中明體／CJK 字型。"
  fi
}

download_one "NotoSerifCJKtc-Regular.otf"
download_one "NotoSerifCJKtc-Bold.otf"
exit 0
