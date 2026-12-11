#!/bin/bash
# OCR test: the real dialog gives its code, the other two are ignored.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN=CodeFiller.app/Contents/MacOS/CodeFiller
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

swiftc tests/make_dialog.swift -o "$TMP/make_dialog"
"$TMP/make_dialog" "$TMP"

fail=0
check() {  # image, expected "has phrase", expected code
  out=$("$BIN" --test "$TMP/$1")
  phrase=$(echo "$out" | awk -F': ' '/^has phrase/{print $2}')
  code=$(echo "$out" | awk -F': ' '/^code/{print $2}')
  # The app only acts when the phrase is present AND there's a 6-digit code.
  acts=no; [ "$phrase" = true ] && [ "$code" != none ] && acts=$code
  if [ "$acts" = "$2" ]; then echo "ok   $1 -> $acts"; else echo "FAIL $1 -> $acts (want $2)"; fail=1; fi
}
check dialog.png 499645
check eight-digits.png no
check decoy.png no
exit $fail
