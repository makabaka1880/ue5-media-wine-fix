# TESTING.md — measured behaviour of the UE5 media fix on GameHub

All runs use the **unmodified GameHub runner** (wine-11.0-g1c307d7765bf-dirty,
runner 10000073, x86_64 under Rosetta), a **fresh scratch prefix**, an
**APFS clone** of a shipping UE5 title, and the MacGameFix GPL fix compiled
unmodified into a `version.dll` carrier proxy. Nothing in GameHub's own
installation or the user's game prefix was touched.

Test title: a UE5 title whose startup plays H.264/MP4 movies through UE5
Electra → Media Foundation.
The title imports `MFPlat.dll` (delay) and `VERSION.dll` (static), which is
why `version.dll` is a valid carrier.

## Environment under test

| Item | Value |
| --- | --- |
| Host | macOS 25.1 (Apple silicon), post-reboot for runs 5–6 |
| GameHub runner | 10000073, wine-11.0-g1c307d7765bf-dirty, PE-only WoW64 |
| Wine arch | x86_64 (verified via runner manifest + `x86_64-windows` dir) |
| GPTK | 3.0.3 (`downloads/gptk-3.0-3`, D3DMetal, libd3dshared.dylib) |
| GStreamer | 1.26.1 (compat 2602), 19 plugins in `lib/gstreamer-1.0` |
| Prefix | `work/prefix`, created via runner `wineboot -i`, not GameHub's |
| Game copy | `work/game/…` APFS clone (`cp -c`), never GameHub's library |
| Carrier | `work/build/out/version.dll`, 16 export forwarders → `version_real.dll` |
| Override | per-app `HKCU\Software\Wine\AppDefaults\<exe>\DllOverrides` `version=native` |
| Launch | `work/run.sh` reproduces GameHub's env (`env -i`, GST paths, GPTK vars, MSYNC/ntdll soname) |

## How evidence is collected

The fix writes `C:\ue5-media-fix.log` inside the scratch prefix. It records:
`MFTEnumEx` counts, `ActivateObject` IIDs, transform-vtable addresses, the
low-latency answer, D3D-awareness attribute values before/after masking, every
offered output type and frame size, `ProcessInput` byte counts, `ProcessOutput`
results, per-buffer sizes, the `IMF2DBuffer`/`IMF2DBuffer2` queries, and a
`ProcessOutput: N frames decoded so far` heartbeat every 60 frames.

Causality is established by **log-backed ablations** (switch file
`C:\mgvf-electra.txt`), not by screenshots: the log proves frames with real
pixel payload were produced and consumed by the game.

## Runs

| # | What | Window | Result |
| --- | --- | --- | --- |
| 1 | Proxy in app dir, no override | 40 s | **Fail**: Wine loaded `system32\version.dll` builtin; fix never ran — proves the loader override is mandatory. |
| 2 | Override via `WINEDLLOVERRIDES=version=n` | 100 s | **Pass**: fix ran; 2,104 frames over ~100 s (≈21 fps average incl. load/stream switching); multiple cutscenes; frame 1 = 5,529,600 B ("there are pixels in it"). |
| 3 | Scoped per-app registry override only | 60 s | **Pass**: same behaviour as run 2 — the real-deployment override path works and is installable per title. |
| 4 | `no2d` ablation, pre-reboot | 45 s | **Inconclusive**: machine was mid-performance-problem; log truncated at 10.3 s by the reboot. Preserved as `work/logs/ablation-partial-reboot.log`. |
| 5 | `no2d` ablation, post-reboot (`run-010042`) | 60 s | **Pass without shim**: `switches … 2D buffer OFF`; buffer queries refused (`opt_2d` gate, ue5-media-fix.c:977); still 1,140 frames at a steady 60 fps (4 complete streams + a 5th starting). **The 2D shim is not load-bearing for this title.** |
| 6 | `no2d` repeat (`run-010205`) | 40 s | **Reproduced run 5**: 2D OFF, no shim line, 60-fps heartbeat (240 frames by 14.6 s). |
| 7–8 | Intended controls, actually still `no2d` | 40 s / 10 s | Switch-file edits hit the misspelled `mgfv-` name; the real `mgvf-electra.txt` kept `no2d`. Runs 5–8 are therefore four independent shim-off trials, all passing. |
| 9 | Control: `mgvf-electra.txt` absent (`run-*`) | 40 s | **ON path intact**: no switch line; `gave Electra an IMF2DBuffer over its own buffer (2560x1440, pitch 2560)`; frame 1 = 5,529,600 B at 5.18 s; 780 frames by 32.2 s; 13 stream start/end pairs. |

Run 9 vs runs 5–8: same frame pacing in both modes (steady 60 fps within a
stream, ~21–25 fps average across stream switches). The shim changes which
buffer type Electra receives, not whether or how fast frames decode on this
runner.

**Method note — the filename is `mgvf-electra.txt`.** Two rounds of switching
appeared to have no effect; the cause was a transposition: the fix reads
`mgvf` (MacGameVideoFix) while the tests were editing `mgfv`. Wine's view was
never stale — the real switch file simply still said `no2d`. Verifying the
filename (`grep CreateFileA ue5-media-fix.c` → `C:\\mgvf-electra.txt`) is
mandatory before any ablation. Absence of the file and content without
`nocvar`/`noissw`/`no2d` are equivalent (all on); a wineserver restart between
runs is still good hygiene.

### Run 5 detail (ablation, 2D off)

```
switches from C:\mgvf-electra.txt -- console variable on, IsSoftware on, 2D buffer OFF
ActivateObject {BF94C121-5B05-4E6F-8000BA598961414D} -> S_OK
low latency -> S_OK
D3D_AWARE was 1 -> 0, D3D11_AWARE was 1 -> 0
offers type 0: NV12 (no censorship on GameHub)
frame size 1920x1080, then 1920x1088 after STREAM_CHANGE
ProcessOutput heartbeat: 180, 240, … 1080 frames
NOTIFY_END_OF_STREAM / COMMAND_DRAIN / COMMAND_FLUSH; next stream at 51.9 s
ProcessOutput: 1140 frames decoded so far (at 52.1 s)
```
No `gave Electra an IMF2DBuffer` line appears — confirming the shim really was
off while playback continued.

### What each fault contributed (measured)

| Fault (from RESEARCH.md) | Observed on GameHub | Verdict |
| --- | --- | --- |
| CrossOver NV12 censorship | NV12 offered unconditioned | **Absent** on this runner |
| D3D_AWARE / D3D11_AWARE advertised | both `1`, masked to `0` by fix | **Present**, and the fix changes it |
| Flat buffer, no IMF2DBuffer | queried every frame; refusal tolerated | **Tolerated**; shim optional here |
| Decoder pre-roll hoarding | low-latency accepted `S_OK` | fix's `MF_LOW_LATENCY` matters for prompt output |
| `Electra.Win.H264UseOldOutputPath` cvar | name found at base+0x08B12160, but `+0x50` read is not the field (guard logged) | **Inert** on this engine build; playback works regardless |

## Installer round-trip (run 10)

Exercised on the scratch setup with `--prefix work/prefix` (relative):

| Step | Result |
| --- | --- |
| `diagnose <exe>` | runner 10000073, GPTK 3.0.3, GStreamer 2602 core + 19 plugins, all MF DLLs present, exe imports `VERSION.dll` statically and `MFPlat` by delay, proxy installed |
| `uninstall --prefix work/prefix` | proxy and `version_real.dll` removed, marker removed, override deleted **and verified gone** ("clean") |
| `install --prefix work/prefix` | proxy + `version_real.dll` (runner origin) restored, marker written with absolute prefix, override written **and verified native** |
| smoke launch of installer state | `MFStartup` hooked at 0.6 s, `gave Electra an IMF2DBuffer (2560x1440, pitch 2560)` at 4.3 s, frame 1 decoded — the installer-produced state is functionally identical to the manual setup |

Two installer bugs were found and fixed by this test:

1. **Manifest shape.** `wine_installations.json` stores runners as a *dict*
   keyed by id, not a list; `diagnose` crashed until the parser normalized
   `.values()`.
2. **Relative `WINEPREFIX`.** Wine rejects a non-absolute prefix
   (`invalid directory … in WINEPREFIX`), so `install --prefix work/prefix`
   silently failed to write the override. The installer now absolutizes the
   prefix and *verifies* the override afterwards instead of trusting `reg add`;
   the same verification guards `uninstall`.

## Coverage limits

- **Startup cutscenes only.** This title plays H.264 movies at boot; the test
  does not enter gameplay, so in-game video playback is unverified.
- **No Steam session.** The clone is launched directly with
  `-windowed -resx=1280 -resy=720 -nosplash`, bypassing Steam auth/DRM. Titles
  whose media path touches Steam DRM are out of scope.
- **One engine build, one title.** The cvar offset and decoder identity are
  title-specific; the cvar lever is known-inert here.
- **No frame-accuracy check.** The log proves byte payloads were produced and
  delivered; it does not verify colour correctness / no-green-screen visually.
  Screen capture was abandoned (macOS screen-recording permission blocks
  unattended runs).
- **Decoder is Wine's**, not CrossOver's: `msmpeg2vdec.dll`
  (CMSH264DecoderMFT {62CE7E72-…}) delegates to `winegstreamer.dll`; the
  patched transform vtables live in the winegstreamer base
  (0x6FFFFCA00000 region).

## Reproducing

```sh
# 1. fresh scratch prefix (never GameHub's)
R=~/Library/Application\ Support/com.gamemac.www/wine-engine/containers/wine_installations/10000073
WINEPREFIX=$PWD/work/prefix WINEARCH=win64 "$R/bin/wine" wineboot -i

# 2. build the carrier proxy (llvm-mingw)
./install-gamehub-uefix.sh build

# 3. install into the clone + per-app override
./install-gamehub-uefix.sh install \
  work/game/<title>/<title>/Binaries/Win64/<title>-Win64-Shipping.exe \
  --prefix work/prefix

# 4. run (WAIT=seconds; log at work/prefix/drive_c/ue5-media-fix.log)
WAIT=60 work/run.sh

# ablation: kill the prefix's wineserver, write "no2d" (or "nocvar",
# "noissw", or "all-on") to C:\mgvf-electra.txt in the prefix, delete the
# log, rerun. Do not rely on deleting the file alone — see the method note.

# 5. uninstall restores an original version.dll if one was present
./install-gamehub-uefix.sh uninstall <same exe> --prefix work/prefix
```
