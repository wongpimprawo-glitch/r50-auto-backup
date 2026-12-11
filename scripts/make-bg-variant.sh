#!/usr/bin/env bash
# Derive the background-test variant (R50SpikeBG.swiftpm) from R50Spike.swiftpm.
# Usage: make-bg-variant.sh <src.swiftpm> <dst.swiftpm>
set -euo pipefail

src="$1"
dst="$2"

rm -rf "$dst"
mkdir -p "$(dirname "$dst")"
cp -R "$src" "$dst"
pkg="$dst/Package.swift"

fail() { echo "make-bg-variant: edit did not apply: $1" >&2; exit 1; }

perl -0pi -e 's/name: "R50Spike"/name: "R50SpikeBG"/g' "$pkg"
grep -q 'name: "R50SpikeBG"' "$pkg" || fail "rename"

perl -0pi -e 's/bundleIdentifier: "io\.github\.r50backup\.spike"/bundleIdentifier: "io.github.r50backup.spikebg"/' "$pkg"
grep -q 'bundleIdentifier: "io.github.r50backup.spikebg"' "$pkg" || fail "bundleIdentifier"

perl -0pi -e 's/(supportedInterfaceOrientations: [^\n]*)\n/$1,\n            additionalInfoPlistContentFilePath: "BGInfo.plist"\n/' "$pkg"
grep -q 'additionalInfoPlistContentFilePath: "BGInfo.plist"' "$pkg" || fail "additionalInfoPlistContentFilePath"

perl -0pi -e 's/\.executableTarget\(name: "AppModule", path: "\."\)/.executableTarget(name: "AppModule", path: ".", exclude: ["BGInfo.plist"], swiftSettings: [.define("BG_PROBE")])/' "$pkg"
grep -q 'define("BG_PROBE")' "$pkg" || fail "BG_PROBE define"

cat > "$dst/BGInfo.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>BGTaskSchedulerPermittedIdentifiers</key>
    <array>
        <string>io.github.r50backup.spikebg.copy.*</string>
    </array>
    <key>UIBackgroundModes</key>
    <array>
        <string>processing</string>
    </array>
</dict>
</plist>
PLIST

echo "Created $dst"
cat "$pkg"
