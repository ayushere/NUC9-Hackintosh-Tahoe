#!/bin/sh
# Build and run the host test for the pure table logic.
# Usage: Test/run.sh [path to MdePkg]   (default: ../../../UDK/MdePkg)
set -e
cd "$(dirname "$0")"
MDE="${1:-../../../UDK/MdePkg}"
clang -std=c11 -Wall -Wextra -Werror -Wno-macro-redefined -fshort-wchar -fsanitize=address,undefined \
  -I"$MDE/Include" -I"$MDE/Include/X64" \
  TestTable.c ../TurboRatioTable.c -o "${TMPDIR:-/tmp}/TrlTestTable"
"${TMPDIR:-/tmp}/TrlTestTable"
