#!/usr/bin/env bash
# 確保鎖定版 Godot（4.8-stable，Standard 非 .NET，Linux x86_64）已快取於倉庫外，並輸出執行檔絕對路徑。
# 用法：GODOT="$(scripts/ensure_godot.sh)" && "$GODOT" --headless --path godot --script res://tests/golden_runner.gd
# 版號須與 .github/workflows/godot-ci.yml 的 GODOT_VERSION 一致。執行檔絕不進入 Git。
set -euo pipefail

VERSION="4.8-stable"
BIN="Godot_v4.8-stable_linux.x86_64"
ZIP="${BIN}.zip"
BASE_URL="https://github.com/godotengine/godot-builds/releases/download/${VERSION}"
VERSION_PREFIX="4.8.stable"
CONNECT_TIMEOUT_SECONDS=10

dir="${HOME}/.cache/godot-${VERSION}"
if ! mkdir -p "$dir" 2>/dev/null; then
  dir="/tmp/godot-${VERSION}"
  mkdir -p "$dir"
fi

if [ -x "${dir}/${BIN}" ]; then
  echo "${dir}/${BIN}"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
echo "下載 Godot ${VERSION} ..." >&2
curl --connect-timeout "$CONNECT_TIMEOUT_SECONDS" --retry 2 -fsSL -o "${tmp}/${ZIP}" "${BASE_URL}/${ZIP}"

# 嘗試以官方 SHA512 校驗；校驗檔連線受阻時退回版本字串驗證。
if curl --connect-timeout "$CONNECT_TIMEOUT_SECONDS" -fsSL -o "${tmp}/SHA512-SUMS.txt" "${BASE_URL}/SHA512-SUMS.txt" 2>/dev/null; then
  expected="$(grep " ${ZIP}\$" "${tmp}/SHA512-SUMS.txt" | awk '{print $1}' | head -n1 || true)"
  if [ -n "$expected" ]; then
    actual="$(sha512sum "${tmp}/${ZIP}" | awk '{print $1}')"
    if [ "$expected" != "$actual" ]; then
      echo "SHA512 校驗失敗" >&2
      exit 1
    fi
    echo "SHA512 校驗通過" >&2
  else
    echo "校驗檔內找不到 ${ZIP}，僅以版本字串驗證" >&2
  fi
else
  echo "無法取得官方校驗檔，僅以版本字串驗證" >&2
fi

unzip -oq "${tmp}/${ZIP}" -d "$dir"
chmod +x "${dir}/${BIN}"
actual_version="$("${dir}/${BIN}" --headless --version | head -n1)"
case "$actual_version" in
  "${VERSION_PREFIX}"*) ;;
  *) echo "版本不符：${actual_version}" >&2; rm -f "${dir}/${BIN}"; exit 1 ;;
esac
echo "${dir}/${BIN}"
