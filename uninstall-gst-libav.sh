#!/bin/bash
#
# uninstall-gst-libav.sh — Remove gst-libav and FFmpeg from CrossOver
#
# Reverses the changes made by build-gst-libav.sh.
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }

# Detect CrossOver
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

CX_APP=""
while [[ $# -gt 0 ]]; do
    case $1 in
        --crossover|-c) CX_APP="$2"; shift 2 ;;
        --help|-h)
            echo "Usage: $0 [--crossover /path/to/CrossOver.app]"
            exit 0
            ;;
        *) echo "Unknown argument: $1"; exit 1 ;;
    esac
done

if [[ -z "$CX_APP" ]]; then
    CX_APP=$(detect_crossover) || {
        echo "Could not find CrossOver.app. Specify with --crossover."
        exit 1
    }
fi

CX_LIB64="$CX_APP/Contents/SharedSupport/CrossOver/lib64"
CX_PLUGINS="$CX_LIB64/gstreamer-1.0"

echo -e "${BOLD}Uninstalling gst-libav from CrossOver${NC}"
echo ""

REMOVED=0

# Remove plugin
if [[ -f "$CX_PLUGINS/libgstlibav.dylib" ]]; then
    rm -f "$CX_PLUGINS/libgstlibav.dylib"
    ok "Removed libgstlibav.dylib"
    REMOVED=1
fi

# Remove FFmpeg libraries
FFMPEG_LIBS=(libavcodec libavformat libavutil libswresample libswscale)
for lib in "${FFMPEG_LIBS[@]}"; do
    for f in "$CX_LIB64"/${lib}.*dylib; do
        if [[ -f "$f" || -L "$f" ]]; then
            rm -f "$f"
            ok "Removed $(basename "$f")"
            REMOVED=1
        fi
    done
done

# Clear GStreamer registry cache
GST_CACHE="$HOME/Library/Application Support/CrossOver/gstreamer-1.0-registry.x86_64.bin"
if [[ -f "$GST_CACHE" ]]; then
    rm -f "$GST_CACHE"
    ok "Cleared GStreamer registry cache"
fi

if [[ $REMOVED -eq 0 ]]; then
    warn "Nothing to remove — gst-libav does not appear to be installed."
else
    echo ""
    echo -e "${GREEN}${BOLD}Uninstall complete.${NC}"
    echo "CrossOver has been restored to its original state."
fi
