#!/bin/bash
# Usage: BACKEND=wayland|x11 wayland_smoketest.sh <AppImage> <seconds>
# Runs Bambu Studio inside a headless Weston compositor (software GL) and prints
# diagnostics. Used by .github/workflows/wayland_smoketest.yml.
set -u
APP="$(realpath "$1")"
SECS="${2:-90}"
BACKEND="${BACKEND:-wayland}"
SCALE="${SCALE:-1}"
WORK="$RUNNER_TEMP/smoke-$BACKEND-$SCALE"
rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK"

export HOME="$WORK/home"
export XDG_RUNTIME_DIR="$WORK/run"
# GitHub runners preset these; point them into the throwaway home.
export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share" XDG_CACHE_HOME="$HOME/.cache"
mkdir -p "$HOME/.config/BambuStudio" "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"

# Minimal config so the first-run wizard is skipped and a printer is installed.
cat > "$HOME/.config/BambuStudio/BambuStudio.conf" <<'EOF'
{
    "app": {
        "language": "en_US",
        "region": "Others",
        "dark_color_mode": "1",
        "show_splash_screen": "false",
        "check_stable_update_only": "true"
    },
    "firstguide": {
        "finish": "true",
        "privacyuse": "false"
    },
    "models": [
        { "vendor": "BBL", "model": "Bambu Lab X1 Carbon", "nozzle_diameter": "0.4" }
    ],
    "presets": {
        "machine": "Bambu Lab X1 Carbon 0.4 nozzle",
        "print": "0.20mm Standard @BBL X1C",
        "filaments": [ "Bambu PLA Basic @BBL X1C" ]
    }
}
EOF

WESTON_ARGS=(--backend=headless --renderer=pixman --width=$((1600 * SCALE)) --height=$((1000 * SCALE)) --scale="$SCALE" --socket=wl-smoke --debug --idle-time=0)
[ "$BACKEND" = x11 ] && WESTON_ARGS+=(--xwayland)
weston "${WESTON_ARGS[@]}" > weston.log 2>&1 &
WESTON_PID=$!
sleep 3
export WAYLAND_DISPLAY=wl-smoke

APP_ENV=(GDK_BACKEND="$BACKEND" LIBGL_ALWAYS_SOFTWARE=1 MESA_DEBUG=1 mesa_glthread=false
         BAMBU_STUDIO_PLAIN_LOG=1 BAMBU_STUDIO_GL_DEBUG=1 APPIMAGE_EXTRACT_AND_RUN=1 NO_CLEANUP=1
         SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt)
if [ "$BACKEND" = x11 ]; then
    # Weston starts Xwayland on demand on the first free display.
    APP_ENV+=(DISPLAY=:0)
fi

echo "=== starting app ($BACKEND, scale $SCALE) ==="
# Open a model so the app goes straight to the 3D (Prepare) view.
MODEL="$GITHUB_WORKSPACE/resources/model/Bambu_Cube.stl"
env "${APP_ENV[@]}" "$APP" "$MODEL" > app.log 2>&1 &
APP_PID=$!
sleep "$SECS"

weston-screenshooter > shot.log 2>&1 || true
SHOT=$(ls wayland-screenshot-*.png 2>/dev/null | head -1)

kill "$APP_PID" 2>/dev/null; pkill -f '[s]quashfs-root' 2>/dev/null; pkill -f '[b]in/bambu-studio' 2>/dev/null
sleep 3
kill "$WESTON_PID" 2>/dev/null

echo "::group::weston.log ($BACKEND)"
tail -40 weston.log
echo "::endgroup::"

echo "::group::app stderr, filtered ($BACKEND)"
grep -v 'Gtk-CRITICAL\|^$\|^[0-9]\. \|use_count\|mesa_glthread overridden' app.log | sort | uniq -c | sort -rn | head -80
echo "::endgroup::"

echo "::group::studio log, GL related ($BACKEND)"
LOG=$(ls -t "$HOME"/.config/BambuStudio/log/studio_*.log* 2>/dev/null | head -1)
echo "log file: $LOG"
ls -la "$HOME/.config/BambuStudio" "$HOME/.config/BambuStudio/log" 2>&1 | head -40
if [ -n "$LOG" ]; then
    grep -a -iE 'gl-debug|opengl|glad|shader|egl|framebuffer|render|canvas|error|fail|wizard|post_init|startup\.' "$LOG" \
        | cut -c1-400 | head -400
fi
echo "::endgroup::"

echo "=== screenshot analysis ($BACKEND): ${SHOT:-none} ==="
if [ -n "$SHOT" ]; then
    python3 - "$SHOT" <<'EOF'
import sys, base64, io
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
print("size", im.size)
cols, rows = 8, 5
w, h = im.size
for r in range(rows):
    line = []
    for c in range(cols):
        box = im.crop((c * w // cols, r * h // rows, (c + 1) * w // cols, (r + 1) * h // rows)).resize((1, 1), Image.BOX)
        line.append("#%02x%02x%02x" % box.getpixel((0, 0)))
    print(" ".join(line))
small = im.copy()
small.thumbnail((800, 800))
buf = io.BytesIO()
small.save(buf, "JPEG", quality=70)
data = base64.b64encode(buf.getvalue()).decode()
print("SCREENSHOT-BASE64-BEGIN")
for i in range(0, len(data), 900):
    print("B64:" + data[i:i + 900])
print("SCREENSHOT-BASE64-END")
EOF
fi
exit 0
