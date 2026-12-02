#!/bin/sh
# Usage: sh desktop/package-macos.sh [output directory]
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${1:-"$here/../dist"}
[ "$(uname -s)" = Darwin ] || { echo "Requires macOS with Xcode or the Command Line Tools." >&2; exit 1; }
sdk=$(xcrun --sdk macosx --show-sdk-path)
mkdir -p "$out"
out=$(CDPATH= cd -- "$out" && pwd)
app="$out/Claudette Desktop.app"
[ ! -e "$app" ] || { echo "Output already exists: $app" >&2; exit 1; }
tmp=$(mktemp -d "$out/.claudette-build.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
staging="$tmp/Claudette Desktop.app"
engine="$staging/Contents/Resources/engine"
mkdir -p "$staging/Contents/MacOS" "$engine"
cat > "$engine/SHA256SUMS" <<'SUMS'
83db312921fff8e854b2e8c20f63a07cb37d098fdd21cd85388c073fbfb234ac  claudette-darwin-arm64
acf04073dbbfa4a36a32fdeed1d4f430b19362836210dee2865865c837f9973c  claudette-darwin-x64
dd52bfeda77be89a407a502b02c15911675d96cb3d33b5e16ec40b028d1b7a9e  claudette-linux-arm64
ebd4f5709642c57af99dacdc07ee39f5990665ef14bfabfa4cc56dcad75b43d2  claudette-linux-x64
SUMS
for f in claudette-darwin-arm64 claudette-darwin-x64 claudette-linux-arm64 claudette-linux-x64; do
    if [ -n "${CLAUDETTE_ENGINE_DIR:-}" ]; then
        cp "$CLAUDETTE_ENGINE_DIR/$f" "$engine/$f"
    else
        /usr/bin/curl --proto '=https' --tlsv1.2 -fLSs --retry 2 --connect-timeout 15 --max-time 180 \
            "https://github.com/oshinop/claudette/releases/download/v0.3.0/$f" -o "$engine/$f"
    fi
    chmod 755 "$engine/$f"
done
(cd "$engine" && /usr/bin/shasum -a 256 -c SHA256SUMS)
xcrun swiftc -swift-version 5 -sdk "$sdk" -target arm64-apple-macosx13.0 -O \
    -module-cache-path "$tmp/swift-module-cache" -module-name ClaudetteDesktop \
    "$here/SessionProtocol.swift" "$here/ChildProcess.swift" "$here/ClaudetteDesktop.swift" \
    -o "$staging/Contents/MacOS/ClaudetteDesktop"
cp "$here/Info.plist" "$staging/Contents/Info.plist"
cp "$here/../LICENSE" "$staging/Contents/Resources/LICENSE"
cp "$here/README.md" "$staging/Contents/Resources/README.md"
/usr/bin/plutil -lint "$staging/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$staging"
/usr/bin/codesign --verify --strict "$staging"
(cd "$engine" && /usr/bin/shasum -a 256 -c SHA256SUMS)
mv "$staging" "$app"
printf '%s\n' "$app"
