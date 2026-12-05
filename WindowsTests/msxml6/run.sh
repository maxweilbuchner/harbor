#!/bin/sh
# The MSXML 6 component (#111) in a throwaway bottle on the current runtime, with Microsoft's real package: it
# installs, Wine then loads Microsoft's msxml6.dll (64- and 32-bit), a second install does nothing, and Wine's
# own update of the prefix leaves it in place. Needs the network unless the package is in Harbor's cache.
#   WindowsTests/msxml6/run.sh
set -u
cd "$(dirname "$0")/../.."
CLI="$(swift build --build-system native --show-bin-path 2>/dev/null)/harbor-cli"
BOTTLE="msxml6-test-$$"
ROOT="$HOME/Library/Application Support/Harbor/Bottles/$BOTTLE"
cleanup() { "$CLI" stop "$BOTTLE" 2>/dev/null; rm -rf "$ROOT"; }
trap cleanup EXIT; trap 'exit 130' INT TERM HUP
status=0
no() { echo "FAIL: $*"; status=1; }
state() { "$CLI" components "$BOTTLE" | awk -F'\t' '$1 == "msxml6" { print $2 }'; }
# Which msxml6.dll Wine loads for a 64-bit and for a 32-bit program (regsvr32 of each kind loads it).
loaded() {
  for DIR in system32 syswow64; do
    OUT=$(WINEDEBUG=+loaddll "$CLI" run "$BOTTLE" "C:\\windows\\$DIR\\regsvr32.exe" /s msxml6.dll 2>&1)
    LINES=$(printf '%s\n' "$OUT" | grep -i 'msxml6\.dll')
    printf '%s\n' "$LINES" | grep -q ': native' || no "$1: $DIR loads ${LINES:-no msxml6.dll}"
    printf '%s\n' "$LINES" | grep -q ': builtin' && no "$1: $DIR also loads Wine's: $LINES"
  done
}

"$CLI" create "$BOTTLE" >/dev/null || exit 1
[ "$(state)" = "-" ] || no "a new bottle reports msxml6 as $(state)"
OUT=$("$CLI" install-component "$BOTTLE" msxml6 2>&1) || no "install: $OUT"
[ "$(state)" = "installed" ] || no "after the install msxml6 is $(state)"
for FILE in system32/msxml6.dll system32/msxml6r.dll syswow64/msxml6.dll syswow64/msxml6r.dll; do
  [ -f "$ROOT/prefix/drive_c/windows/$FILE" ] || no "no $FILE"
done
"$CLI" run "$BOTTLE" reg query 'HKCU\Software\Wine' /v Version | grep -q 'REG_SZ    win10' || no "the bottle's Windows version wasn't put back"
loaded "after the install"

BEFORE=$(stat -f %m "$ROOT/prefix/drive_c/windows/system32/msxml6.dll")
OUT=$("$CLI" install-component "$BOTTLE" msxml6 2>&1) || no "second install: $OUT"
case "$OUT" in *"already installed"*) ;; *) no "the second install ran: $OUT" ;; esac
[ "$(stat -f %m "$ROOT/prefix/drive_c/windows/system32/msxml6.dll")" = "$BEFORE" ] || no "the second install replaced the file"

"$CLI" stop "$BOTTLE"
"$CLI" run "$BOTTLE" wineboot -u >/dev/null 2>&1 || no "wineboot -u"
[ "$(state)" = "installed" ] || no "after wineboot -u msxml6 is $(state)"
loaded "after wineboot -u"

[ $status -eq 0 ] && echo "PASS msxml6: installed, native in system32 and syswow64, second install skipped, kept through wineboot -u"
exit $status
