#!/usr/bin/env bash
# Find a MinGW-w64 compiler, downloading llvm-mingw if none is installed.
#
# Prints the bin directory to add to the build (MINGW_BIN) or nothing when a
# suitable compiler is already on PATH. The download is pinned to a release
# known to build this proxy; override with LLVM_MINGW_TAG.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG="${LLVM_MINGW_TAG:-20261202}"
DIR="$ROOT/work/toolchain"

for c in x86_64-w64-mingw32-clang x86_64-w64-mingw32-gcc; do
  if command -v "$c" >/dev/null 2>&1; then
    echo "[toolchain] using $c on PATH"
    exit 0
  fi
done

found="$(ls -d "$DIR"/llvm-mingw-*/bin 2>/dev/null | head -1 || true)"
if [ -n "$found" ] && [ -x "$found/x86_64-w64-mingw32-clang" ]; then
  echo "$found"
  exit 0
fi

case "$(uname -m)" in
  arm64) asset="llvm-mingw-$TAG-ucrt-macos-universal.tar.xz" ;;
  x86_64) asset="llvm-mingw-$TAG-ucrt-macos-universal.tar.xz" ;;
  *) echo "error: unsupported host architecture $(uname -m)" >&2; exit 1 ;;
esac

url="https://github.com/mstorsjo/llvm-mingw/releases/download/$TAG/$asset"
mkdir -p "$DIR"
echo "[toolchain] downloading llvm-mingw $TAG (~250 MB)" >&2
curl -fL --retry 3 --progress-bar -o "$DIR/$asset" "$url" \
  || { rm -f "$DIR/$asset"; echo "error: download failed: $url" >&2; exit 1; }
tar -xJf "$DIR/$asset" -C "$DIR"
rm -f "$DIR/$asset"

found="$(ls -d "$DIR"/llvm-mingw-*/bin 2>/dev/null | head -1 || true)"
[ -n "$found" ] && [ -x "$found/x86_64-w64-mingw32-clang" ] \
  || { echo "error: llvm-mingw extracted without the expected compiler" >&2; exit 1; }
echo "$found"
