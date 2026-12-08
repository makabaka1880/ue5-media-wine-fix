# UE5 Video Playback on GameHub — Phase 3 Implementation

Implements the minimal change set identified in `COMPATIBILITY.md`: the MacGameFix in-process fix (GPL-3.0-or-later) carried into a game by a `version.dll` forwarder proxy, run under the stock GameHub runner in a scratch prefix, against an APFS clone of the game. Nothing under `~/GameHub` or the GameHub prefixes is modified.

Measured result: **H.264 frames decode and are delivered to the game** — 2,104 frames over 100 s in the first run, reproduced post-reboot (780 frames by 32 s; 13 cutscene stream start/end pairs), at 2560x1440 and 1920x1080, with the fix applied. The ablation is equally clear: with the 2D buffer shim switched off, playback still runs at full rate, so the shim is optional on this runner; the D3D-awareness masking, withheld D3D manager, and loader override are the load-bearing parts (see `TESTING.md`).

---

## 1. Design

| Decision | Value | Reason |
|---|---|---|
| Route | in-process hooks | no engine rebuild, no ABI dependency (COMPATIBILITY §3.1) |
| Carrier | `version.dll` proxy | static import of the exe → loads before delay-loaded MF; game ships no `libogg_64.dll` |
| Forwarders | PE export forwarders to `version_real.dll` | the proxy runs only `DllMain`; every real export is answered by the untouched original |
| Loader activation | per-app registry override `version=native` | Wine prefers its builtin for shipped DLLs; scoped to one exe, no system-wide replacement |
| Prefix | fresh scratch prefix made by the runner | GameHub's virtual container is never touched; writable, disposable |
| Game files | APFS clone (`cp -c`) | zero-copy, disposable, original untouched |
| Rendering | GPTK 3.0.3 D3DMetal via `WINEDLLPATH` | same graphics stack GameHub uses for this title |
| Toolchain | llvm-mingw (x86_64-w64-mingw32-clang) | the fix source compiles to a PE; runner is x86_64 |

The fix file is `_refs/MacGameFix/fixes/ue5-media-fix.c` at repo HEAD `8a90b0e` (2026-12-08). Its four levers are described in RESEARCH §5; the components it replaces are identified in COMPATIBILITY §4.

---

## 2. Prerequisites

- GameHub installed with runner `10000073` (`wine-11.0-g1c307d7765bf-dirty`, x86_64) and the GPTK 3.0.3 download.
- macOS with Rosetta (the runner is x86_64 Mach-O).
- Python 3 (stdlib only) for `pe.py`.
- `llvm-mingw` for the PE build. The prototype used `llvm-mingw-20261202-ucrt-macos-universal` unpacked at `work/toolchain/`.

---

## 3. Build

```sh
cd /Users/makabaka1880/Desktop/gamehub-layer
export MINGW_BIN="$PWD/work/toolchain/llvm-mingw-20261202-ucrt-macos-universal/bin"
_refs/MacGameFix/fixes/build-proxy.sh \
  "$PWD/work/build/version.dll" \
  "$PWD/_refs/MacGameFix/fixes/ue5-media-fix.c" \
  "$PWD/work/build/out"
```

(`work/build/version.dll` is a copy of the runner's builtin `version.dll`; the script reads its 16 exports and emits forwarders to `version_real.<symbol>`.)

Measured artifact: `work/build/out/version.dll`, 74,240 bytes, PE32+ x86-64 GUI,
16 forwarders, imports only `ole32`, `kernel32` and CRT api-sets. Exports resolve
through `version_real.dll`; `DllMain` installs the hooks.

The same build is available from the installer: `./install-gamehub-uefix.sh build`.

---

## 4. Scratch environment

```sh
ROOT=$PWD/work
R="$HOME/Library/Application Support/com.gamemac.www/wine-engine/containers/wine_installations/10000073"

# 1. fresh prefix with the runner itself (writes only under work/)
WINEPREFIX="$ROOT/prefix" WINEARCH=win64 WINE_NTDLL_SONAME="$R/lib/wine/x86_64-unix/ntdll.so" \
  "$R/bin/wine" wineboot -i

# 2. zero-copy game clone
cp -c -R "$HOME/GameHub/steamapps/common/PUKEY_GODDESS_SHOT_TRICK" "$ROOT/game/"
```

Notes that cost time if missed:

- A prefix copied from `base_containers/1` is **incomplete** (its `dosdevices/c:` points at the original base and its system32 shadows builtins); it fails with `import_dll comctl32` errors. Always create the scratch prefix with `wineboot` from the runner.
- The runner's `bin/wine` prints MoltenVK banner text even for `wine cmd`;
  that is expected, not an error.

## 5. Install into the clone

```sh
G="$ROOT/game/PUKEY_GODDESS_SHOT_TRICK/PUKEY_GODDESS_SHOT_TRICK/Binaries/Win64"
cp "$ROOT/build/out/version.dll" "$G/version.dll"
cp "$ROOT/build/version.dll"    "$G/version_real.dll"   # untouched Wine implementation

WINEPREFIX="$ROOT/prefix" WINEARCH=win64 "$R/bin/wine" reg add \
  'HKCU\Software\Wine\AppDefaults\PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe\DllOverrides' \
  /v version /t REG_SZ /d native /f
```

Or: `./install-gamehub-uefix.sh install <exe> --prefix work/prefix`.

When the prefix is a GameHub per-game container (`virtual_containers/<id>`)
rather than a wineboot-made prefix, plain `wine reg` fails with "no application
associated": at rest the container's `drive_c/windows/system32` holds only the
title's overrides (76 files) and not the builtins, which live in
`base_containers/1` and are overlaid at launch. Run the runner's
`lib/wine/x86_64-windows/reg.exe` by full path instead; that writes into the
container's own `user.reg`, which is the live HKCU when GameHub overlays it.
The installer does this, kills any stale wineserver for that container, and
re-verifies the key.

Why the override: Wine loaded its builtin `C:\windows\system32\version.dll` and
ignored the app-directory native file (measured in the first run: `version.dll …
builtin` and no fix log). With the per-app override the loader used the native
proxy from the exe directory; the untouched copy was loaded as `version_real.dll`
also from the exe directory. This keeps the change scoped to one executable; no
system32 replacement is needed (a system32 install was used in the first
successful run only to prove the fix, and is not part of the design).

Files added to the clone: `version.dll`, `version_real.dll`, `.gamehub-uefix.json`.
Nothing else.

## 6. Launch

Run the shipping exe directly (the launcher exe is not needed) with the runner
environment reconstructed from GameHub's launch log:

```sh
cd "$G"
env WINEPREFIX="$ROOT/prefix" WINEARCH=win64 \
  WINEDLLPATH="$GPTK/wine" \
  WINE_GPTK_LIBD3DSHARED_PATH="$GPTK/external/libd3dshared.dylib" \
  WINE_NTDLL_SONAME="$R/lib/wine/x86_64-unix/ntdll.so" \
  WINE_SONAME_LIBVULKAN="$R/lib/libMoltenVK.dylib" \
  WINE_SONAME_LIBEGL="$R/lib/libEGL.1.dylib" \
  GST_PLUGIN_PATH_1_0="$R/lib/gstreamer-1.0" \
  GST_PLUGIN_SYSTEM_PATH_1_0="$R/lib/gstreamer-1.0" \
  DYLD_FALLBACK_LIBRARY_PATH="$R/lib:$R/lib/wine/x86_64-unix" \
  ROSETTA_ADVERTISE_AVX=1 LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 \
  "$R/bin/wine" "Z:\\…\\PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe" \
  -windowed -resx=1280 -resy=720 -nosplash
```

`./install-gamehub-uefix.sh launch-env --prefix work/prefix` prints the same
variables. The GameHub monitor dylibs (`libwine_engine_monitor`, `libsandboxfs`)
are not required and were not used.

Observed without Steam: `SteamAPI_Init(): Failed to load module …steamclient64.dll`
is logged by `steam_api64.dll`; the game still starts, plays its startup movies
and keeps running. Interactive gameplay was not exercised (no input automation);
see TESTING for the exact coverage.

## 7. Verification

The fix writes `C:\ue5-media-fix.log` in the scratch prefix
(`work/prefix/drive_c/ue5-media-fix.log`). Expected markers, all measured:

```
GetProcAddress("MFStartup") -- hooked
MFStartup(version=0x20070, …) -> 0  << Media Foundation IS in play
MFTEnumEx flags=0x1 -> 0, 1 decoder(s) offered          (H264)
IMFActivate::ActivateObject -> 0                        (msmpeg2vdec's CMSH264DecoderMFT)
D3D awareness hidden: D3D_AWARE was 1 -> 0, D3D11_AWARE was 1 -> 0
offers type 0: 'NV12'                                   (not censored on GameHub)
SetOutputType -> 0
GetOutputStreamInfo: dwFlags=0x7, cbSize=… -- the CALLER allocates the frame
asked it for low latency -> 0
buffer asked for IMF2DBuffer / IMF2DBuffer2
gave Electra an IMF2DBuffer over its own buffer (…)
frame 1: 1 buffer(s), 5529600 bytes … << there are pixels in it
ProcessOutput: 2100 frames decoded so far
MFShutdown -- the run in numbers: … frames out 2104
```

The `console variable` block is also informative: this title's engine registers
`Electra.Win.H264UseOldOutputPath`, but the candidate object's `+0x50` does not
hold the `[0,0]` pair the fix expects (it reads as pointers), so the guard
leaves it alone — and playback still worked. On this build the cvar is **not
required**; the D3D-attribute zeroing and the withheld D3D manager carry the
fix. The 2D shim is used when present but, measured, not required (below).

## 8. Uninstall / rollback

```sh
./install-gamehub-uefix.sh uninstall <exe> --prefix work/prefix
```

removes the proxy, restores/removes `version_real.dll`, deletes the marker and
the per-app override. To discard everything at once: delete `work/prefix`,
`work/game`, `work/build`. No state exists outside `work/` (the log lives inside
the scratch prefix). GameHub itself is never modified, so "rollback" of GameHub
is a no-op.

## 9. Installer (Phase 4 prototype)

`install-gamehub-uefix.sh` implements the reusable flow:

- `diagnose [exe]` — prints runner id/version/arch, GPTK, GStreamer core
  version and plugin count, presence of `mfplat/mfreadwrite/msmpeg2vdec/
  winegstreamer/version`, and (given an exe) whether it imports `VERSION.dll`
  and whether a proxy is installed.
- `build` — locates llvm-mingw, uses the runner's own `version.dll` as the
  forwarder reference, builds into `work/build/out`.
- `install <exe> --prefix DIR` — verifies the import, renames any pre-existing
  carrier to `version_real.dll` (refuses ambiguous states), copies the proxy,
  absolutizes the prefix (Wine rejects relative `WINEPREFIX`), writes the
  per-app override into the **scratch** prefix, verifies it took, records a
  marker including whether `version_real.dll` is the original or a runner copy.
- `uninstall <exe> --prefix DIR` — reverses all of the above; restores the
  original carrier when the marker says the game shipped one, deletes the
  runner copy otherwise, and verifies the override is gone.
- `launch-env [--prefix DIR]` — emits the runner/GPTK/GStreamer environment.

It never writes outside the given exe directory and prefix, never replaces Wine
system DLLs, and does not require CrossOver or NotProton.

## 10. Limitations and follow-ups

- Tested content: startup cutscenes (multiple streams, both 16:9 and 1440p).
  Interactive gameplay video was not reached; the same MF path is used, so the
  mechanism is expected to hold, but this is unmeasured.
- The cvar lever is inert on this engine build (measured). The load-bearing
  parts are the D3D-attribute zeroing (plus withholding `SET_D3D_MANAGER`) and
  the per-app loader override that makes the proxy load at all. The 2D buffer
  shim is **not required** here: with `no2d` in `C:\mgvf-electra.txt` frames
  still decode at full rate across four independent trials (`TESTING.md`).
  Note the exact filename — `mgvf-electra.txt` — a one-letter typo makes
  ablations silently ineffective.
- The proxy is GPL-3.0-or-later (from MacGameFix). Local experimental use only;
  distribution would require GPL compliance and attribution.
- Per-title carrier: this installer assumes `VERSION.dll`. For titles that ship
  `libogg_64.dll` (MacGameFix's usual carrier) the same script can be adapted by
  pointing `build-proxy.sh` at that DLL; for titles with neither, use
  `tbb12.dll` if imported, with the caveat that it loads later.
