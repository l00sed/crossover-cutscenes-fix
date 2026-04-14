#!/bin/bash
#
# build-gst-libav.sh — Build and install gst-libav for CrossOver on macOS
#
# Adds WMV/WMA (and many other) codec support to CrossOver's GStreamer by
# building FFmpeg and the gst-libav plugin from source as x86_64 dylibs.
#
# Tested on: macOS 14+ (Apple Silicon), CrossOver 24.0.4 – 26.1.0
# Requires: Xcode Command Line Tools, internet connection
#
# Usage:
#   chmod +x build-gst-libav.sh
#   ./build-gst-libav.sh [--crossover /path/to/CrossOver.app]
#
# The script will:
#   1. Download FFmpeg 7.1.1 and GStreamer 1.24.x source tarballs
#   2. Build FFmpeg as x86_64 with WMV/WMA decoders
#   3. Build gst-libav as x86_64, linked against CrossOver's GStreamer
#   4. Install the plugin + FFmpeg dylibs into CrossOver
#   5. Clear GStreamer's registry cache so the new plugin is discovered
#   6. Clean up build artifacts
#
set -euo pipefail

# ─── Configuration ───────────────────────────────────────────────────────────

FFMPEG_VERSION="7.1.1"
GST_VERSION="1.24.4"          # Match CrossOver's bundled GStreamer
BUILD_DIR="${TMPDIR:-/tmp}/gst-libav-build-$$"

# ─── Color output helpers ────────────────────────────────────────────────────

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "${BLUE}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
err()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
step()  { echo -e "\n${BOLD}==> $*${NC}"; }

# ─── Detect CrossOver ────────────────────────────────────────────────────────

detect_crossover() {
    local candidates=(
        "$HOME/Applications/CrossOver.app"
        "/Applications/CrossOver.app"
    )

    for app in "${candidates[@]}"; do
        if [[ -d "$app/Contents/SharedSupport/CrossOver/lib64/gstreamer-1.0" ]]; then
            echo "$app"
            return 0
        fi
    done
    return 1
}

# ─── Parse arguments ─────────────────────────────────────────────────────────

CX_APP=""
while [[ $# -gt 0 ]]; do
    case $1 in
        --crossover|-c)
            CX_APP="$2"
            shift 2
            ;;
        --help|-h)
            echo "Usage: $0 [--crossover /path/to/CrossOver.app]"
            echo ""
            echo "Builds and installs gst-libav (FFmpeg-based GStreamer codec plugin)"
            echo "into CrossOver, enabling WMV/WMA video playback in Wine games."
            echo ""
            echo "Options:"
            echo "  --crossover, -c  Path to CrossOver.app (auto-detected if omitted)"
            echo "  --help, -h       Show this help message"
            exit 0
            ;;
        *)
            err "Unknown argument: $1"
            exit 1
            ;;
    esac
done

if [[ -z "$CX_APP" ]]; then
    CX_APP=$(detect_crossover) || {
        err "Could not find CrossOver.app"
        err "Specify the path with: $0 --crossover /path/to/CrossOver.app"
        exit 1
    }
fi

CX_ROOT="$CX_APP/Contents/SharedSupport/CrossOver"
CX_LIB64="$CX_ROOT/lib64"
CX_PLUGINS="$CX_LIB64/gstreamer-1.0"

# ─── Preflight checks ────────────────────────────────────────────────────────

step "Preflight checks"

# Verify CrossOver exists and has the expected structure
if [[ ! -d "$CX_PLUGINS" ]]; then
    err "CrossOver GStreamer plugins not found at: $CX_PLUGINS"
    err "Is CrossOver installed at $CX_APP?"
    exit 1
fi

# Check for Xcode Command Line Tools
if ! xcode-select -p &>/dev/null; then
    err "Xcode Command Line Tools required. Install with:"
    err "  xcode-select --install"
    exit 1
fi

# Verify clang can target x86_64 (Rosetta)
if ! clang -arch x86_64 -x c -c /dev/null -o /dev/null 2>/dev/null; then
    err "clang cannot compile for x86_64. Ensure Rosetta 2 is installed:"
    err "  softwareupdate --install-rosetta"
    exit 1
fi

# Detect CrossOver's GStreamer version from library compat version
CX_GST_COMPAT=$(otool -L "$CX_LIB64/libgstreamer-1.0.0.dylib" 2>/dev/null \
    | grep 'libgstreamer.*compatibility' | head -1 \
    | sed 's/.*compatibility version \([0-9]*\).*/\1/')

if [[ -z "$CX_GST_COMPAT" ]]; then
    warn "Could not detect CrossOver's GStreamer version, assuming $GST_VERSION"
else
    # Compat version 2405 = GStreamer 1.24.x
    DETECTED_MINOR=$((CX_GST_COMPAT / 100))
    DETECTED_PATCH=$((CX_GST_COMPAT % 100))
    info "Detected CrossOver GStreamer compat version: ${CX_GST_COMPAT} (1.${DETECTED_MINOR}.x)"

    if [[ "$DETECTED_MINOR" -ne 24 ]]; then
        warn "This script was tested with GStreamer 1.24.x (compat 2405)."
        warn "Your CrossOver has compat ${CX_GST_COMPAT}. The build may still work."
        echo ""
        read -p "Continue anyway? [y/N] " -n 1 -r
        echo
        [[ $REPLY =~ ^[Yy]$ ]] || exit 0
    fi
fi

# Check if already installed
if [[ -f "$CX_PLUGINS/libgstlibav.dylib" ]]; then
    warn "libgstlibav.dylib already exists in CrossOver."
    read -p "Overwrite? [y/N] " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]] || exit 0
fi

ok "CrossOver found at: $CX_APP"
ok "Target plugin directory: $CX_PLUGINS"

# Check for GLib headers (from Homebrew) for compilation
GLIB_INC=""
GLIB_LIBINC=""
for prefix in /opt/homebrew /usr/local; do
    glib_dir=$(ls -d "$prefix/Cellar/glib/"* 2>/dev/null | sort -V | tail -1)
    if [[ -n "$glib_dir" && -d "$glib_dir/include/glib-2.0" ]]; then
        GLIB_INC="$glib_dir/include/glib-2.0"
        GLIB_LIBINC="$glib_dir/lib/glib-2.0/include"
        break
    fi
done

if [[ -z "$GLIB_INC" ]]; then
    # Try pkg-config as fallback
    if command -v pkg-config &>/dev/null; then
        GLIB_INC=$(pkg-config --variable=includedir glib-2.0 2>/dev/null)/glib-2.0
        GLIB_LIBINC=$(pkg-config --variable=libdir glib-2.0 2>/dev/null)/glib-2.0/include
    fi
fi

if [[ -z "$GLIB_INC" || ! -d "$GLIB_INC" ]]; then
    err "GLib development headers not found."
    err "Install with: brew install glib"
    exit 1
fi

ok "GLib headers found at: $GLIB_INC"

# ─── Prepare build directory ─────────────────────────────────────────────────

step "Preparing build directory"
mkdir -p "$BUILD_DIR"
info "Build directory: $BUILD_DIR"

cleanup() {
    if [[ -d "$BUILD_DIR" ]]; then
        info "Cleaning up build directory..."
        rm -rf "$BUILD_DIR"
    fi
}
trap cleanup EXIT

# ─── Download sources ────────────────────────────────────────────────────────

step "Downloading source tarballs"

download() {
    local url="$1" dest="$2"
    if [[ -f "$dest" ]]; then
        info "Already downloaded: $(basename "$dest")"
        return 0
    fi
    info "Downloading $(basename "$dest")..."
    curl -fSL --progress-bar "$url" -o "$dest"
}

download "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz" \
    "$BUILD_DIR/ffmpeg-${FFMPEG_VERSION}.tar.xz"

download "https://gstreamer.freedesktop.org/src/gstreamer/gstreamer-${GST_VERSION}.tar.xz" \
    "$BUILD_DIR/gstreamer-${GST_VERSION}.tar.xz"

download "https://gstreamer.freedesktop.org/src/gst-plugins-base/gst-plugins-base-${GST_VERSION}.tar.xz" \
    "$BUILD_DIR/gst-plugins-base-${GST_VERSION}.tar.xz"

download "https://gstreamer.freedesktop.org/src/gst-libav/gst-libav-${GST_VERSION}.tar.xz" \
    "$BUILD_DIR/gst-libav-${GST_VERSION}.tar.xz"

ok "All sources downloaded"

# ─── Extract sources ─────────────────────────────────────────────────────────

step "Extracting sources"

for tarball in "$BUILD_DIR"/*.tar.xz; do
    name=$(basename "$tarball" .tar.xz)
    if [[ ! -d "$BUILD_DIR/$name" ]]; then
        info "Extracting $name..."
        tar xf "$tarball" -C "$BUILD_DIR"
    fi
done

ok "All sources extracted"

# ─── Build FFmpeg (x86_64) ───────────────────────────────────────────────────

step "Building FFmpeg ${FFMPEG_VERSION} (x86_64)"

FFMPEG_SRC="$BUILD_DIR/ffmpeg-${FFMPEG_VERSION}"
FFMPEG_INSTALL="$BUILD_DIR/ffmpeg-install"

if [[ -f "$FFMPEG_INSTALL/lib/libavcodec.61.dylib" ]]; then
    info "FFmpeg already built, skipping"
else
    cd "$FFMPEG_SRC"

    info "Configuring FFmpeg..."
    # Build only the components we need: decoders for WMV, WMA, VC-1, etc.
    # Disable everything else to keep the build small and fast.
    arch -x86_64 ./configure \
        --prefix="$FFMPEG_INSTALL" \
        --arch=x86_64 \
        --cc="clang -arch x86_64" \
        --enable-shared \
        --disable-static \
        --disable-programs \
        --disable-doc \
        --disable-debug \
        --disable-network \
        --disable-autodetect \
        --enable-videotoolbox \
        --enable-audiotoolbox \
        --disable-encoders \
        --disable-muxers \
        --disable-devices \
        --disable-filters \
        --disable-bsfs \
        --disable-protocols \
        --disable-demuxers \
        --disable-parsers \
        --disable-decoders \
        --enable-decoder=wmv1,wmv2,wmv3,wmv3image,vc1,vc1image \
        --enable-decoder=wmav1,wmav2,wmalossless,wmapro,wmavoice \
        --enable-decoder=msmpeg4v1,msmpeg4v2,msmpeg4v3,msvideo1 \
        --enable-decoder=h264,hevc,mpeg2video,mpeg4,vp8,vp9,av1 \
        --enable-decoder=aac,mp3,mp2,ac3,eac3,flac,vorbis,opus,pcm_s16le \
        --enable-demuxer=asf,avi,matroska,mov,mp3,flac,wav,ogg \
        --enable-parser=h264,hevc,mpeg4video,mpegaudio,mpegvideo,vc1,vp8,vp9,av1 \
        --enable-protocol=file \
        --extra-cflags="-O2" \
        --quiet \
        2>&1 | tail -5

    info "Compiling FFmpeg (this may take a few minutes)..."
    make -j"$(sysctl -n hw.ncpu)" -s
    make install -s

    ok "FFmpeg built successfully"
fi

# Fix FFmpeg install names in the install directory to use @rpath/.
# This ensures the linker records @rpath/ references when linking gst-libav.
step "Fixing FFmpeg install names (install directory)"
for lib in libavcodec.61 libavformat.61 libavutil.59 libswresample.5 libswscale.8; do
    dylib=$(ls "$FFMPEG_INSTALL/lib/${lib}."*.*".dylib" 2>/dev/null | head -1)
    [[ -z "$dylib" ]] && continue
    install_name_tool -id "@rpath/${lib}.dylib" "$dylib" 2>/dev/null || true
    for ref in $(otool -L "$dylib" | awk '/^\t/{print $1}'); do
        case "$ref" in
            "${FFMPEG_INSTALL}"/*)
                install_name_tool -change "$ref" "@rpath/$(basename "$ref")" "$dylib"
                ;;
        esac
    done
    install_name_tool -add_rpath "@loader_path" "$dylib" 2>/dev/null || true
done
ok "FFmpeg install names fixed (install directory)"

# ─── Generate required headers ───────────────────────────────────────────────

step "Generating build headers"

GST_SRC="$BUILD_DIR/gstreamer-${GST_VERSION}"
GST_BASE_SRC="$BUILD_DIR/gst-plugins-base-${GST_VERSION}"
GST_LIBAV_SRC="$BUILD_DIR/gst-libav-${GST_VERSION}"

# GStreamer requires several generated headers that are normally created by meson.
# GLib headers come pre-built from Homebrew. We only need to generate GStreamer headers.

# gstversion.h — GStreamer version macros (must match CrossOver's version)
cat > "$GST_SRC/gst/gstversion.h" << ENDOFHEADER
#ifndef __GST_VERSION_H__
#define __GST_VERSION_H__
#include <glib.h>
G_BEGIN_DECLS
#define GST_VERSION_MAJOR (1)
#define GST_VERSION_MINOR (24)
#define GST_VERSION_MICRO (4)
#define GST_VERSION_NANO (0)
#define GST_CHECK_VERSION(major,minor,micro) \\
    (GST_VERSION_MAJOR > (major) || \\
     (GST_VERSION_MAJOR == (major) && GST_VERSION_MINOR > (minor)) || \\
     (GST_VERSION_MAJOR == (major) && GST_VERSION_MINOR == (minor) && \\
      GST_VERSION_MICRO >= (micro)))
G_END_DECLS
#endif
ENDOFHEADER

# gstconfig.h — visibility macros and padding
cat > "$GST_SRC/gst/gstconfig.h" << 'ENDOFHEADER'
#ifndef __GST_CONFIG_H__
#define __GST_CONFIG_H__
#include <glib.h>
#if __GNUC__ >= 4
#  define _GST_EXPORT __attribute__((visibility("default")))
#else
#  define _GST_EXPORT
#endif
#define _GST_IMPORT
#define GST_API_EXPORT _GST_EXPORT extern
#define GST_API_IMPORT _GST_IMPORT extern
#ifdef BUILDING_GST
#  define GST_API GST_API_EXPORT
#else
#  define GST_API GST_API_IMPORT
#endif
#define GST_PLUGIN_EXPORT _GST_EXPORT
#ifdef GST_EXPORTS
#  define GST_EXPORT GST_API_EXPORT
#else
#  define GST_EXPORT GST_API_IMPORT
#endif
#define GST_DEPRECATED GST_API
#define GST_DEPRECATED_FOR(f) GST_API
#define GST_PADDING 4
#define GST_PADDING_INIT { NULL }
#define GST_PADDING_LARGE 20
#endif
ENDOFHEADER

# gstenumtypes.h — minimal stub (gst-libav doesn't reference these directly)
cat > "$GST_SRC/gst/gstenumtypes.h" << 'ENDOFHEADER'
#pragma once
#include <glib-object.h>
#include <gst/gstconfig.h>
G_BEGIN_DECLS
/* Minimal stub — actual GType registrations live in libgstreamer-1.0.dylib */
G_END_DECLS
ENDOFHEADER

# gstpluginsbaseversion.h
cat > "$GST_BASE_SRC/gst-libs/gst/pbutils/gstpluginsbaseversion.h" << ENDOFHEADER
#ifndef __GST_PLUGINS_BASE_VERSION_H__
#define __GST_PLUGINS_BASE_VERSION_H__
#include <glib.h>
G_BEGIN_DECLS
#define GST_PLUGINS_BASE_VERSION_MAJOR (1)
#define GST_PLUGINS_BASE_VERSION_MINOR (24)
#define GST_PLUGINS_BASE_VERSION_MICRO (4)
#define GST_PLUGINS_BASE_VERSION_NANO (0)
G_END_DECLS
#endif
ENDOFHEADER

# audio-enumtypes.h, video-enumtypes.h, pbutils-enumtypes.h — minimal stubs
for subdir in audio video; do
    cat > "$GST_BASE_SRC/gst-libs/gst/$subdir/${subdir}-enumtypes.h" << ENDOFHEADER
#pragma once
#include <glib-object.h>
#include <gst/gstconfig.h>
G_BEGIN_DECLS
/* Minimal stub — actual implementations are in CrossOver's libgst${subdir}-1.0 */
G_END_DECLS
ENDOFHEADER
done

cat > "$GST_BASE_SRC/gst-libs/gst/pbutils/pbutils-enumtypes.h" << 'ENDOFHEADER'
#pragma once
#include <glib-object.h>
#include <gst/gstconfig.h>
G_BEGIN_DECLS
G_END_DECLS
ENDOFHEADER

# config.h for gst-libav
cat > "$BUILD_DIR/config.h" << ENDOFHEADER
#define GST_LICENSE "LGPL"
#define GST_PACKAGE_NAME "GStreamer libav Plugin"
#define GST_PACKAGE_ORIGIN "https://gstreamer.freedesktop.org"
#define PACKAGE "gst-libav"
#define VERSION "${GST_VERSION}"
#define GST_API_VERSION "1.0"
#define HAVE_UNISTD_H 1
#define LIBAV_SOURCE "local"
ENDOFHEADER

ok "All headers generated"

# ─── Compile gst-libav ───────────────────────────────────────────────────────

step "Compiling gst-libav plugin"

OBJDIR="$BUILD_DIR/obj"
mkdir -p "$OBJDIR"

# Common compiler flags — use Homebrew GLib headers + GStreamer 1.24.4 source headers
CFLAGS_COMMON=(
    -arch x86_64
    -O2 -fPIC -w
    -I"$GLIB_INC"
    -I"$GLIB_LIBINC"
    -I"$GST_SRC/gst"
    -I"$GST_SRC"
    -I"$GST_SRC/libs"
    -I"$GST_BASE_SRC/gst-libs"
    -I"$FFMPEG_INSTALL/include"
    -I"$GST_LIBAV_SRC/ext/libav"
    -I"$BUILD_DIR"
    -DHAVE_CONFIG_H
    -DPACKAGE_VERSION=\""$GST_VERSION"\"
)

# Core source files (skip deinterlace/vidcmp which need libavfilter,
# and demux/mux/protocol which we don't need)
CORE_SOURCES=(
    gstav.c gstavauddec.c gstavaudenc.c gstavcfg.c
    gstavcodecmap.c gstavutils.c gstavviddec.c gstavvidenc.c
)

# Compile each source file
for src in "${CORE_SOURCES[@]}"; do
    info "  Compiling $src"
    clang -c "${CFLAGS_COMMON[@]}" \
        "$GST_LIBAV_SRC/ext/libav/$src" \
        -o "$OBJDIR/${src%.c}.o"
done

# Stubs for registration functions we excluded
info "  Compiling stubs"
cat > "$BUILD_DIR/gstav_stubs.c" << 'EOF'
#include <gst/gst.h>
gboolean gst_ffmpegdemux_register(GstPlugin *p) { return TRUE; }
gboolean gst_ffmpegmux_register(GstPlugin *p) { return TRUE; }
gboolean gst_ffmpegdeinterlace_register(GstPlugin *p) { return TRUE; }
gboolean gst_ffmpegvidcmp_register(GstPlugin *p) { return TRUE; }
EOF
clang -c "${CFLAGS_COMMON[@]}" "$BUILD_DIR/gstav_stubs.c" -o "$OBJDIR/gstav_stubs.o"

# GLib 2.80+ compatibility shim (CrossOver ships GLib 2.78 which lacks
# g_once_init_enter_pointer / g_once_init_leave_pointer)
info "  Compiling GLib compat shim"
cat > "$BUILD_DIR/glib_compat.c" << 'EOF'
typedef int gboolean;
typedef void* gpointer;
typedef unsigned long gsize;
extern gboolean g_once_init_enter(volatile gsize *location);
extern void g_once_init_leave(volatile gsize *location, gsize result);
gboolean g_once_init_enter_pointer(void *location) {
    return g_once_init_enter((volatile gsize *)location);
}
void g_once_init_leave_pointer(void *location, gpointer result) {
    g_once_init_leave((volatile gsize *)location, (gsize)result);
}
EOF
clang -arch x86_64 -c -O2 -fPIC -w "$BUILD_DIR/glib_compat.c" -o "$OBJDIR/glib_compat.o"

ok "All source files compiled"

# ─── Link shared library ─────────────────────────────────────────────────────

step "Linking libgstlibav.dylib"

clang -arch x86_64 -shared \
    -o "$OBJDIR/libgstlibav.dylib" \
    "$OBJDIR"/*.o \
    -L"$CX_LIB64" \
    -lgstreamer-1.0 -lgstbase-1.0 -lgstaudio-1.0 -lgstvideo-1.0 -lgstpbutils-1.0 \
    -lglib-2.0 -lgobject-2.0 \
    -L"$FFMPEG_INSTALL/lib" \
    -lavcodec -lavformat -lavutil -lswresample -lswscale \
    -install_name "@rpath/libgstlibav.dylib"

ok "libgstlibav.dylib linked ($(du -h "$OBJDIR/libgstlibav.dylib" | cut -f1 | xargs))"

# ─── Install into CrossOver ──────────────────────────────────────────────────

step "Installing into CrossOver"

# Copy FFmpeg dylibs
FFMPEG_LIBS=(
    "libavcodec.61"
    "libavformat.61"
    "libavutil.59"
    "libswresample.5"
    "libswscale.8"
)

for lib in "${FFMPEG_LIBS[@]}"; do
    # Find the full versioned filename
    full=$(ls "$FFMPEG_INSTALL/lib/${lib}."*.*".dylib" 2>/dev/null | head -1)
    if [[ -z "$full" ]]; then
        err "Could not find $lib in FFmpeg build"
        exit 1
    fi
    fullname=$(basename "$full")
    shortname="${lib}.dylib"

    info "  Installing $fullname"
    cp "$full" "$CX_LIB64/$fullname"

    # Create version symlink
    ln -sf "$fullname" "$CX_LIB64/$shortname"
done

# Fix FFmpeg install names on the FINAL copies in CrossOver.
# This is the definitive fix — operating on the actual installed files
# ensures no copy/hardlink quirks can undo the changes.
info "  Fixing FFmpeg install names in CrossOver"
for lib in "${FFMPEG_LIBS[@]}"; do
    dest=$(ls "$CX_LIB64/${lib}."*.*".dylib" 2>/dev/null | head -1)
    [[ -z "$dest" ]] && continue
    install_name_tool -id "@rpath/${lib}.dylib" "$dest" 2>/dev/null || true
    for ref in $(otool -L "$dest" | awk '/^\t/{print $1}'); do
        case "$ref" in
            "${FFMPEG_INSTALL}"/*)
                install_name_tool -change "$ref" "@rpath/$(basename "$ref")" "$dest"
                ;;
        esac
    done
    install_name_tool -add_rpath "@loader_path" "$dest" 2>/dev/null || true
done
ok "FFmpeg install names fixed in CrossOver"

# Install libgstlibav.dylib
info "  Installing libgstlibav.dylib"

# Fix GStreamer/GLib references (CrossOver builds with /opt/cxoffice prefix)
while IFS= read -r old_path; do
    [[ -z "$old_path" ]] && continue
    libname=$(basename "$old_path")
    install_name_tool -change "$old_path" "@rpath/$libname" "$OBJDIR/libgstlibav.dylib"
done < <(otool -L "$OBJDIR/libgstlibav.dylib" | grep $'^\t' | grep '/opt/cxoffice' | awk '{print $1}')

# Add rpath: plugins are in lib64/gstreamer-1.0/, libs are in lib64/
install_name_tool -add_rpath "@loader_path/../" "$OBJDIR/libgstlibav.dylib"

# Copy to plugin directory
cp "$OBJDIR/libgstlibav.dylib" "$CX_PLUGINS/libgstlibav.dylib"

ok "Plugin installed to $CX_PLUGINS/"

# ─── Clear GStreamer registry cache ──────────────────────────────────────────

step "Clearing GStreamer registry cache"

GST_CACHE="$HOME/Library/Application Support/CrossOver/gstreamer-1.0-registry.x86_64.bin"
if [[ -f "$GST_CACHE" ]]; then
    rm -f "$GST_CACHE"
    ok "Registry cache cleared (will be rebuilt on next launch)"
else
    info "No registry cache found (will be built on first launch)"
fi

# ─── Verify installation ─────────────────────────────────────────────────────

step "Verifying installation"

# Quick dlopen test
cat > "$BUILD_DIR/verify.c" << 'EOF'
#include <dlfcn.h>
#include <stdio.h>
int main() {
    void *h = dlopen(PLUGIN_PATH, RTLD_NOW);
    if (!h) { printf("FAIL: %s\n", dlerror()); return 1; }
    void *s = dlsym(h, "gst_plugin_libav_get_desc");
    if (!s) { printf("FAIL: plugin descriptor not found\n"); dlclose(h); return 1; }
    printf("OK\n");
    dlclose(h);
    return 0;
}
EOF

clang -arch x86_64 -DPLUGIN_PATH="\"$CX_PLUGINS/libgstlibav.dylib\"" \
    "$BUILD_DIR/verify.c" -o "$BUILD_DIR/verify" -ldl 2>/dev/null

VERIFY_RESULT=$(arch -x86_64 "$BUILD_DIR/verify" 2>&1)
if [[ "$VERIFY_RESULT" == "OK" ]]; then
    ok "Plugin loads and registers correctly"
else
    err "Plugin verification failed: $VERIFY_RESULT"
    err "The plugin may not work. Check the build output above for errors."
    exit 1
fi

# ─── Done ─────────────────────────────────────────────────────────────────────

echo ""
echo -e "${GREEN}${BOLD}Installation complete!${NC}"
echo ""
echo "The following files were installed into CrossOver:"
echo "  $CX_PLUGINS/libgstlibav.dylib"
for lib in "${FFMPEG_LIBS[@]}"; do
    full=$(ls "$CX_LIB64/${lib}."*.*".dylib" 2>/dev/null | head -1)
    [[ -n "$full" ]] && echo "  $full"
done
echo ""
echo "Games with WMV/WMA/VC-1 video cutscenes should now play correctly."
echo "If a game was already running, restart it for changes to take effect."
echo ""
echo -e "${YELLOW}Note:${NC} CrossOver updates may overwrite these files."
echo "Re-run this script after updating CrossOver if video playback breaks."
