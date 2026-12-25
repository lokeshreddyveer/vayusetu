#!/bin/bash
# Removes the symbol table entries a shipped binary does not need (debug map and local symbols). The full symbols stay in the
# per-architecture dSYM bundles that package-symbols.py collects; strip leaves the code, the data, the UUIDs and the exported
# symbols untouched. Run it before the final codesign, since stripping invalidates any signature the linker added.
set -euo pipefail
for binary in "$@"; do
    codesign --remove-signature "$binary" 2>/dev/null || true
    xcrun strip -S -x "$binary"
done
