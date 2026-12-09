#!/bin/sh
# Checks a shaped window on screen and what its picture costs the Mac application's main thread
# (WindowsTests/graphics/shape.c, Wine patch 0057, #119). Captures the test program's own window by its window
# number and samples its quarters: the top right one must be see-through for a window with a region or a colour
# key, and red again once a region has been taken away. Then the program repaints the window and times
# GetCursorPos, which waits for the main thread: with the shape applied to every picture in software it waited
# 1.5 to 4.3 milliseconds on average.
# Needs Screen Recording permission for the terminal and a GUI session. A 1400x800 red window is on screen for
# about ten seconds per mode.
#
#   WindowsTests/graphics/shape.sh            # region, key, plain and unshaped
#   WindowsTests/graphics/shape.sh region     # one of them
set -u
cd "$(dirname "$0")/../.."
WindowsTests/graphics/build.sh >/dev/null || exit 1   # never test an executable left from an earlier build
CLI="$(swift build --build-system native --show-bin-path 2>/dev/null)/harbor-cli"
OUT=build/WindowsTests/graphics/shape
BOTTLE="shape-test-$$"
mkdir -p "$OUT"
RUN=""
cleanup() { [ -z "$RUN" ] || kill "$RUN" 2>/dev/null; "$CLI" stop "$BOTTLE" 2>/dev/null; rm -rf "$HOME/Library/Application Support/Harbor/Bottles/$BOTTLE"; }
trap cleanup EXIT; trap 'exit 130' INT TERM HUP
"$CLI" create "$BOTTLE" --mac-files >/dev/null || exit 1
# A new bottle's first start can take longer than the wait for READY below: have it behind us.
"$CLI" run "$BOTTLE" cmd /c exit >/dev/null 2>&1 || exit 1
"$CLI" stop "$BOTTLE" 2>/dev/null
status=0
for mode in ${1:-region key plain unshaped}; do
  log="$OUT/$mode.log"; : > "$log"
  "$CLI" run "$BOTTLE" "$PWD/build/WindowsTests/graphics/shape.exe" "$mode" > "$log" 2>/dev/null &
  RUN=$!
  i=0; while [ $i -lt 60 ] && ! grep -q '^READY' "$log"; do sleep 0.5; i=$((i+1)); done
  grep -q '^READY' "$log" || { echo "FAIL $mode: the program never painted its window: $(grep '^FAIL' "$log" | head -1)"; status=1; kill $RUN 2>/dev/null; RUN=""; "$CLI" stop "$BOTTLE"; continue; }
  sleep 1.5
  # --all: the window may be on another Space than the one in front (a fullscreen app, say).
  id=$(swift WindowsTests/tools/windows.swift wine --all 2>/dev/null | grep 'Harbor shape test' | head -1 | cut -d' ' -f1)
  [ -n "$id" ] || { echo "FAIL $mode: the program's window wasn't found"; status=1; kill $RUN 2>/dev/null; RUN=""; "$CLI" stop "$BOTTLE"; continue; }
  screencapture -x -o -l "$id" "$OUT/$mode.png"
  sips -s format bmp "$OUT/$mode.png" --out "$OUT/$mode.bmp" >/dev/null 2>&1
  i=0; while [ $i -lt 30 ] && ! grep -q '^CURSOR' "$log"; do sleep 0.5; i=$((i+1)); done
  python3 - "$OUT/$mode.bmp" "$mode" "$(grep '^CURSOR' "$log")" <<'PY' || status=1
import struct, sys
data = open(sys.argv[1], 'rb').read(); mode = sys.argv[2]; cursor = sys.argv[3].split()
off = struct.unpack('<I', data[10:14])[0]; w, h = struct.unpack('<ii', data[18:26]); bpp = struct.unpack('<H', data[28:30])[0] // 8
top_down = h < 0; h = abs(h); row = (w * bpp + 3) // 4 * 4
def at(fx, fy):   # a place as fractions of the window -> (r, g, b, a); a is 255 where the image has no alpha
    px, py = int(fx * w), int(fy * h)
    line = py if top_down else h - 1 - py
    p = data[off + line * row + px * bpp: off + line * row + px * bpp + bpp]
    return (p[2], p[1], p[0], p[3] if bpp == 4 else 255)
def red(c): return c[3] > 215 and c[0] > 200 and c[1] < 90 and c[2] < 90
def clear(c): return c[3] < 40 if bpp == 4 else not red(c)
shaped = mode in ('region', 'key')
quarters = {'top left': at(.25, .25), 'top right': at(.75, .25), 'bottom left': at(.25, .75), 'bottom right': at(.75, .75)}
# Just inside and just outside the see-through quarter: a shape that is shifted or scaled shows here first.
edges = {'left of it': at(.48, .25), 'in its left edge': at(.52, .25), 'in its bottom edge': at(.75, .47), 'below it': at(.75, .53)}
ok = all((clear(c) if shaped and name == 'top right' else red(c)) for name, c in quarters.items()) and \
     all((clear(c) if shaped and name.startswith('in ') else red(c)) for name, c in edges.items())
print("%s %s on screen: %s (expected red%s)" % ("PASS" if ok else "FAIL", mode,
      ", ".join("%s %s" % q for q in list(quarters.items()) + list(edges.items())),
      ", top right quarter see-through up to its edges" if shaped else ""))
# 1 ms: measured under 0.05 ms with patch 0057 and 1.5 to 4.3 ms without it.
fast = len(cursor) == 4 and float(cursor[1]) < 1.0
print("%s %s main thread: GetCursorPos took %s ms on average, %s ms at most, over %s frames (expected under 1 ms on average)" %
      (("PASS" if fast else "FAIL", mode) + (tuple(cursor[1:]) if len(cursor) == 4 else ("?", "?", "?"))))
sys.exit(0 if ok and fast else 1)
PY
  kill $RUN 2>/dev/null; RUN=""; "$CLI" stop "$BOTTLE"
done
echo "images: $OUT"
exit $status
