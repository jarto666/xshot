#!/bin/bash
# Regenerates Support/AppIcon.icns from scripts/make-icon.swift. Optional argument: the variant (default x-dark).
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d)"
swift scripts/make-icon.swift "$WORK/icon.png" "${1:-x-dark}"
SET="$WORK/AppIcon.iconset"
mkdir "$SET"
# Only the two largest sizes on purpose. With downscaled 16-256 px images in the file, Finder stops
# recognising the standard icon shape, shrinks the icon and puts it on a grey plate; from the large
# ones it renders every size itself.
sips -z 512 512 "$WORK/icon.png" --out "$SET/icon_512x512.png" >/dev/null
cp "$WORK/icon.png" "$SET/icon_512x512@2x.png"
iconutil -c icns "$SET" -o Support/AppIcon.icns
cp "$WORK/icon.png" Support/AppIcon.png
rm -rf "$WORK"
echo "Wrote Support/AppIcon.icns"
