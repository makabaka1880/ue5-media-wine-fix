#!/bin/bash
# install-gamehub-uefix.sh — Phase 4 installer prototype.
#
# Carries the MacGameFix in-process UE5 media fix (GPL-3.0-or-later) into a
# GameHub-managed game, using only a per-title DLL proxy and a scratch prefix.
# It never replaces GameHub's Wine system DLLs, never copies CrossOver binaries,
# and never writes to the user's existing game prefix.
#
# Usage:
#   ./install-gamehub-uefix.sh diagnose
#   ./install-gamehub-uefix.sh build        [--mingw-bin DIR]
#   ./install-gamehub-uefix.sh install      <game-exe> [--prefix DIR]
#   ./install-gamehub-uefix.sh uninstall    <game-exe> [--prefix DIR]
#   ./install-gamehub-uefix.sh launch-env   [--prefix DIR]
#
# The game-exe is the shipping UE exe (…-Win64-Shipping.exe). The prefix must
# be a scratch prefix created with the GameHub runner (not GameHub's own).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
REF="$ROOT/_refs/MacGameFix/fixes"
WORK="$ROOT/work"
BUILD="$WORK/build/out"
DATA="$HOME/Library/Application Support/com.gamemac.www/wine-engine"
LOGNAME="ue5-media-fix.log"
MARKER=".gamehub-uefix.json"

die() { echo "error: $*" >&2; exit 1; }
say() { echo "[uefix] $*"; }

# --- GameHub discovery -------------------------------------------------------

runner_json() { echo "$DATA/container/wine_installations.json"; }

runner_field() { # $1 = python expression over `r` (the chosen runner)
  python3 - "$(runner_json)" "$1" <<'EOF'
import json,sys
d=json.load(open(sys.argv[1]))
runners=d if isinstance(d,list) else d.get("wine_installations") or d.get("runners") or []
if isinstance(runners,dict): runners=list(runners.values())
runners=[r for r in runners if isinstance(r,dict) and str(r.get("architecture","")).lower() in ("x86_64","win64","")]
runners.sort(key=lambda r: r.get("version_code",0), reverse=True)
r=runners[0]
print(eval(sys.argv[2]))
EOF
}

runner_id()   { runner_field "r['id']"; }
runner_path() { runner_field "r['install_path']"; }
runner_ver()  { runner_field "r.get('version','?')"; }

gptk_dir() { ls -d "$DATA/downloads/gptk-"* 2>/dev/null | sort -V | tail -1; }

check_runner() {
  [ -f "$(runner_json)" ] || die "GameHub runner manifest not found at $(runner_json)"
  local R; R="$(runner_path)"
  [ -x "$R/bin/wine" ] || die "runner wine not executable: $R/bin/wine"
  [ -d "$R/lib/wine/x86_64-windows" ] || die "runner lacks x86_64-windows (unexpected architecture)"
}

# --- PE helpers --------------------------------------------------------------

pe() { python3 "$REF/pe.py" "$@"; }

# GameHub's per-game containers are overlay prefixes: at rest their
# drive_c/windows/system32 holds only the title's overrides, not the builtins
# (817 files live in base_containers/1, 76 here). Plain `wine reg` therefore
# fails with "no application associated" -- the loader cannot resolve the
# builtin by name. Running the runner's reg.exe by full path works and writes
# into the container's own user.reg, which is the live HKCU when GameHub
# overlays the container at launch.
reg_run() { # $1 prefix, rest: reg.exe arguments; output on stdout
  local prefix="$1"; shift
  local R; R="$(runner_path)"
  WINEPREFIX="$prefix" WINEARCH=win64 "$R/bin/wine" \
    "$R/lib/wine/x86_64-windows/reg.exe" "$@" 2>&1
}

stop_wineserver() { # $1 prefix
  local R; R="$(runner_path)"
  WINEPREFIX="$1" "$R/bin/wineserver" -k >/dev/null 2>&1 || true
}

override_is_native() { # $1 prefix, $2 exe basename
  reg_run "$1" query "HKCU\\Software\\Wine\\AppDefaults\\$2\\DllOverrides" /v version \
    | grep -qiE "REG_SZ[[:space:]]+native"
}

imports_dll() { # $1 exe, $2 dll name (case-insensitive)
  pe imports "$1" --dlls 2>/dev/null | sed 's/ *$//' | grep -qi "^$2\$"
}

# --- Commands ----------------------------------------------------------------

cmd_diagnose() {
  check_runner
  local R; R="$(runner_path)"
  say "runner id          $(runner_id)"
  say "runner version     $(runner_ver)"
  say "runner path        $R"
  say "wine binary        $(file -b "$R/bin/wine")"
  say "GPTK               $(gptk_dir || echo MISSING)"
  say "GStreamer core     $(otool -L "$R/lib/wine/x86_64-unix/winegstreamer.so" 2>/dev/null | grep -m1 libgstreamer | sed -E 's/^[[:space:]]+//')"
  say "gst plugin count   $(ls "$R/lib/gstreamer-1.0" 2>/dev/null | wc -l | tr -d ' ')"
  for d in mfplat.dll mfreadwrite.dll msmpeg2vdec.dll winegstreamer.dll version.dll; do
    printf '[uefix] %-20s %s\n' "$d" "$([ -f "$R/lib/wine/x86_64-windows/$d" ] && echo present || echo MISSING)"
  done
  local exe="${1:-}"
  if [ -n "$exe" ]; then
    say "exe                $exe"
    say "  static VERSION   $(imports_dll "$exe" VERSION.dll && echo yes || echo no)"
    say "  delay MFPlat     $(grep -qi 'MFPlat' <<<"$(pe imports "$exe" --dlls 2>/dev/null)" && echo yes || echo no)"
    local dir; dir="$(dirname "$exe")"
    say "  proxy installed  $([ -f "$dir/version.dll" ] && echo yes || echo no)"
  fi
}

cmd_build() {
  local mingw="${MINGW_BIN:-}"
  while [ $# -gt 0 ]; do
    case "$1" in --mingw-bin) mingw="$2"; shift 2;; *) shift;; esac
  done
  [ -n "$mingw" ] || mingw="$(ls -d "$WORK/toolchain/llvm-mingw-"*/bin 2>/dev/null | head -1 || true)"
  [ -n "$mingw" ] && [ -x "$mingw/x86_64-w64-mingw32-clang" ] || die "no x86_64-w64-mingw32-clang (set --mingw-bin or MINGW_BIN)"
  check_runner
  local R; R="$(runner_path)"
  mkdir -p "$BUILD"
  say "reference carrier: runner version.dll ($(pe exports "$R/lib/wine/x86_64-windows/version.dll" | wc -l | tr -d ' ') exports)"
  MINGW_BIN="$mingw" "$REF/build-proxy.sh" \
      "$R/lib/wine/x86_64-windows/version.dll" \
      "$REF/ue5-media-fix.c" "$BUILD"
  say "built $BUILD/version.dll"
}

cmd_install() {
  local exe="${1:?usage: install <game-exe> [--prefix DIR]}"; shift || true
  local prefix=""
  while [ $# -gt 0 ]; do case "$1" in --prefix) prefix="$2"; shift 2;; *) shift;; esac; done
  [ -z "$prefix" ] || prefix="$(cd "$prefix" 2>/dev/null && pwd)" || die "prefix not found"
  [ -f "$exe" ] || die "no such exe: $exe"
  check_runner
  local R; R="$(runner_path)"
  [ -f "$BUILD/version.dll" ] || die "proxy not built; run: $0 build"
  imports_dll "$exe" VERSION.dll || die "$exe does not import VERSION.dll; choose another carrier (see README)"
  local dir; dir="$(dirname "$exe")"
  local carrier="$dir/version.dll" real="$dir/version_real.dll"

  local real_origin="runner"
  if [ -f "$carrier" ] && ! cmp -s "$carrier" "$BUILD/version.dll"; then
    [ -f "$real" ] && die "$real already exists and version.dll is not ours; refusing"
    say "existing version.dll kept as version_real.dll"
    mv "$carrier" "$real"
    real_origin="original"
  fi
  cmp -s "$carrier" "$BUILD/version.dll" 2>/dev/null || cp "$BUILD/version.dll" "$carrier"
  if [ ! -f "$real" ]; then
    cp "$R/lib/wine/x86_64-windows/version.dll" "$real"
    real_origin="runner"
  fi

  cat > "$dir/$MARKER" <<EOF
{"installed": "$(date -u +%Y-%m-%dT%H:%M:%SZ)", "carrier": "version.dll",
 "real": "version_real.dll", "real_origin": "$real_origin",
 "runner": "$(runner_ver)", "prefix": "$prefix"}
EOF

  if [ -n "$prefix" ]; then
    [ -d "$prefix" ] || die "prefix not found: $prefix"
    local win_exe; win_exe="$(basename "$exe")"
    local key="HKCU\\Software\\Wine\\AppDefaults\\$win_exe\\DllOverrides"
    local regout; regout="$(reg_run "$prefix" add "$key" /v version /t REG_SZ /d native /f)" || true
    if ! override_is_native "$prefix" "$win_exe"; then
      # A leftover wineserver flushes its in-memory registry over our write.
      stop_wineserver "$prefix"
      regout="$(reg_run "$prefix" add "$key" /v version /t REG_SZ /d native /f)" || true
      override_is_native "$prefix" "$win_exe" \
        || die "per-app override did not stick in $prefix (quit GameHub and retry). reg said: $(printf '%s' "$regout" | tail -1)"
    fi
    stop_wineserver "$prefix"
    say "per-app override version=native written for $win_exe"
  else
    say "no --prefix given: add this override yourself, scoped to the exe:"
    say "  WINEPREFIX=<scratch> $R/bin/wine reg add 'HKCU\\Software\\Wine\\AppDefaults\\$(basename "$exe")\\DllOverrides' /v version /t REG_SZ /d native /f"
  fi
  say "installed into $dir"
  say "log will be C:\\$LOGNAME inside the game's prefix (drive_c/$LOGNAME)"
}

cmd_uninstall() {
  local exe="${1:?usage: uninstall <game-exe> [--prefix DIR]}"; shift || true
  local prefix=""
  while [ $# -gt 0 ]; do case "$1" in --prefix) prefix="$2"; shift 2;; *) shift;; esac; done
  local dir; dir="$(dirname "$exe")"
  local origin=""
  if [ -f "$dir/$MARKER" ]; then
    origin="$(sed -n 's/.*"real_origin": "\([^"]*\)".*/\1/p' "$dir/$MARKER")"
  elif [ -f "$dir/version_real.dll" ]; then
    # No marker: only a copy of ours can be restored safely as runner-origin.
    origin="runner"
  fi
  rm -f "$dir/version.dll" "$dir/$MARKER"
  if [ -f "$dir/version_real.dll" ]; then
    if [ "$origin" = "original" ]; then
      mv "$dir/version_real.dll" "$dir/version.dll"
      say "restored original version.dll"
    else
      rm -f "$dir/version_real.dll"
    fi
  fi
  if [ -n "$prefix" ] && [ -d "$prefix" ]; then
    prefix="$(cd "$prefix" && pwd)"
    local win_exe; win_exe="$(basename "$exe")"
    reg_run "$prefix" delete \
      "HKCU\\Software\\Wine\\AppDefaults\\$win_exe\\DllOverrides" /v version /f >/dev/null
    if override_is_native "$prefix" "$win_exe"; then
      stop_wineserver "$prefix"
      reg_run "$prefix" delete \
        "HKCU\\Software\\Wine\\AppDefaults\\$win_exe\\DllOverrides" /v version /f >/dev/null
      if override_is_native "$prefix" "$win_exe"; then
        echo "error: override still present in $prefix (quit GameHub and retry)" >&2
        exit 1
      fi
    fi
    stop_wineserver "$prefix"
    say "override removed from $prefix"
  fi
  say "uninstalled from $dir (log left in place for inspection)"
}

cmd_launch_env() {
  local prefix="$WORK/prefix"
  while [ $# -gt 0 ]; do case "$1" in --prefix) prefix="$2"; shift 2;; *) shift;; esac; done
  check_runner
  local R; R="$(runner_path)"; local G; G="$(gptk_dir)"
  [ -n "$G" ] || die "GPTK download missing (needed to render)"
  cat <<EOF
export WINEPREFIX="$prefix"
export WINEARCH=win64
export WINEDLLPATH="$G/wine"
export WINE_GPTK_LIBD3DSHARED_PATH="$G/external/libd3dshared.dylib"
export WINE_NTDLL_SONAME="$R/lib/wine/x86_64-unix/ntdll.so"
export WINE_SONAME_LIBVULKAN="$R/lib/libMoltenVK.dylib"
export WINE_SONAME_LIBEGL="$R/lib/libEGL.1.dylib"
export GST_PLUGIN_PATH_1_0="$R/lib/gstreamer-1.0"
export GST_PLUGIN_SYSTEM_PATH_1_0="$R/lib/gstreamer-1.0"
export DYLD_FALLBACK_LIBRARY_PATH="$R/lib:$R/lib/wine/x86_64-unix"
export ROSETTA_ADVERTISE_AVX=1
export WINEDEBUG=\${WINEDEBUG:--all}
EOF
}

case "${1:-}" in
  diagnose) shift; cmd_diagnose "$@";;
  build)    shift; cmd_build "$@";;
  install)  shift; cmd_install "$@";;
  uninstall) shift; cmd_uninstall "$@";;
  launch-env) shift; cmd_launch_env "$@";;
  *) sed -n 2,25p "$0"; exit 1;;
esac
