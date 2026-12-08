# UE5 Video Playback on GameHub — Phase 1 Reconnaissance

Status: Phase 1 complete (read-only). Phase 2 in `COMPATIBILITY.md`.
Date: 2026-12-09. Nothing under `~/GameHub`, `~/Library/Application Support/com.gamemac.www`, or `_refs` was modified. The only writes are this document and `COMPATIBILITY.md`.

Every claim below was measured on this machine. Where a claim is a reading of upstream or third-party source, the exact location is given. Where something is inferred rather than measured, it is marked **inferred** or **unmeasured**.

---

## 1. Executive summary

1. The MacGameFix UE5 video fix is an **in-process Windows fix**: one PE DLL, carried by a proxy in front of a DLL the game already imports, that hooks Media Foundation (MF) object vtables and an engine console variable. It contains **no addresses, no CrossOver dependency, and no engine binaries**. Its source is directly reusable on GameHub.
2. The MacGameVideoFix "engine" route — a patched `winegstreamer.dll`/`.so` pair — is **not reusable**: it is ABI-coupled to CrossOver's private Wine tree `wine-11.0-8726-g2e2f5fca349` and to GStreamer 1.24.5. GameHub runs its own private fork `wine-11.0-g1c307d7765bf-dirty` with GStreamer 1.26.1. Its source commit is not public. Copying the pair would violate both the ABI rule and the user's explicit constraint.
3. GameHub already ships everything the fix needs to *call*: `mfplat`, `mfreadwrite`, `mf`, `mfmp4srcsnk`, `msmpeg2vdec`, `winegstreamer`, a full GStreamer 1.26.1 stack with `isomp4` (MP4 demux), `libav` (software H.264/H.265), `applemedia` (VideoToolbox hardware decode), `videoparsersbad` (H.264 parse), `videoconvertscale`, and the plugin path is already set in the runner manifest.
4. GameHub is **x86_64 Wine under Rosetta**, not ARM64: the runner's `bin/wine` is Mach-O x86_64, PEs under `x86_64-windows`, no `i386-unix` (new-WoW64, PE-only 32-bit). A proxy DLL must be built as **x86_64-windows PE**.
5. The exact fault GameHub will exhibit is fault #2 and #3 from the MacGameFix header: the decoder advertises `MF_SA_D3D_AWARE`/`MF_SA_D3D11_AWARE` (GUIDs present in all three GameHub media DLLs, and set upstream at `video_decoder.c:1654`), so Electra builds a D3D11 device, answers `IsSoftware() == false`, and takes a path that requires `IMFDXGIBuffer`. On failure it never reaches the `IMF2DBuffer` check, and it would fail that too. The fix addresses both in-process.
6. The NV12 censorship (fault #1) is a **CrossOver patch** ("Skipping NV12 output format" on Darwin). Upstream Wine and, as far as static inspection shows, GameHub's fork do not censor NV12. The fix's NV12 relabel hook is therefore harmless-but-probably-inert here; it is kept as a safety net. This is the cheapest fix component and the first thing logs will confirm.
7. Resolved during recon: the `provide_samples` code path in `ue5-media-fix.c` (sample/buffer replacement) is **dormant** (`static BOOL provide_samples = FALSE;`, never assigned). The *active* 2D mechanism is a **vtable patch on the media buffer's `QueryInterface`** that hands out an `IMF2DBuffer`/`IMF2DBuffer2` wrapper over Electra's own system-memory buffer and declines `IMFDXGIBuffer`. This means engine patch `0008` is **not required** on the in-process route.
8. Recommended minimal route (Phase 3): a **`version.dll` forwarder proxy** next to the test game's exe, carrying the in-process fix, in a scratch prefix and an APFS-cloned copy of the game. `version.dll` is a static import of the test exe (earliest possible load); the game does not ship `libogg_64.dll`, MacGameFix's usual carrier.

---

## 2. Method and tooling

Read-only inspection of:

- `/Applications/GameHub.app` (bundle metadata, embedded dylibs)
- `~/Library/Application Support/com.gamemac.www/wine-engine/` (runner manifest, runner tree, base and virtual containers, GPTK download, logs)
- `~/GameHub/steamapps/common/PUKEY_GODDESS_SHOT_TRICK/` (test title)
- `_refs/{MacGameFix,MacGameVideoFix,NotProton}` (cloned reference repos)

Tools used: `pe.py` from MacGameFix (pure-stdlib PE export/import reader), `strings`, `otool`, `file`, `grep` over `.reg` files and JSON manifests, and source reading. No game process was launched; no Wine prefix was created or written. `wine --version` was invoked against the runner's `bin/wine` (read-only execution of a version query).

Environment caveats affecting Phase 3:

- No mingw toolchain installed (`winegcc` present in the runner fails with `windows.h: No such file`), no `llvm-mingw` at `~/.local/cxge/toolchains/llvm-mingw`. Building the proxy requires fetching llvm-mingw (or using the runner's `winegcc` with upstream Wine headers, which is not a supported path).
- `/usr/bin/clang` exists but cannot target `x86_64-windows` without a mingw sysroot.
- `ffmpeg 9.0.1` at `/opt/homebrew/bin/ffmpeg` (host arm64; usable only for inspecting the game's media, not for building the fix).

---

## 3. The reference stacks

### 3.1 MacGameFix — in-process Windows fix

Repository `_refs/MacGameFix`, GPL-3.0-or-later. The UE5 media fix is `fixes/ue5-media-fix.c` (2,565 lines, MD5 `6f11a87316ba084e7b4f63bcb8ebf66c`, repo HEAD `8a90b0e` 2026-12-08). Note: `MacGameVideoFix/runtime/ue5-media-fix.c` is an **older snapshot** of the same file (MD5 `b4e88e76107bdd8d51d783282cfe221f`; 106-line diff; the older copy lacks the console-variable code). MacGameFix `fixes/` is authoritative.

The fix is compiled into a PE proxy DLL and shipped by replacing a DLL the game loads, with the original renamed to `<name>_real.dll`; all exports of the proxy are PE **export forwarders** to `<name>_real.<symbol>`, so only `DllMain` runs fix code. `fixes/build-proxy.sh` generates the forwarder `.def` from the game's own carrier DLL using `fixes/pe.py exports`, then compiles `ue5-media-fix.c` with `x86_64-w64-mingw32-clang`. MacGameFix's UE5 entries in `fixes/install-runtime-fix.sh` use `libogg_64.dll` in `Engine/Binaries/ThirdParty/Ogg/Win64/...` as the carrier ("every Unreal title ships it", loads before cutscenes, no D3D involvement).

The fix declares its three faults in the header (lines 5–40):

1. CrossOver's winegstreamer removes NV12 from `GetOutputAvailableType` ("censors"), so Electra's H.264 decoder — which accepts NV12 only — tears down (`Skipping NV12 output format`, CW 26265).
2. The decoder advertises `MF_SA_D3D_AWARE`/`MF_SA_D3D11_AWARE`, so Electra builds a D3D11 device, answers `IsSoftware() == false`, and takes the path requiring `IMFDXGIBuffer` on every output buffer — impossible under D3DMetal.
3. Caller-allocated output buffers are plain `IMFMediaBuffer` without `IMF2DBuffer`, which Electra rejects.

### 3.2 MacGameVideoFix — engine-level route (archived)

Repository `_refs/MacGameVideoFix`, archived 2026-10-16. Two mechanisms:

- **Source patches** to Wine's `dlls/winegstreamer`: `0002` VP9/AV1 caps mapping, `0003` real VP9 decoder MFT via `MFTEnumEx`, `0006` "drop D3D awareness on macOS so MFT consumers take the software path" (attributes FALSE, refuse `MFT_MESSAGE_SET_D3D_MANAGER` with `E_NOTIMPL`, narrow NV12 enumeration), `0008` "always provide 2D samples" (`MFT_OUTPUT_STREAM_PROVIDES_SAMPLES` unconditionally, output through the allocator), `mgvf-0001` 2D-capable media-source samples.
- **Prebuilt engine payload**: `runtime/engine-winegstreamer.dll` (2,330,624 B) + `engine-winegstreamer.so` (222,376 B), installed by `runtime/install-engine-media.sh` into CrossOver's `lib/wine/{x86_64-windows,x86_64-unix}`; the installer refuses engines other than 26.3.0.39832 and keeps `.mgvf-stock` backups. `runtime/engine-built-for.json` states: `wine_build: wine-11.0-8726-g2e2f5fca349`, `patches: 0002 0003 0006 0008 mgvf-0001`.

The `.so` links `@rpath/ntdll.so`, `libgstreamer-1.0.0.dylib` **compat 2405** (GStreamer 1.24.5), `libglib-2.0.0.dylib` **compat 7801** (GLib 2.78). The staged plugin payload (`runtime/engine-payload/lib64/`) is built against GStreamer 1.24.5 and FFmpeg 6 (`libavcodec.60`, `libavformat.60`) — versions that do not exist in GameHub's runner (FFmpeg 61).

### 3.3 NotProton

`_refs/NotProton` is a macOS Steam Play enabler (injector with a dylib plugin system) targeting Steam on macOS and CrossOver 26.3/Preview. It also carries a bridge that builds Wine trees (`bridge/setup-wine-tree.sh`, wine 11.15). It is **not required** for this work: the failure addressed here is inside a Windows process and is fixed in-process; NotProton only matters for enabling Steam's Proton-style launch, which GameHub does itself.

---

## 4. Why UE5 video fails on macOS: the Electra/Media Foundation path

### 4.1 Electra's object graph

Electra (UE5's default media player on Windows) decodes H.264 through a Media Foundation **decoder MFT**:

1. `MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, ...)` enumerates registered decoders matching input H.264 and output NV12. Wine registers two: `CMSH264DecoderMFT` in `msmpeg2vdec.dll` and Wine's `wg_h264_decoder` in `winegstreamer.dll` (see §7.4).
2. Each returned `IMFActivate` is activated (`ActivateObject`) to get the `IMFTransform`.
3. Electra asks the transform's attribute store whether it is D3D-aware; if yes, it calls `MFCreateDXGIDeviceManager` and passes the manager with `MFT_MESSAGE_SET_D3D_MANAGER`.
4. Electra sets the output type (NV12) and calls `ProcessInput`/`ProcessOutput`. If it believes the decoder is hardware/D3D, it expects each output sample to expose `IMFDXGIBuffer` (a D3D11 texture). If it takes the software path it expects `IMF2DBuffer`.

Every one of those "asks" is a COM call on an object the fix can see, which is why the whole fix can live in-process without addresses.

### 4.2 Fault 1 — NV12 censorship (CrossOver-specific)

`ue5-media-fix.c:387-416` documents the CrossOver patch: `transform_GetOutputAvailableType` logs `Skipping NV12 output format` on Darwin. The fix's `my_GetOutputAvailableType` (`:456-480`) calls the real getter and, if the subtype is not NV12, relabels the returned type via `IMFMediaType::SetGUID(MF_MT_SUBTYPE, NV12)`; the decoder's internal `output_types[]` still contains NV12, so `SetOutputType(NV12)` succeeds. Switch: `BEAST_NO_NV12=1` disables.

This censorship is a CrossOver patch, not upstream Wine. Upstream Wine 11.0 `dlls/winegstreamer/video_decoder.c` enumerates NV12 normally (no Darwin branch in the output-type getter). Nothing in GameHub's runner manifest or binaries suggests a Darwin censor. **Conclusion: likely inert on GameHub; harmless to keep.**

### 4.3 Fault 2 — D3D awareness sends Electra down a D3D11 path

Upstream Wine 11.0 `video_decoder.c:1654` sets on every decoder's attribute store:

```
MF_SA_D3D_AWARE   = TRUE
MF_SA_D3D11_AWARE = TRUE
```

CrossOver 26.3 behaves the same (which is why MacGameVideoFix needs patch `0006`). GameHub's fork contains both GUIDs in `winegstreamer.dll` (file offsets 272432 / 272464), `msmpeg2vdec.dll` (18432 / 18464) and `mfplat.dll` (287540 / 287572) — i.e. it advertises D3D awareness like upstream. Under D3DMetal the resulting path cannot produce frames: D3DMetal does not create NV12 D3D11 video textures, and Electra's D3D12 buffer pool also queries `ID3DDestructionNotifier`, which D3DMetal does not implement (documented in `ue5-runtime-fix.c` for VP9; the null-vtable crash). For H.264 the fix avoids the crash by keeping Electra on the software path entirely.

The fix's defenses, all in-process:

- zero `MF_SA_D3D_AWARE` and `MF_SA_D3D11_AWARE` on the decoder's own attribute store immediately after activation (`:1749-1766`), so Electra answers `IsSoftware()` honestly and builds no device;
- withhold `MFT_MESSAGE_SET_D3D_MANAGER` (0x2) from the transform (`my_ProcessMessage`, `:1642`);
- refuse `MFCreateDXGIDeviceManager` (`:1788+`) so even a caller that insists gets no manager;
- set the engine console variable `Electra.Win.H264UseOldOutputPath = 1` (see §5.3), which makes the H.264 consumer store the sample instead of querying for a D3D resource.

The first three are the in-process equivalent of MacGameVideoFix patch `0006`. The cvar is orthogonal and load-bearing (see §5.3).

### 4.4 Fault 3 — output buffers are not `IMF2DBuffer`

Even on the software path, Electra rejects a frame whose buffer is a plain `IMFMediaBuffer`: it asks the buffer for `IMF2DBuffer` (and `IMF2DBuffer2`) and fails. The fix's answer (measured in source, corrected during this recon):

- It does **not** claim `MFT_OUTPUT_STREAM_PROVIDES_SAMPLES`: `provide_samples` is `FALSE` and never assigned (`:270`); the old sample/buffer swap code (`:316-340`, `:1425`, `:1438`) is dead code kept for reference. The header comment says replacing the buffer crashed the game and the approach was abandoned.
- Instead, after the first successful `ProcessOutput`, it patches the **shared vtable slot 0 (`QueryInterface`) of the buffer class** using a real buffer as the handle (`:1462-1481`). The hook (`my_buffer_QueryInterface`, `:942-1035`) forwards to the real QI; if asked for `IMF2DBuffer`/`IMF2DBuffer2` and the real QI fails, it returns a heap `two_d` object whose vtable implements `Lock2D`, `Unlock2D`, `GetScanline0AndPitch`, `Lock2DSize`, `Copy2DTo` over the same memory, backed by `MFCreate2DMediaBuffer`-sized geometry, and logs the buffer's `GetMaxLength` to flag undersized buffers (1920x1088 vs 1080). Asking for `IMFDXGIBuffer` is declined, keeping Electra on the software path (`:955-978`).
- This is the in-process equivalent of MacGameVideoFix patch `0008` + `mgvf-0001`, and it requires no engine change.

### 4.5 Fault 4 (discovered) — decoder buffering

`ue5-media-fix.c:1700-1725` records that the H.264 MFT buffered many frames before emitting any (12 consecutive `MF_E_TRANSFORM_NEED_MORE_INPUT`), and Electra stopped after one frame. The fix sets `MF_LOW_LATENCY = 1` (GUID `9c27891a-ed7a-40e1-88e8-b22727a024ee`) on the transform attributes (slot 8 `GetAttributes`, slot 21 `SetUINT32`). Without this, even a correct 2D buffer can yield a single frame.

---

## 5. The fix, mechanism by mechanism

All hooking is via `kernel32!GetProcAddress` IAT patching from `DllMain` (`:2148` SWAP block, `:2549` DllMain), so the DLL must be loaded **before** the first `LoadLibrary("mfplat.dll")`/delay-load resolution — true for a carrier loaded at process start.

| Mechanism | Where | Effect | Env switch |
|---|---|---|---|
| `MFStartup` / `MFShutdown` hook | `:2148+` | installs/tears down the rest; logs lifetime | — |
| `MFTEnumEx` hook | `:1770+` | passes through real enumeration, then wraps each activation | — |
| `IMFActivate::ActivateObject` vtable hook | `:1678-1794` | after real activation, patches the transform vtable and attribute store; logs the IID | — |
| Transform vtable hooks: `SetInputType`, `SetOutputType`, `GetStreamCount`, `GetOutputAvailableType`, `GetOutputStreamInfo`, `ProcessMessage`, `ProcessInput`, `ProcessOutput` | `:1680-1712` | NV12 negotiation, D3D-manager withholding, frame accounting | `BEAST_NO_NV12`, `BEAST_ALLOW_D3D_MANAGER` |
| Zero `MF_SA_D3D_AWARE` / `MF_SA_D3D11_AWARE` on decoder attrs | `:1749-1766` | Electra builds no D3D11 device → software path | — |
| `MF_LOW_LATENCY = 1` | `:1706-1723` | stop pre-roll hoarding | — |
| `Electra.Win.H264UseOldOutputPath = 1` via name lookup | `:1207-1330` (`CVAR_VALUES_OFFSET` +0x50, sets `[1,1]`) | consumer stores the sample instead of asking for a D3D resource | `BEAST_NO_CVAR` |
| `MFCreateSourceReaderFromByteStream`/`FromURL` hooks | `:1800+` | logging / pass-through | — |
| `MFCreateDXGIDeviceManager` → failure | `:1788+` | caller falls back to software | `BEAST_ALLOW_D3D_MANAGER=1` |
| Buffer `QueryInterface` vtable patch + `IMF2DBuffer`/`IMF2DBuffer2` shim | `:942-1035`, installed `:1462-1481` | Electra gets a 2D interface over its own buffer | `BEAST_NO_2D` |
| `Electra.Win...` address patch of `IsSoftware()` call sites | historical, removed (`:1348-1356`) | superseded by attribute zeroing | — |
| `provide_samples` sample swap | `:270`, `:316`, `:1425`, `:1438` | **dormant** (`FALSE`, never assigned) | — |

Cvar lookup is name-based: the fix scans the engine's registered console variables for `Electra.Win.H264UseOldOutputPath` and writes 1 to its value array, retrying until the variable exists. It does not scan for binary addresses; it survives game patches as long as the cvar name survives (per MacGameFix's wiki, it is load-bearing and was present through the versions tested).

### 5.1 Log

The fix writes `ue5-media-fix.log` (path controlled by `BEAST_LOG` in the installer environment) with: hook install, activation IIDs, frame sizes, `ProcessInput`/`ProcessOutput` answers, the D3D-awareness before/after values, the cvar value, buffer sizes, and every 60th decoded frame. This log is the primary measurement instrument for Phase 3.

### 5.2 Carrier requirements

The proxy gets only `DllMain`; all real exports are forwarded. It must:

- be x86_64-windows PE (GameHub runner is x86_64; the game is 64-bit);
- be named exactly like the carrier DLL the game imports, with the original renamed `<stem>_real.dll` in the same directory;
- match the original's export list exactly (generated from the original by `pe.py`);
- load before MF is first touched.

### 5.3 Why the cvar is load-bearing (and where the attribute-zeroing stands)

MacGameFix's Beast wiki records: on a CrossOver Preview build whose decoder *already* reports no D3D awareness, the game still failed until the cvar was set; and with "new DLL, no addresses, no Engine.ini", it played ~157 frames. The source's own comment (`:1745-1748`) says the attribute zeroing "is meant to do what 0006 does" but had not been exercised on an engine without patch `0006` at the time of writing. So:

- On GameHub (no 0006), the cvar plus attribute-zeroing are both expected to be necessary; both are implemented in the file we will compile.
- `MFCreateDXGIDeviceManager` refusal and `SET_D3D_MANAGER` withholding are cheap belt-and-suspenders; the source marks them as the suspendered route.

---

## 6. Layer roles: who does what

| Layer | What it is on GameHub | Role in this failure |
|---|---|---|
| UE5 Electra | Game-side media pipeline (in the exe, delayed `MFPlat/MFReadWrite/MF` imports) | consumer: enumerates decoder MFT, decides hardware/software, requires NV12 + 2D buffer |
| `mfplat.dll` | Wine MF core: attributes, media types, samples, buffers, MFT enumeration, `MFCreate2DMediaBuffer`, `MFCreateDXGIDeviceManager` | provides the object model the fix hooks; source of the D3D-awareness attributes |
| `mfreadwrite.dll` | Wine source reader | UE's video reader path (`MFCreateSourceReaderFrom*`) |
| `mf.dll`, `mfmp4srcsnk.dll`, `mfsrcsnk.dll`, `mfmediaengine.dll`, `evr.dll`, `quartz.dll` | Wine's other MF/DirectShow modules | present; not on the tested path except MP4 source |
| `msmpeg2vdec.dll` | Wine's Microsoft-compatible H.264 decoder MFT (`CMSH264DecoderMFT`, `{62CE7E72-…}`), 102,400 B, exports `GetH264DecoderFunctionTable` + CVIDEOfilter methods | one of the two enumerated H.264 decoders; also contains the D3D-awareness GUIDs |
| `winegstreamer.dll` | Wine's own MFTs/media sources (`wg_h264_decoder`, `{1F1E273D-…}`) implemented over GStreamer; PE side | the other enumerated H.264 decoder; actual GStreamer pipeline owner |
| `winegstreamer.so` (x86_64-unix) | Unix side: GStreamer pipeline host; linked against `ntdll.so` and GStreamer 1.26.1 | demux/decode happens here |
| GStreamer 1.26.1 | plugin stack in `lib/gstreamer-1.0` (19 plugins) | `isomp4` demux, `libav` software decode (`avdec_h264` string present in the DLL), `applemedia` VideoToolbox, `videoparsersbad` (`h264parse`), `videoconvertscale`, `coreelements` (`appsink`) |
| VideoToolbox (`applemedia`/`vtdec_h264`) | macOS hardware decode | optional acceleration inside GStreamer; output stays in Unix land and is copied to system memory for MF, so it does not create a D3D texture and does not conflict with the software path |
| D3DMetal (GPTK 3.0.3) | `d3d11.so`/`d3d12.so`/`dxgi.so` + `D3DMetal.framework` | irrelevant once Electra is kept off the D3D path; no NV12 video textures |
| Proton leftovers in GameHub's winegstreamer | strings `protonvideoconverter`, `vaapidecodebin`, `avdec_h264` | Proton heritage; the video converter MFT is not on Electra's path; no behavioral impact measured |

---

## 7. GameHub runtime facts (measured)

### 7.1 Application and runner

- `/Applications/GameHub.app`, v0.8.613, bundle id `com.gamemac.www`; embeds `Contents/Frameworks/libwine_engine_monitor.dylib` and `Contents/Resources/libsandboxfs*.dylib`.
- Data root: `~/Library/Application Support/com.gamemac.www/wine-engine/`.
- Runner manifest `container/wine_installations.json`: runner id **10000073**, name `wine-proton_11.0`, version `wine-11.0-g1c307d7765bf-dirty`, `version_code` 24, **architecture x86_64**, `proton_version` 11.0, build date 2026-11-18.
- Runner tree `containers/wine_installations/10000073/` (~1.0 GB): `bin/wine` Mach-O x86_64; `lib/wine/i386-windows`, `x86_64-unix`, `x86_64-windows` (**779** PE DLLs); `lib/gstreamer-1.0`; `prefix/` (template prefix: `system.reg`, `user.reg`, `userdef.reg`, `drive_c`).
- Manifest env (relevant): `GST_PLUGIN_PATH_1_0` and `GST_PLUGIN_SYSTEM_PATH_1_0` = `${WINE_PATH}/lib/gstreamer-1.0`; `MEDIACONV_BLANK_VIDEO_FILE`; `WINE_NTDLL_SONAME`; `WINE_SONAME_LIBVULKAN=libMoltenVK.dylib`; `WINE_SONAME_LIBEGL`.
- Launch (from monitor logs): `bin/wine` with `DYLD_INSERT_LIBRARIES=libwine_engine_monitor.dylib:libsandboxfs.dylib`, `WINEDEBUG=+seh,fixme-all`, `ROSETTA_ADVERTISE_AVX=1`.
- GPTK: `downloads/gptk-3.0-3/` with `wine/x86_64-unix/{d3d12.so,d3d11.so,dxgi.so}`, `external/D3DMetal.framework`, `external/libd3dshared.dylib`. Virtual containers declare `graphics_stack: gptk-3.0-3` (type `D3DMETAL`, version 1.0.3), `env.WINEDLLPATH=${COMPONENT_PATH}/wine`, `env.WINE_GPTK_LIBD3DSHARED_PATH=${COMPONENT_PATH}/external/libd3dshared.dylib`; sync backend `MSYNC`/`WINE_SYNC`. `downloads/dxmt-v0.80-arm64` exists but is ARM64 and therefore unused by the x86_64 runner.

### 7.2 Prefix layout and DLL overrides

- `containers/base_containers/1/`: a real prefix (drive_c, dosdevices, `system.reg`, `user.reg`, `userdef.reg`). Global `[Software\Wine\DllOverrides]` in `user.reg` overrides **ddraw, d3d8, d3d9, wined3d = `native,builtin`** (DXVK/D3DMetal style). `version.dll` is **not** overridden globally.
- `containers/virtual_containers/{1,3,7}/`: per-game overlay prefixes (`drive_c`, `dosdevices`, `unix_libs`) with `system.reg.base` / `user.reg.base` overlay files and SandboxFS layer manifests; all declare `base_container_id: 1`, `wine_version wine-11.0-g1c307d7765bf-dirty`, `WINEARCH win64`, `WINEMSYNC 1`, `dll_overrides {"mscoree":"native,builtin"}`. Virtual container 7 additionally has per-app overrides `quartz`, `qasf`, `version`, `vcruntime140`, `winmm` = `native,builtin` (for one specific title, not ours).
- Implication: installing a proxy `version.dll` next to a game exe does not collide with a global override; loader app-directory preference (the mechanism DXVK relies on) is the expected behavior, **to be verified in Phase 3**.

### 7.3 GStreamer

- Core and plugins are GStreamer **1.26.1**: `libgst*.dylib` compatibility version 2602.0.0; GLib 2.84.1 (compat 8401).
- `lib/gstreamer-1.0` contains 19 plugins: `applemedia`, `asf`, `audioconvert`, `audioparsers`, `audioresample`, `avi`, `coreelements`, `debug`, `deinterlace`, `id3demux`, `isomp4`, `libav`, `opengl`, `playback`, `typefindfunctions`, `videoconvertscale`, `videofilter`, `videoparsersbad`, `wavparse`. **No** `vpx`, `matroska`, `ogg/vorbis` plugin.
- `libavcodec.61.19.101` / `libavformat.61.7.100` (FFmpeg 7-era) are the `libgstlibav` dependencies.
- Registry cache: `~/.cache/gstreamer-1.0/registry.x86_64.bin` (567,844 B, 2026-12-08). It stores absolute plugin paths; any plugin staging must account for it (delete/rebuild or set `GST_REGISTRY`).
- `winegstreamer.so` deps: `@rpath/winegstreamer.so`, `@rpath/ntdll.so`, `libgst{audio,tag,gl,video,base,gstreamer}-1.0.0.dylib` (compat 2602), `libgobject-2.0.0`/`libglib-2.0.0` (8401), `libintl.8`.
- `winegstreamer.dll`: 430,080 B. PE imports: kernel32, msdmo, msvcrt, ntdll, ole32, oleaut32. **Delay imports: `mfplat.dll`, `mf.dll`**. Strings: `protonvideoconverter`, `avdec_h264`, `vaapidecodebin`; D3D-awareness GUIDs at 272432/272464.

### 7.4 MF modules and registrations (base container system.reg)

- DLLs present in `x86_64-windows`: `mfplat.dll`, `mf.dll`, `mfreadwrite.dll`, `mfmediaengine.dll`, `mfmp4srcsnk.dll`, `mfsrcsnk.dll`, `msmpeg2vdec.dll`, `evr.dll`, `quartz.dll`, `winegstreamer.dll` (plus many more).
- `CLSID {62CE7E72-4C71-4D20-B15D-452831A87D9D}` = `CMSH264DecoderMFT` → **`C:\windows\system32\msmpeg2vdec.dll`** (`system.reg:4894-4901`, also Wow6432Node at 40926+).
- `CLSID {1F1E273D-12C0-4B3A-8E9B-1933C2498AEA}` = `wg_h264_decoder` → **`winegstreamer.dll`** (`system.reg:2288-2295`).
- Both H.264 implementations exist and are enumerable; only measurement will tell which one Electra picks. It does not change the fix: hooks are COM-level and were written against whatever `MFTEnumEx` returns.
- `mfplat.dll` exports verified present: `MFStartup`, `MFCreateSample`, `MFCreateMediaType`, `MFCreateMemoryBuffer`, `MFCreateAlignedMemoryBuffer`, `MFCreate2DMediaBuffer`, `MFCreateDXGIDeviceManager`, `MFTEnumEx` — every MF function the fix calls.

### 7.5 Test title (target for Phase 3)

- Path: `~/GameHub/steamapps/common/PUKEY_GODDESS_SHOT_TRICK/`.
- Layout: top-level launcher `PUKEY_GODDESS_SHOT_TRICK.exe`; shipping exe at `PUKEY_GODDESS_SHOT_TRICK/Binaries/Win64/PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe` (151 MB); only `tbb12.dll` + `tbbmalloc.dll` beside it.
- Import table (static): `dxgi`, `DSOUND`, `WS2_32`, `WINMM`, `KERNEL32`, `USER32`, `GDI32`, `ADVAPI32`, `SHELL32`, `ole32`, `OLEAUT32`, `IPHLPAPI`, `SETUPAPI`, … `MSVCP140`, **`VERSION.dll`**, `tbs`, `bcrypt`, `UxTheme`, `VCRUNTIME140`, `VCRUNTIME140_1`, api-set CRT stubs.
- Delay-loaded: **`MFPlat.DLL`**, **`MFReadWrite.dll`**, **`MF.dll`**, `d3d11.dll`, `d3d12.dll`, `XINPUT1_4.dll`, `libvorbisfile_64.dll`, `steam_api64.dll`, `EOSSDK-Win64-Shipping.dll`, `dbghelp.dll`, `XAudio2_9.dll`, `SHLWAPI.dll`, `GFSDK_Aftermath_Lib.x64.dll`.
- No `libogg_64.dll`, no `version.dll`, no `mfplat.dll` in the game tree (the delay-loaded `libvorbisfile_64.dll` is also absent; the game must tolerate its absence or load it from elsewhere at runtime).
- Media: a ~592 MB `.pak` containing many `.mp4` files; the title is UE5 and plays cutscenes through Electra.
- Consequence for the carrier: MacGameFix's usual `libogg_64.dll` is unavailable. `VERSION.dll` is statically imported (loads at process start, before any delay-loaded MF), so it is the natural carrier. `version_real.dll` can be a copy of the runner's builtin `version.dll` (PE32+ x86-64, 36,864 B, 16 exports: `GetFileVersionInfo*`, `Ver*`, `GetFileVersionInfoSize*`). `tbb12.dll` (shipped locally, 102 exports) is the fallback carrier but is loaded dynamically, i.e. later.

---

## 8. Component inventory and classification (Phase 1, task 1)

Legend: **A** directly reusable · **B** reusable after recompile/configuration · **C** requires porting/rebuild against source we do not have · **D** incompatible/unsafe to copy · **E** not needed.

| # | Component | Kind | Installed by | Classification | Evidence |
|---|---|---|---|---|---|
| 1 | `ue5-media-fix.c` (in-process hooks + cvar + QI shim) | Windows C source, PE DLL | MacGameFix runtime fix (as a carrier proxy) | **B** (A as source; recompile for x86_64-windows) | only MF/COM APIs; no addresses; GameHub exports every API it calls (§7.4) |
| 2 | Carrier-proxy mechanism (`build-proxy.sh`, `pe.py`, forwarders) | build/install scripts | MacGameFix | **A/B** (scripts reusable; artifact per game) | export list generated from the target carrier; only `DllMain` runs fix code |
| 3 | Prebuilt `libogg_64.dll` proxy from MacGameFix | PE DLL | MacGameFix | **D** | forwarder table built for another game's libogg; carrier absent from our title |
| 4 | `install-runtime-fix.sh` UE entries | shell installer | MacGameFix | **C** (logic reusable, paths/pins invalid) | CrossOver bottle paths, per-game carrier list |
| 5 | Patched `engine-winegstreamer.dll` + `.so` pair | Wine PE + Unix `.so` | MacGameVideoFix | **D** | built for `wine-11.0-8726-g2e2f5fca349`; GameHub fork `wine-11.0-g1c307d7765bf-dirty`; `.so` links `ntdll.so`, GStreamer 1.24.5; PE↔Unix ABI is private |
| 6 | Wine source patches `0006` (drop D3D awareness), `0008` (2D samples), `mgvf-0001` | source diffs | MacGameVideoFix | **C** (requires engine rebuild); functionally superseded by #1 | GameHub fork source unavailable; in-process equivalents exist (§4.3, §4.4) |
| 7 | Wine source patches `0002`/`0003` (VP9/AV1) | source diffs | MacGameVideoFix | **E** for the H.264 test title; **C** otherwise | test media is H.264 MP4 |
| 8 | Staged GStreamer plugins (`libgstmatroska`, `libgstvpx`, 9 libs) | macOS `.dylib` | MacGameVideoFix | **C/D** | built against GStreamer 1.24.5 + FFmpeg 6; GameHub is 1.26.1 + FFmpeg 61; staged `lib64` would collide with runner libs |
| 9 | Rebuilt whole runner from upstream Wine 11.0 + patches | Wine tree | (hypothetical) | **C** (high risk, not minimal) | fork deltas unknown; would need full mingw + autotools build and MSYNC/GPTK integration work |
| 10 | NotProton dylibs/plugins | macOS dylib | NotProton | **E** | only needed to enable Steam Play; the fix itself is in-process |
| 11 | `applemedia`/VideoToolbox | macOS system + runner plugin | GameHub | **A** (already present) | in runner plugin set; hardware decode inside GStreamer |
| 12 | D3DMetal / GPTK 3.0.3 | macOS graphics stack | GameHub | **A** (present, irrelevant to software path) | GPTK dir and virtual-container graphics stack |
| 13 | Prefix DLL overrides for the proxy | registry | (to be written by installer) | **B** (only if loader preference fails) | base `user.reg` has no `version` override |
| 14 | MSVC runtime (`vcruntime140`, `msvcp140`) | PE DLL | GameHub `dependencies/shared` / game `Redist` | **A** (present) | imports satisfied; `vc_redist.x64.exe` shipped with game |

---

## 9. Discrepancies resolved during recon

1. **`provide_samples` is dead code.** Earlier reading suggested the 2D sample swap might be active. Measured: `static BOOL provide_samples = FALSE;` (`:270`), no assignment anywhere in the tree; the active 2D path is the buffer `QueryInterface` vtable shim (`:942-1035`, installed `:1462-1481`). Engine patch `0008` is not required by the in-process route.
2. **H.264 CLSID mapping.** `CMSH264DecoderMFT` `{62CE7E72-…}` is registered to `msmpeg2vdec.dll`, not `winegstreamer.dll`. Wine also registers its own `wg_h264_decoder` `{1F1E273D-…}` to `winegstreamer.dll`. Both are valid targets for the fix's COM-level hooks. Measured: Electra activates `msmpeg2vdec`'s MFT, which loads `winegstreamer.dll` dynamically; the patched vtables are in the winegstreamer base (see §10.2).
3. **Two copies of `ue5-media-fix.c` differ by MD5.** The MacGameVideoFix snapshot is older (106-line diff; no cvar code). MacGameFix `fixes/` HEAD is authoritative for reimplementation.
4. **GameHub is not ARM64.** `bin/wine` is x86_64 Mach-O; the runner is a Rosetta-hosted x86_64 Wine with PE-only WoW64. The ARM64 `dxmt-v0.80` download is unrelated.
5. **No CrossOver NV12 censor in GameHub evidenced.** The censor is a CrossOver patch; upstream Wine 11 enumerates NV12 normally. The fix's relabel hook is a safety net here.
6. **No public source for GameHub's fork.** Commit `1c307d7765bf` is not in `ValveSoftware/wine` or `wine-mirror/wine`; the fork is private. This caps any engine-level route at "port to upstream 11.0 and hope the fork delta is benign", which the constraints rule out for the minimal change set.

---

## 10. Open questions — measured answers (Phase 3)

See TESTING.md for the run logs backing each answer.

1. **Carrier loading — needs an override.** With the proxy in the app dir
   alone, Wine loaded `system32\version.dll` (builtin) and the fix never ran.
   A per-app `HKCU\Software\Wine\AppDefaults\<exe>\DllOverrides` entry
   `version=native` makes the app-dir proxy load; this is the install path the
   prototype uses (scoped, no global `WINEDLLOVERRIDES`).
2. **Decoder activated:** `CMSH264DecoderMFT` via
   `msmpeg2vdec.dll` (`ActivateObject {BF94C121-5B05-4E6F-8000BA598961414D}`),
   which loads `winegstreamer.dll` dynamically; the patched transform vtables
   live in the winegstreamer base. The attribute store the fix patches is the
   one the decoder answers on.
3. **NV12 is not censored on GameHub.** `offers type 0: 'NV12'` from the
   decoder's real getter; no relabel needed. The relabel hook is inert here.
4. **D3D awareness is present and masked.** `D3D_AWARE was 1 -> 0`,
   `D3D11_AWARE was 1 -> 0` on every activation; Electra then uses the
   software path and `MFT_MESSAGE_SET_D3D_MANAGER` is withheld.
5. **`IMF2DBuffer2` is queried every frame, and the 2D shim is optional on
   this title.** With the shim on, Electra receives an `IMF2DBuffer` wrapper
   over the decoder's own buffer. With `no2d`, the queries are refused and
   playback still runs at 60 fps (1,140 frames in 52 s) — Electra falls back
   to a plain buffer. So the shim is a robustness/performance aid, not a
   prerequisite for this engine build.
6. **The cvar lever is inert here.** The string
   `Electra.Win.H264UseOldOutputPath` exists (base+0x08B12160) but the guard
   refuses `+0x50` (reads as pointers, not a value); playback works with the
   cvar left alone.
7. **`MF_LOW_LATENCY` accepted** (`-> 0x00000000`) and frame output starts
   promptly — frame 1 at ~4.7 s, then a steady 60 fps heartbeat.
8. **A scratch prefix works outside the GameHub app**, using the runner's
   `bin/wine` plus the GPTK/GStreamer env; no `libwine_engine_monitor` was
   needed. A *copied* base-container prefix does not work; create it with
   `wineboot -i`.

Remaining unmeasured: in-game (not startup) video playback, titles behind
Steam DRM, and visual verification of colour accuracy (log-only evidence;
screen capture blocked by macOS permissions in unattended runs).

---

## 11. Reproducible evidence commands (read-only)

```sh
# runner manifest / architecture
cat "$HOME/Library/Application Support/com.gamemac.www/wine-engine/container/wine_installations.json"
file ".../containers/wine_installations/10000073/bin/wine"
ls ".../containers/wine_installations/10000073/lib/wine"

# MF registrations
grep -n -A3 "62CE7E72-4C71-4D20-B15D-452831A87D9D" ".../containers/base_containers/1/system.reg"
grep -n -A3 "1F1E273D-12C0-4B3A-8E9B-1933C2498AEA" ".../containers/base_containers/1/system.reg"

# GUID presence (offsets)
python3 - <<'EOF'
d=open('.../lib/wine/x86_64-windows/winegstreamer.dll','rb').read()
print(d.find(bytes.fromhex('29 5c a3 ea 5e 77 8e 48')),
      d.find(bytes.fromhex('c8 4f 6b 20 f9 fc 51 4c')))
EOF

# GStreamer inventory / ABI
ls ".../lib/gstreamer-1.0"
otool -L ".../lib/wine/x86_64-unix/winegstreamer.so"

# test exe imports
python3 _refs/MacGameFix/fixes/pe.py imports ".../PUKEY_GODDESS_SHOT_TRICK/Binaries/Win64/PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe" --dlls
```
