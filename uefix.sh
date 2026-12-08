#!/usr/bin/env bash
# uefix.sh — install the MacGameFix UE5 media fix into a GameHub title.
#
#   ./uefix.sh list
#   ./uefix.sh build
#   ./uefix.sh diagnose --game "Title"          (or --exe PATH)
#   ./uefix.sh install  --game "Title" [-y] [--dry-run] [--prefix DIR]
#   ./uefix.sh uninstall --game "Title" [--prefix DIR]
#   ./uefix.sh log      --game "Title"
#
# The GameHub title, its shipping exe and its prefix are resolved from
# GameHub's own manifests (scripts/discover.py): a steam title maps through its
# appmanifest to steamapps/common/<installdir>, and the binding's virtual
# container is the prefix GameHub runs it in. Installing writes the version.dll
# proxy next to that exe and a per-app version=native override into that prefix.
# It never replaces Wine system DLLs; uninstall reverses it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ENGINE="$ROOT/install-gamehub-uefix.sh"
DISCOVER="$ROOT/scripts/discover.py"

die() { echo "error: $*" >&2; exit 1; }
say() { echo "[uefix] $*"; }

gamehub_running() {
  pgrep -f "GameHub.app/Contents/MacOS" >/dev/null 2>&1
}

ensure_sources() {
  "$ROOT/scripts/fetch-macgamefix.sh"
}

build_all() {
  ensure_sources
  local bin; bin="$("$ROOT/scripts/get-toolchain.sh")"
  if [ -n "$bin" ]; then
    "$ENGINE" build --mingw-bin "$bin"
  else
    "$ENGINE" build
  fi
}

ensure_built() {
  [ -f "$ROOT/work/build/out/version.dll" ] || { say "proxy not built yet; building"; build_all; }
}

resolve() { # parse --game/--exe/--prefix; sets GAME EXE PREFIX
  GAME=""; EXE=""; PREFIX=""; local want_game="" want_exe="" want_prefix=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --game) [ $# -ge 2 ] || die "--game needs a value"; want_game="$2"; shift 2 ;;
      --exe)  [ $# -ge 2 ] || die "--exe needs a value";  want_exe="$2";  shift 2 ;;
      --prefix) [ $# -ge 2 ] || die "--prefix needs a value"; want_prefix="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  if [ -n "$want_exe" ] && [ -n "$want_prefix" ]; then
    EXE="$want_exe"; PREFIX="$want_prefix"
    [ -f "$EXE" ] || die "no such exe: $EXE"
    [ -d "$PREFIX/drive_c" ] || die "not a Wine prefix (no drive_c): $PREFIX"
    return
  fi
  local out
  if [ -n "$want_exe" ]; then
    out="$(python3 "$DISCOVER" resolve --exe "$want_exe")"
  elif [ -n "$want_game" ]; then
    out="$(python3 "$DISCOVER" resolve --game "$want_game")"
  else
    out="$(python3 "$DISCOVER" resolve)"
  fi
  eval "$out"
  [ -n "${PREFIX:-}" ] || die "could not resolve a prefix for this title"
  [ -n "$want_prefix" ] && PREFIX="$want_prefix"
  [ -d "$PREFIX/drive_c" ] || die "resolved prefix has no drive_c: $PREFIX"
  [ -f "$EXE" ] || die "resolved exe does not exist: $EXE"
}

show_target() {
  say "game:   ${GAME:-unknown}"
  say "exe:    $EXE"
  say "prefix: $PREFIX"
}

cmd_list() {
  printf '%-32s %-7s %-9s %-9s %s\n' TITLE PLATFORM APP CONTAINER EXE
  python3 "$DISCOVER" list | while IFS=$'\t' read -r title platform app vc exe; do
    printf '%-32s %-7s %-9s %-9s %s\n' "$title" "$platform" "$app" "$vc" "$exe"
  done
}

cmd_build() { build_all; }

cmd_diagnose() {
  resolve "$@"
  show_target
  "$ENGINE" diagnose "$EXE"
}

cmd_install() {
  local assume_yes=0 dry=0
  for a in "$@"; do
    case "$a" in -y|--yes) assume_yes=1 ;; --dry-run) dry=1 ;; esac
  done
  resolve "$@"
  show_target
  if [ "$dry" -eq 1 ]; then
    say "dry run; would execute:"
    echo "  $ENGINE install $(printf '%q' "$EXE") --prefix $(printf '%q' "$PREFIX")"
    return
  fi
  if gamehub_running; then
    die "GameHub is running. Quit it first — its wineserver can overwrite the prefix registry on exit."
  fi
  if [ "$assume_yes" -eq 0 ]; then
    echo
    echo "This writes version.dll + version_real.dll next to the exe and a"
    echo "per-app 'version=native' DLL override into the GameHub container."
    printf "Continue? [y/N] "
    local ans=""; read -r ans || true
    case "$ans" in y|Y|yes|YES) ;; *) echo "aborted"; exit 1 ;; esac
  fi
  ensure_built
  "$ENGINE" install "$EXE" --prefix "$PREFIX"
  say "launch the game from GameHub as usual, then watch the log with:"
  if [ -n "${GAME:-}" ]; then
    echo "  $0 log --game $(printf '%q' "$GAME")"
  else
    echo "  $0 log --exe $(printf '%q' "$EXE")"
  fi
}

cmd_uninstall() {
  resolve "$@"
  show_target
  if gamehub_running; then
    die "GameHub is running. Quit it first."
  fi
  "$ENGINE" uninstall "$EXE" --prefix "$PREFIX"
}

cmd_log() {
  resolve "$@"
  local log="$PREFIX/drive_c/ue5-media-fix.log"
  if [ ! -f "$log" ]; then
    say "no fix log yet at $log"
    say "launch the game from GameHub, then run this again"
    exit 1
  fi
  exec tail -n 120 -f "$log"
}

usage() { sed -n '2,16p' "$0"; }

[ $# -ge 1 ] || { usage; exit 1; }
cmd="$1"; shift
case "$cmd" in
  list) cmd_list ;;
  build) cmd_build ;;
  diagnose) cmd_diagnose "$@" ;;
  install) cmd_install "$@" ;;
  uninstall) cmd_uninstall "$@" ;;
  log) cmd_log "$@" ;;
  -h|--help|help) usage ;;
  *) usage; exit 1 ;;
esac
