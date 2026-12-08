#!/bin/bash

# Fails unless Google's alignment check passes for every native library in a folder.
# The folder must hold 64-bit libraries only: Google's check reports 32-bit ones as unaligned too,
# although Google Play does not require those to be aligned.

set -euo pipefail

LIBRARIES="$1"

# The script that https://developer.android.com/guide/practices/page-sizes tells developers to run.
COMMIT="fc2494a2abd7ab21774d03deb09c1362bbb0bba8"
CHECK="$(mktemp -d)/check_elf_alignment.sh"
curl --fail --silent --show-error --location --retry 5 \
    "https://android.googlesource.com/platform/system/extras/+/$COMMIT/tools/check_elf_alignment.sh?format=TEXT" \
    | base64 --decode > "$CHECK"
test "$(sha256sum < "$CHECK" | cut -d" " -f1)" = "c0930b897d70233c0d37ff85f5a22bf049a20a81a2754b323552be7e73c7d298"

if ! command -v objdump > /dev/null; then
    apt-get update
    apt-get install --yes binutils
fi

REPORT="$(bash "$CHECK" "$LIBRARIES")"
echo "$REPORT"

# Google's check exits 0 whatever it finds, and skips a file it does not recognise as a library.
EXPECTED="$(find "$LIBRARIES" -type f -name "*.so" | wc -l | tr -d " ")"
VERDICTS="$(grep --count "ALIGNED" <<< "$REPORT" || true)"
UNALIGNED="$(grep --count "UNALIGNED" <<< "$REPORT" || true)"
if [ "$EXPECTED" -eq 0 ] || [ "$VERDICTS" -ne "$EXPECTED" ] || [ "$UNALIGNED" -ne 0 ]; then
    echo "Expected $EXPECTED aligned libraries. Google's check judged $VERDICTS and found $UNALIGNED unaligned."
    exit 1
fi
echo "All $EXPECTED libraries are aligned for 16 KB pages."
