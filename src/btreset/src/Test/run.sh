#!/bin/sh
# Build and run the host test for the pure HCI logic.
# Usage: Test/run.sh [path to MdePkg]   (default: ../../../ocb/OpenCorePkg/UDK/MdePkg)
set -e
cd "$(dirname "$0")"
MDE="${1:-../../../ocb/OpenCorePkg/UDK/MdePkg}"
clang -std=c11 -Wall -Wextra -Werror -Wno-macro-redefined -fshort-wchar -fsanitize=address,undefined \
  -I"$MDE/Include" -I"$MDE/Include/X64" \
  TestHci.c ../IntelBtHci.c -o "${TMPDIR:-/tmp}/IbtTestHci"
"${TMPDIR:-/tmp}/IbtTestHci"
