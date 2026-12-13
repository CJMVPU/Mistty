#!/bin/sh
# Build the complete Swift terminal module without the application or Zig.
# Pass the pinned wuffs-v0.4.c and ucd directory, or use cached source packages.
set -eu
cd "$(dirname "$0")/.."
if [ "$#" = 0 ]; then
    exec python3 Scripts/native_inputs.py --probe
fi
work=$(mktemp -d /tmp/terminal-core.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
if [ "$#" != 2 ] || [ ! -f "$1" ] || [ ! -d "$2" ]; then
    echo 'Pass paths to the pinned wuffs-v0.4.c and the Unicode Character Database.' >&2
    exit 2
fi
digest=$(shasum -a 256 "$1" | cut -d ' ' -f 1)
if [ "$digest" != 1f8039ef82911604c063f6ac2ed57254bdb17d742aebdeae06356530d4a0fde7 ]; then
    echo 'Unexpected Wuffs source digest' >&2
    exit 2
fi
cp "$1" "$work/MisttyImage.h"
echo 'module MisttyImage [system] { header "MisttyImage.h" export * }' > "$work/module.modulemap"
xcrun swiftc -swift-version 6 -O -warnings-as-errors Scripts/Build/GenerateTerminalUnicode.swift -o "$work/generate"
"$work/generate" "$2" "$work/TerminalUnicode.bin"
digest=$(shasum -a 256 "$work/TerminalUnicode.bin" | cut -d ' ' -f 1)
if [ "$digest" != 0766b22ab5d144dc52ae7dd15a277a0398c3123c35e5d94d2cd146f2a0eae2c8 ]; then
    echo 'Generated Unicode binary differs from the pinned reference' >&2
    exit 1
fi
xcrun clang -target arm64-apple-macos27.0 -x c -O1 -fsanitize=address -DWUFFS_IMPLEMENTATION -c "$work/MisttyImage.h" -o "$work/MisttyImage.o"
find Sources/TerminalCore -name '*.swift' -print | LC_ALL=C sort > "$work/sources"
set --
while IFS= read -r file; do set -- "$@" "$file"; done < "$work/sources"
xcrun swiftc -swift-version 6 -warnings-as-errors -module-name TerminalCore \
    -parse-as-library -whole-module-optimization -sanitize=address \
    -target arm64-apple-macos27.0 -I include -I "$work" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __cg_unicode -Xlinker "$work/TerminalUnicode.bin" \
    -Xlinker -sectalign -Xlinker __TEXT -Xlinker __cg_unicode -Xlinker 8 \
    "$@" Scripts/terminal-core-probe.swift "$work/MisttyImage.o" -o "$work/probe"
"$work/probe"
