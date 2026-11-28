#!/bin/bash
# Regenerates App/Resources/Assets.xcassets/AppIcon.appiconset and docs/brand from the app's own SwiftUI drawing code.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
swiftc -parse-as-library -O -o "$OUT/render" scripts/RenderBrand.swift App/Design/Palette.swift App/Design/Mascot.swift
ICON=App/Resources/Assets.xcassets/AppIcon.appiconset
mkdir -p "$ICON" docs/brand
"$OUT/render" "$ICON" docs/brand
rm -rf "$OUT"
echo "Rendered icon set and brand images."
