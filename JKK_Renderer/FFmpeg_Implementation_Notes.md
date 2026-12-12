# Renderer FFmpeg update — 2026-12-03

## Usage

1. Select **Video (MP4)**, **FFmpeg H.264 (HQ)** and a quality preset. Newly created tabs use **Ultra (CRF 12, slow)**. Standard = CRF 20; High = CRF 16. Audio is AAC 320 kbps; this first implementation accepts mono/stereo and AAC-compatible sample rates. Select 48 kHz for a typical video deliverable.
2. Select **Video (MOV)** for MJPEG / 24-bit PCM. Quality settings request 85 / 95 / 100 percent. MJPEG 100 percent is not lossless.
3. **FFmpeg Setup / Check** opens the wizard. Existing FFmpeg 9.1 DLLs are reused without requiring a test render. The optional **Check rendering** generates a short disposable project and attempts both formats, then returns to the original project.
4. On another Windows x64 computer with REAPER 7.80+, press **Install FFmpeg**. Download, hash verification, selective extraction, installation and temporary-file cleanup run in a background PowerShell worker. Save projects and restart REAPER after completion.

The installer uses `ffmpeg-9.1-full_build-shared.7z`, **not Essentials**, because REAPER needs shared DLLs. URL, byte size and SHA-256 are pinned to the publisher's 9.1 release asset. Windows tar handles extraction; no Python, Node, external CLI installation or separately installed 7-Zip is required. PowerShell policy is not bypassed. A computer policy blocking scripts produces an error instead of changing that policy.

Original saved MP4 tabs/queue entries retain the old Windows encoder. Choose FFmpeg explicitly or select the MP4 format again to use the new encoder. The existing format indices 0–6 are preserved; MOV is index 7. Audio-format bytes and original WMF MP4 bytes are unchanged. Queue settings already copy all tab fields, so encoder and quality travel with each entry. No changes were needed in the queue module.

## Changed production files

| File | Change |
|---|---|
| `JKK_Renderer.lua` | MP4 encoder/quality controls, MOV format, setup integration, tab migration, queue summaries, preflight and package provides |
| `JKK_FFmpeg_Setup.lua` | Additional standalone setup action, distributed within the Renderer package |
| `Modules/JKK_Renderer_Video.lua` | Separate FFmpeg sink configuration, CRF presets, MJPEG/PCM settings and host container validation |
| `Modules/JKK_FFmpeg_Core.lua` | Environment/DLL checks, safe asynchronous worker launch, restart gating and optional test renders |
| `Modules/JKK_FFmpeg_Setup_UI.lua` | Shared-theme wizard, status, cancel, diagnostics and optional check |
| `Modules/ffmpeg_manifest.json` | Pinned Gyan 9.1 Full Shared release, checksum, size and seven DLL names |
| `Modules/install_ffmpeg_windows.ps1` | Download/verification/extraction, exclusive no-overwrite DLL installation, ownership journal, rollback and cleanup |

Development checks: `Tests/test_video.lua`, `Tests/run_lua_tests.ps1`, `Tests/test_installer.ps1`. These are not included by the package provides list.

## Installation safeguards

- Install target comes from the running REAPER resource path: `UserPlugins`, including portable installations.
- Existing manual DLLs are never overwritten or removed. Partial/different installations require manual review.
- Downloads and extraction use a unique system TEMP job directory. Only the seven DLLs and LICENSE are extracted. No FFmpeg executable is installed.
- TLS download redirects are restricted to GitHub's release hosts. Expected size and SHA-256 must match before extraction.
- DLLs must have x64 PE headers. Required entries, unsafe paths and reparse points are checked.
- Installation creates files exclusively and journals ownership. Rollback only removes this job's files when their installed hashes still match. Interrupted or incomplete copies remain documented for review.
- An OS file lock prevents simultaneous workers. Cancelling is checked during download and before commit; a commit completes safely before returning.
- `UserPlugins/JKK_FFmpeg` retains LICENSE, installation manifest, current diagnostics and the lock file. An unresolved journal is retained for recovery. ReaPack removal does not remove these external DLLs.
- Cleanup refuses targets outside this job's TEMP folder. Existing EXEs, archives and manual FFmpeg folders already on the user's computer are not this installer's files and are left alone.

## Validation performed

| Check | Result |
|---|---|
| Lua syntax of Renderer and all Lua modules | PASS, local Lua 5.5 parser |
| MP4/MOV configuration layout, Base64, CRF presets, container mismatch rejection | PASS, automated unit checks |
| Existing WAV / AIFF / FLAC / MP3 / Opus / Vorbis bytes and original WMF MP4 bytes | PASS, golden configuration checks |
| Existing DLL reuse, overwrite refusal, restart gating, REAPER numeric version comparison, encoded asynchronous launch | PASS, mocked REAPER API checks |
| PowerShell syntax, preservation of existing DLL contents, interrupted-install journal refusal | PASS, offline temporary-resource tests |
| Current computer's native FFmpeg encoder availability | Confirmed by user; not independently retested |
| New wizard UI, real download/extraction/install/restart on a clean computer | NOT RUN |
| New sink settings in native REAPER and actual CRF/preset effect | NOT RUN |
| Actual new MP4/MOV outputs, video processor effects, color, A/V synchronization, full queue rendering | NOT RUN |
| ReaPack index build/new install | NOT RUN; this installed script directory is not a Git checkout and has no index build files |

The FFmpeg sink layout follows the existing QT/MOV/MP4 configuration documented in Ultraschall's renderer module (blob `0dccb3e4ed2cfed01e3c1bd3f7e128faaa13a1d9`). `PCM_Sink_GetExtension` must accept the requested container before project changes. This backwards-compatible sink is marked deprecated in current REAPER; a host refusing it stops with a diagnostic. No unverified newer container indices are guessed.

Configuration tests are not an image-quality comparison. The optional wizard check confirms generated output markers for H.264/AAC MP4 and MJPEG/24-bit PCM MOV; it does not independently measure CRF, preset, pixel format, profile or perceptual quality. Use a short real project render as the first integration test. No release, tag, remote push or existing external library changes were performed.
