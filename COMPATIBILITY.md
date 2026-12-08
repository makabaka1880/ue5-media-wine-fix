# UE5 Video Playback on GameHub — Phase 2 Compatibility Matrix

Companion to `RESEARCH.md` (evidence and measurements). This document answers one question per component: **can it be used on GameHub as-is, and if not, why not?**

Classification used throughout:

| Code | Meaning |
|---|---|
| **A** | Directly reusable as shipped (artifact or source drops in, no changes) |
| **B** | Reusable with configuration or a recompile against the same interfaces |
| **C** | Requires porting or rebuilding against source we do not have (or a full engine rebuild) |
| **D** | Incompatible or unsafe to copy (ABI, version, or foreign build) |
| **E** | Not needed for this title/route |

Evidence column abbreviates `RESEARCH.md` sections: §4 fault model, §5 fix mechanisms, §7 GameHub runtime, §8 inventory.

---

## 1. Executive decision

The **in-process route (A/B components) is compatible** and is the only route that satisfies the constraints:

- it uses only Media Foundation/COM interfaces that GameHub's runner exports;
- it changes nothing in GameHub's installation or prefix;
- it avoids copying any CrossOver binary and any Wine system DLL replacement;
- it is reversible by deleting one file pair from a game copy.

The **engine route (C/D components) is not viable here**: the prebuilt `winegstreamer` pair is ABI-bound to a different Wine fork and to GStreamer 1.24.5, and GameHub's fork source is not public, so neither copy nor rebuild is defensible under the stated constraints.

---

## 2. Compatibility matrix

| # | Component | Needed for | GameHub equivalent | Class | Evidence |
|---|---|---|---|---|---|
| 1 | `ue5-media-fix.c` (hooks: NV12 relabel, attr zeroing, cvar, low latency, buffer QI shim, DXGI refusal) | faults 1–4 | needs compile only; all APIs present (`mfplat` exports), no data addresses | **B** | §5, §7.4 |
| 2 | `build-proxy.sh` + `pe.py` (forwarder generation) | carrying the fix | none; scripts are portable Python/shell; need `x86_64-w64-mingw32-clang` | **B** | §5.2, §2 |
| 3 | Carrier proxy artifact (prebuilt `libogg_64.dll`) | carrier | game has no `libogg_64.dll`; forwarder table is game-specific | **D** | §7.5 |
| 4 | `install-runtime-fix.sh` MGVF-GAME logic | install/uninstall/markers | paths are CrossOver bottles; logic portable | **C** (logic), **B** (rewrite) | §3.1 |
| 5 | `engine-winegstreamer.dll` (patched, 2.33 MB) | faults 1–3 at engine level | fork built for wine-11.0-8726; our runner wine-11.0-g1c307d7 | **D** | §3.2, §7.1 |
| 6 | `engine-winegstreamer.so` (patched, 222 KB) | as above | links `ntdll.so`; internal PE↔Unix ABI; GStreamer 1.24.5 vs 1.26.1 | **D** | §3.2, §7.3 |
| 7 | Wine patch `0006` (drop D3D awareness) | fault 2 | in-process attr zeroing (#1) does the same | **C** (engine) / superseded by **B** | §4.3, §5.3 |
| 8 | Wine patch `0008` (always 2D samples) | fault 3 | in-process buffer QI shim (#1) does the same | **C** (engine) / superseded by **B** | §4.4 |
| 9 | Wine patch `mgvf-0001` (2D source samples) | fault 3 for media *sources* | not needed for an MP4 file source path if decoder-side shim works; unmeasured edge | **C** | §4.4 |
| 10 | Wine patches `0002`/`0003` (VP9/AV1) | VP9/AV1 titles | test title is H.264; GameHub lacks vpx plugin anyway | **E** (this title) / **C** otherwise | §7.3 |
| 11 | GStreamer plugin payload (matroska, vpx, ffmpeg-6 libs) | VP9/MKV/AVI titles | GameHub has 1.26.1 + FFmpeg 61; payload is 1.24.5 + FFmpeg 60 | **D** (drop-in) / **C** (rebuilt for 1.26) | §3.2, §7.3 |
| 12 | H.264 MP4 decode stack | the actual playback | `isomp4` + `libav` + `applemedia` + `videoparsersbad` already installed | **A** | §7.3 |
| 13 | VideoToolbox hardware decode | optional acceleration | `applemedia` plugin present; stays inside GStreamer | **A** | §7.3 |
| 14 | D3DMetal / GPTK 3.0.3 | game rendering | present; not used by software decode path | **A** | §7.1 |
| 15 | MSVC runtime (`msvcp140`, `vcruntime140*`) | exe and game DLLs | present in GameHub dependencies; also game `Redist` | **A** | §7.5, §8 |
| 16 | NotProton (dylibs, plugin system, Steam Play enablement) | none | GameHub launches games itself | **E** | §3.3 |
| 17 | Prefix DLL override (`version=native`, only if loader preference fails) | carrier load on some configs | base `user.reg` has no `version` override; scoped per-app change possible | **B** | §7.2 |

---

## 3. Detailed rationale

### 3.1 In-process fix (row 1) — B: source-compatible, needs only a compiler

Why it is compatible:

- It hooks by **name** (`kernel32!GetProcAddress` IAT) and by **COM vtable slot**, never by address. There is no CrossOver-specific offset.
- Every API it resolves is exported by GameHub's own modules: `MFStartup`, `MFCreate2DMediaBuffer`, `MFTEnumEx`, `MFCreateSourceReaderFrom*`, `MFCreateDXGIDeviceManager` (verified in `mfplat`/`mfreadwrite`, RESEARCH §7.4).
- Its only environment assumptions are Windows semantics: a delay-loaded `mfplat`, caller-allocated MFT output buffers, and an engine that registers a console variable by name. All three hold for a UE5 game on Wine.

What is *not* automatically true (`B` rather than `A`):

- It must be compiled as **x86_64-windows PE**. No mingw toolchain is installed on this machine; the build needs `llvm-mingw` (MacGameFix's build script expects `x86_64-w64-mingw32-clang`). This is a toolchain acquisition, not a port.
- Its assumptions about the decoder (attribute store present on the activated transform; `IMF2DBuffer` QI on the buffer class reachable from the first sample) are exactly what the Phase 3 log will verify. Both are standard MF MFT behavior and hold in Wine's implementation, but they are called out as unmeasured (§10 items 2, 4, 5).

### 3.2 Carrier artifacts (row 3) — D: game-specific export table

The proxy's whole job is to forward the original carrier's exports to `<carrier>_real.dll`. The prebuilt `libogg_64.dll` in MacGameFix forwards *some other game's* libogg export list, and this title does not ship libogg at all. Dropping it in would add an unused DLL at best and a missing-forwarder load failure at worst.

The **mechanism** is reusable (row 2), and for this title the correct carrier is `version.dll`:

- it is a **static** import of the shipping exe (RESEARCH §7.5), so the proxy loads at process start, before the delay-loaded `MFPlat/MFReadWrite/MF` modules resolve;
- the real implementation to forward to is the runner's builtin `version.dll` (PE32+ x86-64, 16 exports), copied beside the exe as `version_real.dll`;
- Wine's loader prefers a native DLL found in the application directory (the same mechanism that makes DXVK drop-ins work), so no override should be needed; this is §10 item 1 and is cheap to verify, with a per-app `version=native` override as fallback (row 17).

`tbb12.dll` is a weaker alternative: local original available, 102 exports, but loaded dynamically later than `version.dll`.

### 3.3 Engine payload (rows 5–6) — D: ABI-coupled, wrong fork, wrong GStreamer

The pair is a **matched PE/Unix pair** for Wine's internal unixlib protocol. Evidence:

| Property | MacGameVideoFix payload | GameHub runner | Consequence |
|---|---|---|---|
| Wine build | `wine-11.0-8726-g2e2f5fca349` | `wine-11.0-g1c307d7765bf-dirty` | different trees, private fork; mixed pair is undefined |
| PE ↔ Unix ABI | private unixlib structs/syscalls | likewise | `.so` calls `ntdll.so` internals; the wrapper and ntdll must come from the same build |
| GStreamer | 1.24.5 (`compat 2405`) | 1.26.1 (`compat 2602`) | version check passes (2602 ≥ 2405) but FFmpeg/major deps differ; plugin set differs |
| GLib | 2.78 (7801) | 2.84 (8401) | same minor-compat caveat |
| PE imports | mfplat/mf, media types | same build has 779 DLLs | not the blocker; the Unix side is |

The `.so`'s dynamic dependencies are *nominally* satisfiable (compat versions are forward-compatible), which is exactly the trap the user's constraint warns about: "compatible enough to link" is not "correct on this fork". Any mismatch in Wine's internal unixlib call table produces crashes in media init or, worse, silent corruption. Without the fork source there is no way to validate the pair, so it must not be copied.

### 3.4 Engine source patches (rows 7–10) — C: right fix, wrong route *here*

Paragraph-level compatibility:

- `0006` is conceptually identical to the fix's attribute zeroing + manager refusal; `0008` to the buffer QI shim; `mgvf-0001` to "give the media source 2D samples". The in-process fix proves the approach and requires no engine rebuild.
- To actually apply the patches you need GameHub's winegstreamer source at `1c307d7765bf`, which is not public (RESEARCH §9.6). Rebuilding upstream 11.0 + patches gives a *different* Wine than the rest of the runner (all 779 PEs, `ntdll.so`, msync, GPTK integration), so it is a full-runner project, not a minimal change — out of scope by the user's Phase 3 definition.
- `0002/0003` add VP9/AV1 decoder MFTs. The test title is H.264; GameHub also lacks `libgstvpx`, so even a patched engine would not decode VP9 without plugin work. Not needed now.

### 3.5 GStreamer plugins (rows 11–13) — D drop-in, C to rebuild

MacGameVideoFix stages GStreamer **1.24.5** plugins with their own FFmpeg 6 libraries (`libavcodec.60`). GameHub's `libgstlibav` is built against FFmpeg **libavcodec.61** and GStreamer 1.26.1. Mixing the payload's `lib64` with the runner's libs either fails to resolve (`libavcodec.60` absent) or double-loads glib/GStreamer copies (symbol conflicts, registry confusion). A correct staging would require plugins rebuilt against 1.26.1 and installed into a per-prefix plugin dir with a separate `GST_REGISTRY` (the shared `~/.cache` registry stores absolute paths and would otherwise go stale).

None of this is required for the H.264 MP4 test title: the needed plugins are present (**A**, rows 12–13).

### 3.6 VideoToolbox / D3DMetal (rows 13–14) — A, and orthogonal

- VideoToolbox decode runs inside GStreamer (`applemedia`/`vtdec_h264`); frames are copied to system memory before MF sees them. That is compatible with the software path and with `IMF2DBuffer`, and it is unaffected by the fix.
- D3DMetal is deliberately kept off the video path by the fix (`MFCreateDXGIDeviceManager` refusal). D3DMetal's inability to create NV12 D3D11 video textures is the reason the D3D path must be abandoned, not something to repair in Phase 3.

### 3.7 Runtime/installer logic (rows 4, 17) — C/B

The MacGameFix installer's semantics (rename carrier → install proxy → drop markers → support restore) are reusable, but every path, bottle id and engine pin is CrossOver-specific. The GameHub installer must instead:

- locate the runner via `wine_installations.json` (id/version/architecture);
- operate on a **copy** of the game (APFS clone) or a scratch library path, never on `~/GameHub` in place;
- write a scratch `WINEPREFIX` and set the GPTK/MSYNC env the runner expects;
- record exactly what it created and how to remove it.

---

## 4. Per-fault coverage on GameHub (as measured)

| Fault (RESEARCH §4) | GameHub state (measured) | In-process component that addresses it | Engine component it replaces | Evidence |
|---|---|---|---|---|
| 1. NV12 censored from output types | **not censored** — decoder offers NV12 | `GetOutputAvailableType` relabel (inert safety net) | none (CrossOver-only) | `offers type 0: 'NV12'`; no relabel line |
| 2. decoder advertises D3D awareness | **present**, masked on every activation | attr zeroing + `SET_D3D_MANAGER` withheld + DXGI refusal | `0006` | `D3D_AWARE was 1 -> 0`, `D3D11_AWARE was 1 -> 0` |
| 3. output buffer not `IMF2DBuffer`/`2` | queried, but **refusal tolerated** | buffer `QueryInterface` vtable shim + `IMF2DBuffer2` | `0008` + `mgvf-0001` | shim on: `gave Electra an IMF2DBuffer…`; `no2d`: 1,140 frames still decoded |
| 4. decoder pre-rolls, 1 frame out | **no hoarding** with low latency set | `MF_LOW_LATENCY=1` | none | `low latency -> 0x0`; steady 60 fps heartbeat |
| 5. consumer chooses D3D upload path | cvar exists but **+0x50 is not the field** | cvar `Electra.Win.H264UseOldOutputPath=1` by name | none (cvar is engine-level in all routes) | name at base+0x08B12160; guard refuses offsets; playback unaffected |

Ablation summary (TESTING.md runs 5–7): with the 2D shim off, playback still
runs at full rate; with everything on, the shim is used. The load-bearing
components on this runner are the D3D-awareness masking, the withheld D3D
manager, `MF_LOW_LATENCY`, and the loader override that makes the proxy load.

---

## 5. Risk register

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| Native `version.dll` not preferred by the loader | low | proxy never loads | verify with log file creation at process start; fallback per-app `version=native` override in the scratch prefix only |
| Electra picks `msmpeg2vdec`'s MFT rather than `wg_h264_decoder`, with different buffer class | medium | QI shim patches a different vtable than the logged path | fix logs activation IID and patches whatever transform `MFTEnumEx` returned; both are standard MFTs; verify frames advance |
| Fixed 1920x1088 geometry vs Electra's allocation | medium | shim reports undersized buffer (logged) and Electra may reject frames | log already computes `GetMaxLength` vs needed bytes; if it triggers, build the shim over Electra's actual buffer size from the media type instead of the negotiated size |
| cvar name absent in this engine build | low | D3D upload path retained | log "console variable not registered yet"; if absent, attr zeroing + DXGI refusal remain |
| Fresh scratch prefix incompatibility (MSYNC, GPTK env, missing monitor dylib) | medium | game does not start | replicate manifest env (`WINEDLLPATH`, `WINE_GPTK_LIBD3DSHARED_PATH`, `WINEMSYNC`, `WINEDLLOVERRIDES`), run via runner `bin/wine`; do not inject GameHub dylibs unless needed |
| Game copy/prefix writes touch the user's library | low if disciplined | data loss risk | APFS clone (`cp -c`) into `work/`; no writes under `~/GameHub`; GameHub must not be running |
| GStreamer registry cache stale after any plugin experiments | medium | confusing false negatives | set a private `GST_REGISTRY` for the scratch environment |
| GPL-3.0 of the fix source | certain | license obligations if distributed | prototype is local/experimental; distribution would require GPL compliance (documented, not resolved here) |

---

## 6. What will not be done (constraints, restated as decisions)

- No replacement of GameHub's Wine system DLLs (`winegstreamer.dll/.so`, `mfplat.dll`, `ntdll.so`).
- No copying of CrossOver binaries or the MacGameVideoFix engine payload into the GameHub runner.
- No modification of `~/GameHub`, the base container, or the user's virtual containers during research; Phase 3 works exclusively on a scratch prefix and a cloned game directory.
- No engine rebuild in the minimal change set; the engine route stays documented as infeasible without the private fork source.
- No AppInit_DLLs-style prefix-wide injection: Wine does not implement `AppInit_DLLs` (checked in kernel32/ntdll sources), and per-game proxying is the upstream-compatible pattern.

---

## 7. Feasibility summary for Phase 3

| Question | Answer |
|---|---|
| Can the fix be carried into this game without touching GameHub? | Yes — a `version.dll` proxy beside a cloned exe |
| Does the fix need any CrossOver-specific code? | No — by-name hooks, no addresses, MF APIs present |
| Does the fix need engine patches? | No for faults 2/3 (in-process equivalents); cvar handles the consumer-side choice |
| Is a toolchain required? | Yes — `llvm-mingw` for an x86_64-windows PE |
| Is the proprietary engine payload required? | No |
| Is NotProton required? | No |
| Is the existing game prefix used? | No — scratch prefix + cloned game only |
| Rollback | delete the cloned game copy / scratch prefix; no state outside `work/` |
