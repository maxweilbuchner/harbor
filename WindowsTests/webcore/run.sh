#!/bin/sh
# Regression test for Wine's stand-in for the Windows account broker (webcore.c, #97) in a throwaway bottle on the
# current runtime (HARBOR_WINE_ROOT to pick another), with helper.sh in place of harbor-signin: no account, no
# network, no window. Exit 0 = pass.
set -u
cd "$(dirname "$0")/../.."
. scripts/versions.env
CC="build/toolchain/llvm-mingw-$LLVM_MINGW_VERSION-ucrt-macos-universal/bin/x86_64-w64-mingw32-clang"
mkdir -p build/WindowsTests/webcore
"$CC" -O2 -Wall -Wno-deprecated-non-prototype -Wno-incompatible-function-pointer-types -o build/WindowsTests/webcore/webcore.exe WindowsTests/webcore/webcore.c -lruntimeobject -lole32 || exit 1
CLI="$(swift build --build-system native --show-bin-path 2>/dev/null)/harbor-cli"
BOTTLE="webcore-test-$$"
# The throwaway bottle goes however the run ends, an interruption included.
cleanup() { "$CLI" stop "$BOTTLE" 2>/dev/null; rm -rf "$HOME/Library/Application Support/Harbor/Bottles/$BOTTLE"; }
trap cleanup EXIT; trap 'exit 130' INT TERM HUP
"$CLI" create "$BOTTLE" --mac-files >/dev/null || exit 1
status=0
# The program's own exit status counts as well as its lines (a pipe into grep would report grep's): one that
# prints PASS and then crashes has failed, and so has one that printed fewer results than it has checks.
round() { # $1 = the helper, $2 = how many checks, $3... = arguments
    helper=$1; want=$2; shift 2
    all=$(HARBOR_SIGNIN="$helper" "$CLI" run "$BOTTLE" "$PWD/build/WindowsTests/webcore/webcore.exe" "$@" 2>/dev/null); rc=$?
    out=$(printf '%s\n' "$all" | grep -E '^(PASS|FAIL)')
    printf '%s\n' "$out"
    printf '%s\n' "$out" | grep -q '^FAIL' && { printf '%s\n' "$all" | grep '^  '; status=1; }
    passed=$(printf '%s\n' "$out" | grep -c '^PASS')
    [ "$passed" -eq "$want" ] || { echo "FAIL: $passed of $want checks passed"; status=1; }
    [ $rc -eq 0 ] || { echo "FAIL: webcore.exe $* ended with status $rc"; status=1; }
}
round "$PWD/WindowsTests/webcore/helper.sh" 13
round /nonexistent/harbor-signin 6 nohelper
exit $status
