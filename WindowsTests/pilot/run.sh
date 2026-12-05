#!/bin/sh
# A pilot (#106, #107) on the current runtime, through harbor-cli: `pilot check` on a valid file and on one file
# per rule, `pilot apply` into a new bottle with the installer fixture of WindowsTests/installer, then
# `pilot status` and `pilot repair` after a value was deleted by hand and after Wine updated the prefix.
#   WindowsTests/pilot/run.sh
set -u
cd "$(dirname "$0")/../.."
. scripts/versions.env
CC="build/toolchain/llvm-mingw-$LLVM_MINGW_VERSION-ucrt-macos-universal/bin/x86_64-w64-mingw32-clang"
WORK="$PWD/build/WindowsTests/pilot/$$"
MEDIA="$WORK/media"
NAME="Harbor Pilot Fixture $$"
TARGET="Program Files\\$NAME"
ROOT=""
# The bottle this run's `pilot apply` named goes however the run ends. A failed apply moves its own to the Trash.
cleanup() {
  [ -z "$ROOT" ] || { "$CLI" stop "$(basename "$ROOT")" >/dev/null 2>&1; rm -rf "$ROOT"; }
  rm -rf "$WORK"
}
trap cleanup EXIT; trap 'exit 130' INT TERM HUP
status=0
no() { echo "FAIL: $*"; status=1; }

mkdir -p "$MEDIA/Redist"
"$CC" -O2 -Wall -mwindows -o "$MEDIA/setup.exe" WindowsTests/installer/setup.c || exit 1
cp Tests/HarborKitTests/Fixtures/app64.exe "$MEDIA/data-01.bin"
printf 'C:\\%s\n' "$TARGET" > "$MEDIA/target.txt"
: > "$MEDIA/Redist/marker"
printf '%s' "$$" > "$MEDIA/run.txt"
CLI="$(swift build --build-system native --show-bin-path 2>/dev/null)/harbor-cli"

# The valid pilot, and the same with one rule broken each (name, what the message must say).
python3 - "$WORK" "$NAME" "$TARGET" <<'PY' || exit 1
import copy, json, sys
work, name, target = sys.argv[1:]
pilot = {
    "format": 1, "id": "harbor-pilot-fixture", "name": name, "revision": 2,
    "windowsVersion": "win10",
    "overrides": {"riched20": "native,builtin", "gdiplus": "disabled"},
    "registry": [
        {"key": "HKCU\\Software\\Harbor Pilot Fixture", "name": "Channel", "type": "string", "value": "Current  Channel"},
        {"key": "HKLM\\Software\\Harbor Pilot Fixture\\Graphics", "name": "DisableHardwareAcceleration", "type": "dword", "value": 1},
        {"key": "HKCU\\Software\\Wine\\WineDbg", "name": "ShowCrashDialog", "type": "delete"},
    ],
    "files": [{"path": "odt/fixture.xml", "text": "<Configuration>\n</Configuration>\n"}],
    "programs": {"main": [target + "\\Fixture App.exe"]},
    "verify": [{"file": target.replace("\\", "/") + "/Fixture App.exe"}],
}
download = {"url": "https://example.com/setup.exe", "sha256": "ab" * 32, "size": 1, "saveAs": "odt/setup.exe"}
def variant(file, change):
    p = copy.deepcopy(pilot)
    change(p)
    json.dump(p, open(f"{work}/{file}.json", "w"))
variant("harbor-pilot-fixture", lambda p: None)
variant("misnamed", lambda p: None)
variant("unknown-key", lambda p: p.update(environment={"WINEDEBUG": "+all"}))
variant("http-download", lambda p: p.update(installer={"download": dict(download, url="http://example.com/setup.exe")}))
variant("missing-sha256", lambda p: p.update(installer={"download": {k: v for k, v in download.items() if k != "sha256"}}))
variant("dotdot-path", lambda p: p.update(files=[{"path": "odt/../../escape.txt", "text": ""}]))
variant("run-key", lambda p: p["registry"].append({"key": "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run", "name": "a", "type": "string", "value": "b"}))
variant("overrides-key", lambda p: p["registry"].append({"key": "HKCU\\Software\\Wine\\DllOverrides", "name": "a", "type": "string", "value": "native"}))
variant("unknown-component", lambda p: p.update(components=["msxml9"]))
variant("shell-command", lambda p: p.update(installer={"run": [["cmd", "/c", "echo x"]]}))
variant("format-2", lambda p: p.update(format=2))
PY
"$CLI" pilot check "$WORK/harbor-pilot-fixture.json" || no "the valid pilot was refused"
"$CLI" pilot check "$WORK/misnamed.json" 2>/dev/null && no "a pilot in a file not named after its id was accepted"
while read -r FILE SAYS; do
  OUT=$("$CLI" pilot check "$WORK/$FILE.json" 2>&1) && no "$FILE was accepted"
  case "$OUT" in *"$SAYS"*) ;; *) no "$FILE: expected \"$SAYS\" in: $OUT" ;; esac
done <<LIST
unknown-key Rule 1
http-download Rule 3
missing-sha256 Rule 3
dotdot-path Rule 5
run-key Rule 4
overrides-key Rule 4
unknown-component Rule 2
format-2 Format 2 is not supported
shell-command Rule 6
LIST

OUT=$("$CLI" pilot apply "$WORK/harbor-pilot-fixture.json" --installer "$MEDIA/setup.exe" 2>&1) || { echo "FAIL: pilot apply"; printf '%s\n' "$OUT"; exit 1; }
ROOT=$(printf '%s\n' "$OUT" | awk -F'\t' '/^added /{ print $4 }')
[ -d "$ROOT" ] || { echo "FAIL: no bottle named by: $OUT"; ROOT=""; exit 1; }
BOTTLE=$(basename "$ROOT")
[ "$(cat "$ROOT/prefix/drive_c/Program Files/$NAME/installed-by.txt" 2>/dev/null)" = "$$" ] || no "the installer of this run didn't install into $ROOT"
python3 - "$ROOT" "$NAME" <<'PY' || no "bottle.json or programs.json isn't what the pilot describes"
import json, sys
root, name = sys.argv[1:]
record = json.load(open(f"{root}/bottle.json")).get("pilot")
programs = json.load(open(f"{root}/programs.json"))
programs = programs.get("programs", programs) if isinstance(programs, dict) else programs
paths = [p["windowsPath"] for p in programs]
ok = record == {"id": "harbor-pilot-fixture", "revision": 2} and paths == [f"C:\\Program Files\\{name}\\Fixture App.exe"]
if not ok: print("pilot record:", record, "programs:", paths)
sys.exit(0 if ok else 1)
PY

steps() { "$CLI" pilot "$1" "$BOTTLE" "$WORK/harbor-pilot-fixture.json" 2>&1; }
OUT=$(steps status) || no "status after apply: $OUT"
[ "$(printf '%s\n' "$OUT" | grep -c '^met')" = 7 ] || no "expected 7 steps met after apply: $OUT"

# One value gone by hand: that step alone is unmet, and `repair` puts it back without the installer.
"$CLI" run "$BOTTLE" reg delete 'HKLM\Software\Harbor Pilot Fixture\Graphics' /v DisableHardwareAcceleration /f >/dev/null || no "reg delete"
rm -f "$ROOT/prefix/drive_c/Program Files/$NAME/installed-by.txt"
OUT=$(steps status) && no "status didn't notice the deleted value"
[ "$(printf '%s\n' "$OUT" | grep '^unmet')" = "$(printf 'unmet\tregistry HKLM\\Software\\Harbor Pilot Fixture\\Graphics\\DisableHardwareAcceleration')" ] || no "expected that one step unmet: $OUT"
OUT=$(steps repair) || no "repair: $OUT"
[ "$(printf '%s\n' "$OUT" | grep -c '^restored')" = 1 ] || no "expected one step restored: $OUT"
[ -e "$ROOT/prefix/drive_c/Program Files/$NAME/installed-by.txt" ] && no "repair ran the installer again"
"$CLI" run "$BOTTLE" reg query 'HKLM\Software\Harbor Pilot Fixture\Graphics' /v DisableHardwareAcceleration | grep -q 'REG_DWORD    0x1' || no "the value isn't back in the registry"

# Wine's own update of the prefix leaves the state as the pilot describes it.
"$CLI" stop "$BOTTLE"
"$CLI" run "$BOTTLE" wineboot -u >/dev/null 2>&1 || no "wineboot -u"
OUT=$(steps status) || no "status after wineboot -u: $OUT"

[ $status -eq 0 ] && echo "PASS pilot check (1 valid, 9 refused), apply, status, repair, status after wineboot -u"
exit $status
