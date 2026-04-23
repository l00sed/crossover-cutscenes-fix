# cx-gst-libav-fix

> **This repo has been superseded by [re-engine-macos](https://github.com/l00sed/re-engine-macos)**, a unified monorepo that supports all RE Engine games (RE3, RE8, RE7, RE2, RE4) with a single shared codebase.
>
> **If you're installing for the first time**, use the new repo instead.
>
> **If you're upgrading from this repo**, uninstall first (`./uninstall.sh`), then follow the new repo's instructions. The file naming convention has changed (`movie_*.bin` -> `re8_movie_*.bin`).
>
> This repo is preserved for reference but will no longer be updated.

---

Fix video cutscene playback in CrossOver games on macOS by building the missing GStreamer codec plugin.

## The Problem

Many Windows games use **Windows Media Foundation** (WMF) to play cutscene videos encoded in WMV, WMA, or VC-1 formats. CrossOver's Wine translates these WMF calls into GStreamer pipeline operations, but CrossOver **ships without an FFmpeg-based decoder plugin** (`gst-libav`). This means GStreamer can demux the video container but cannot decode the actual video/audio streams, causing:

- Black screens during cutscenes
- Game freezes or crashes when cutscenes should play
- Null pointer dereferences in `IMFSourceReader::GetNativeMediaType`

## The Fix

This script builds **gst-libav** (the GStreamer FFmpeg wrapper plugin) from source as an x86_64 dylib and installs it into CrossOver's GStreamer plugin directory. This gives CrossOver's GStreamer the ability to decode WMV, WMA, VC-1, and many other codecs.

Unlike approaches that replace Wine's Media Foundation DLLs with native Windows DLLs, this fix works **with** Wine's builtin MF implementation rather than against it. No Windows DLLs, registry hacks, or DLL overrides are needed.

## Requirements

- **macOS** 13.0 or later (Apple Silicon)
- **CrossOver** 24.0.4 or later (tested up to 26.1.0)
- **Xcode Command Line Tools** — install with `xcode-select --install`
- **Rosetta 2** (Apple Silicon only) — install with `softwareupdate --install-rosetta`
- Internet connection (to download source tarballs)

## Quick Start

```bash
git clone https://github.com/YOUR_USERNAME/cx-gst-libav-fix.git
cd cx-gst-libav-fix
./build-gst-libav.sh
```

The script auto-detects your CrossOver installation. If CrossOver is in a non-standard location:

```bash
./build-gst-libav.sh --crossover ~/Applications/CrossOver.app
```

That's it. Launch your game and cutscenes should play.

## What It Does

The script performs these steps automatically:

1. **Downloads source code** — FFmpeg 7.1.1, GStreamer 1.24.4 (headers only), gst-libav 1.24.4, GLib 2.78.4 (headers only)
2. **Builds FFmpeg** as x86_64 with decoders for WMV, WMA, VC-1, H.264, HEVC, VP8/VP9, AV1, AAC, MP3, and more
3. **Builds gst-libav** plugin from source, linked against CrossOver's existing GStreamer libraries
4. **Installs** `libgstlibav.dylib` into CrossOver's GStreamer plugin directory and FFmpeg dylibs into CrossOver's lib directory
5. **Fixes library paths** with `install_name_tool` so everything resolves correctly
6. **Clears the GStreamer registry cache** so the new plugin is discovered on next launch
7. **Verifies** the plugin loads correctly via a dlopen test
8. **Cleans up** all build artifacts

## Uninstalling

To remove the fix and restore CrossOver to its original state:

```bash
./uninstall-gst-libav.sh
```

## Tested Games

| Game | Status | Notes |
|------|--------|-------|
| Resident Evil 3 (2020) | Working | WMV cutscenes play correctly |

If you test this with other games, please open an issue or PR to update this table.

## How It Works (Technical Details)

### Why CrossOver can't play WMV videos

CrossOver includes GStreamer 1.24.x with plugins for container demuxing (`libgstasf.dylib` for ASF/WMV containers) and hardware-accelerated decoding via VideoToolbox (`libgstapplemedia.dylib` for H.264/HEVC). However, it does **not** include `libgstlibav.dylib`, the plugin that wraps FFmpeg's software decoders.

When a game tries to play a WMV file:

```
Game → IMFSourceReader → Wine MF → GStreamer decodebin → ???
                                                         ↑
                                          No WMV decoder available!
                                          media_source_create fails
                                          Source Reader is NULL
                                          Game crashes
```

### What this fix adds

```
Game → IMFSourceReader → Wine MF → GStreamer decodebin → gst-libav → FFmpeg
                                                         ↑
                                          WMV3/VC-1/WMA decoders ✓
                                          media_source_create succeeds
                                          Video plays!
```

### Build challenges

Building gst-libav for CrossOver is non-trivial because:

- **Architecture**: CrossOver runs x86_64 under Rosetta on Apple Silicon. All native libraries must be x86_64 Mach-O, not arm64.
- **ABI compatibility**: The plugin must link against CrossOver's exact GStreamer 1.24.x and GLib 2.78.x libraries. Homebrew's newer versions (GStreamer 1.28, GLib 2.88) are ABI-incompatible.
- **No dev headers**: CrossOver ships runtime libraries but no development headers. We use source tarballs for headers and CrossOver's dylibs for linking.
- **Generated headers**: GStreamer and GLib use meson to generate several headers (`gstenumtypes.h`, `gstversion.h`, `glibconfig.h`, etc.). The build script generates these manually rather than running a full meson build.
- **GLib compatibility**: Newer GLib headers introduce `g_once_init_enter_pointer()` (GLib 2.80+) via macro expansion in `G_DEFINE_TYPE`. Since CrossOver's GLib 2.78 lacks this function, the build includes a compatibility shim.

## Files Installed

The script installs these files into CrossOver (all x86_64 Mach-O):

| File | Location | Purpose |
|------|----------|---------|
| `libgstlibav.dylib` | `lib64/gstreamer-1.0/` | GStreamer plugin (FFmpeg codec wrapper) |
| `libavcodec.61.*.dylib` | `lib64/` | FFmpeg codec library |
| `libavformat.61.*.dylib` | `lib64/` | FFmpeg format library |
| `libavutil.59.*.dylib` | `lib64/` | FFmpeg utility library |
| `libswresample.5.*.dylib` | `lib64/` | FFmpeg audio resampling |
| `libswscale.8.*.dylib` | `lib64/` | FFmpeg video scaling |

## Troubleshooting

### "clang cannot compile for x86_64"
Install Rosetta 2: `softwareupdate --install-rosetta`

### Plugin verification fails
Check that CrossOver's GStreamer libraries are intact. A CrossOver reinstall followed by re-running this script should fix it.

### Videos still don't play after installing
1. Make sure you restarted the game (not just the bottle)
2. Check if the game uses a format other than WMV — this fix covers WMV/WMA/VC-1 and most common codecs, but some games may use DRM-protected streams or proprietary formats
3. Some games require the first `MFCreateSourceReaderFromMediaSource` path (H.264) which already works in CrossOver without this fix — the issue is specifically with `MFCreateSourceReaderFromByteStream` for WMV content

### CrossOver update broke video playback
CrossOver updates may overwrite the installed files. Re-run `./build-gst-libav.sh` after updating.

## Comparison With Other Approaches

| Approach | Method | Pros | Cons |
|----------|--------|------|------|
| **This fix** | Build native GStreamer plugin | Works with Wine's MF; no Windows DLLs needed; clean | Requires building from source |
| **mf-fix / CX-MF-Fix** | Replace Wine MF DLLs with Windows DLLs | Pre-built, no compilation | Replaces Wine's MF entirely; registry hacks; Windows DLL licensing concerns |
| **CXPatcher** | Patch CrossOver binaries | Broader fixes | Modifies CrossOver internals; may break on updates |

## License

MIT License. See [LICENSE](LICENSE) for details.

The build script downloads and compiles open-source software:
- **FFmpeg** — LGPL 2.1+ (built without GPL components)
- **GStreamer / gst-libav** — LGPL 2.1+
- **GLib** — LGPL 2.1+ (headers only, not distributed)

No proprietary Microsoft DLLs are used or distributed.
