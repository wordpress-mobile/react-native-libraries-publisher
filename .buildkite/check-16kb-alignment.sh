#!/bin/bash

# Fails unless Google's alignment check passes for every native library in a folder, and every
# library's RELRO range ends inside the library.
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

# Google's check doesn't look at RELRO, the range the loader makes read-only once a library is
# loaded. Android 14 and earlier refuse to load a library whose RELRO range ends past its last
# 4 KB page. Linkers older than LLD 18 produce one when given `-z common-page-size=16384`.
PAST_THE_END=0
while read -r library; do
    LOAD_END=0
    RELRO_END=0
    while read -r type _ _ _ address _ && read -r _ _ _ size _; do
        end=$((address + size))
        if [ "$type" = "RELRO" ]; then
            RELRO_END=$end
        elif [ "$end" -gt "$LOAD_END" ]; then
            LOAD_END=$end
        fi
    done < <(objdump -p "$library" | grep -A 1 -E "^ +(LOAD|RELRO) off" | grep -v "^--")
    if [ $(((RELRO_END + 4095) / 4096)) -gt $(((LOAD_END + 4095) / 4096)) ]; then
        echo "$library: the RELRO range ends past the library's last 4 KB page."
        PAST_THE_END=$((PAST_THE_END + 1))
    fi
done < <(find "$LIBRARIES" -type f -name "*.so")
if [ "$PAST_THE_END" -ne 0 ]; then
    echo "$PAST_THE_END libraries would not load on Android 14 and earlier."
    exit 1
fi
echo "Every library's RELRO range ends inside the library."
