#!/bin/bash
# Builds AppIcon.icns from Stilbook/AISM-App-Icon.png (black squircle, white
# monitor with three session dots), fitted to the macOS icon grid.
# Usage: generate-icon.sh OUTPUT_DIR   -> OUTPUT_DIR/AppIcon.icns
set -euo pipefail

OUT_DIR="${1:?usage: generate-icon.sh OUTPUT_DIR}"
command -v iconutil >/dev/null || { echo "error: iconutil not found (needs Xcode tools)"; exit 1; }
command -v sips >/dev/null || { echo "error: sips not found"; exit 1; }
SOURCE_PNG="$(cd "$(dirname "$0")/.." && pwd)/Stilbook/AISM-App-Icon.png"
[ -f "$SOURCE_PNG" ] || { echo "error: $SOURCE_PNG not found"; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
BASE_PNG="$WORK/base-1024.png"

# The source squircle spans 1084 of 1254 px; the macOS grid wants 824 of 1024.
# 1254 * 824 / 1084 = 953, centred on a transparent 1024 px canvas.
swift - "$SOURCE_PNG" "$BASE_PNG" <<'EOF'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let icon = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fatalError("could not read the source icon")
}
let size = 1024
let ctx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
ctx.draw(icon, in: CGRect(x: 35.5, y: 35.5, width: 953, height: 953))
let image = ctx.makeImage()!
let url = URL(fileURLWithPath: arguments[2]) as CFURL
let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write png") }
EOF

ICONSET="$WORK/AppIcon.iconset"
mkdir "$ICONSET"
for entry in "16 icon_16x16" "32 icon_16x16@2x" "32 icon_32x32" "64 icon_32x32@2x" \
             "128 icon_128x128" "256 icon_128x128@2x" "256 icon_256x256" \
             "512 icon_256x256@2x" "512 icon_512x512" "1024 icon_512x512@2x"; do
    px="${entry%% *}"; name="${entry#* }"
    sips -z "$px" "$px" "$BASE_PNG" --out "$ICONSET/$name.png" >/dev/null
done

mkdir -p "$OUT_DIR"
iconutil -c icns "$ICONSET" -o "$OUT_DIR/AppIcon.icns"
echo "wrote $OUT_DIR/AppIcon.icns"
