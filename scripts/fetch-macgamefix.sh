#!/usr/bin/env bash
# Fetch the three MacGameFix files this project builds from, at a pinned commit.
#
# MacGameFix is GPL-3.0-or-later; the files land in _refs/ (git-ignored) so the
# repository itself stays free of third-party code. Re-run is a no-op when the
# checksums already match.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PIN="8a90b0ef5e948f052f007e965fadaaf69e415dc0"
BASE="https://raw.githubusercontent.com/MathiasKowoll/MacGameFix/$PIN/fixes"
DEST="$ROOT/_refs/MacGameFix/fixes"

expected_md5() {
  case "$1" in
    ue5-media-fix.c) echo 6f11a87316ba084e7b4f63bcb8ebf66c ;;
    build-proxy.sh)  echo 6f595aa1ae5ce07c49127fdc8a4a9c51 ;;
    pe.py)           echo 5db54d3c22308eca1c4a31e006c74abc ;;
    *) return 1 ;;
  esac
}

md5_of() {
  if command -v md5 >/dev/null 2>&1; then md5 -q "$1"; else md5sum "$1" | cut -d' ' -f1; fi
}

mkdir -p "$DEST"

for f in ue5-media-fix.c build-proxy.sh pe.py; do
  want="$(expected_md5 "$f")"
  if [ -f "$DEST/$f" ] && [ "$(md5_of "$DEST/$f")" = "$want" ]; then
    echo "[sources] $f present"
    continue
  fi
  echo "[sources] fetching $f"
  tmp="$DEST/$f.tmp"
  curl -fsSL --retry 3 -o "$tmp" "$BASE/$f" \
    || { rm -f "$tmp"; echo "error: could not download $BASE/$f" >&2; exit 1; }
  got="$(md5_of "$tmp")"
  if [ "$got" != "$want" ]; then
    rm -f "$tmp"
    echo "error: checksum mismatch for $f (want $want, got $got)" >&2
    exit 1
  fi
  mv "$tmp" "$DEST/$f"
done

chmod +x "$DEST/build-proxy.sh"
echo "[sources] MacGameFix $PIN staged in _refs/MacGameFix"
