#!/bin/bash
set -euo pipefail

ARCHIVE="${1:?Usage: package_ipa.sh <WinPad.xcarchive> <output.ipa>}"
OUT_IPA="${2:?Usage: package_ipa.sh <WinPad.xcarchive> <output.ipa>}"
SYSROOT_FW="Vendor/Sysroot/Frameworks"

APP_SRC="$ARCHIVE/Products/Applications/WinPad.app"
[ -d "$APP_SRC" ] || { echo "Missing $APP_SRC" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/Payload"
cp -a "$APP_SRC" "$WORK/Payload/WinPad.app"
APP="$WORK/Payload/WinPad.app"

mkdir -p "$APP/Frameworks"
# Ensure all runtime frameworks (including dlopen'd qemu-aarch64-softmmu & swtpm) are embedded
for fw in "$SYSROOT_FW/"*.framework; do
  name="$(basename "$fw")"
  if [ ! -d "$APP/Frameworks/$name" ]; then
    cp -a "$fw" "$APP/Frameworks/"
  fi
done

# Thin fat binaries if any exist and fakesign all embedded frameworks & extensions
find "$APP/Frameworks" -maxdepth 1 -type d -name '*.framework' | while read -r fw; do
  bin="$fw/$(basename "${fw%.framework}")"
  if [ -f "$bin" ] && lipo -info "$bin" 2>/dev/null | grep -q "Architectures in the fat file"; then
    lipo -thin arm64 "$bin" -output "$bin"
  fi
  ldid -S "$fw"
done

find "$APP" -type d \( -path '*/PlugIns/*.appex' -o -path '*/Extensions/*.appex' \) | while read -r appex; do
  find "$appex/Frameworks" -maxdepth 1 -type d -name '*.framework' 2>/dev/null | while read -r fw; do
    ldid -S "$fw"
  done
  ldid -S "$appex"
done

ENT="$WORK/entitlements.plist"
cat > "$ENT" << 'EOL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>get-task-allow</key>
	<true/>
	<key>com.apple.developer.kernel.increased-memory-limit</key>
	<true/>
	<key>com.apple.developer.kernel.extended-virtual-addressing</key>
	<true/>
	<key>dynamic-codesigning</key>
	<true/>
	<key>com.apple.private.memorystatus</key>
	<true/>
</dict>
</plist>
EOL

ldid -S"$ENT" -Icom.winpad.app "$APP/WinPad"

OUT_ABS="$(cd "$(dirname "$OUT_IPA")" 2>/dev/null && pwd || pwd)/$(basename "$OUT_IPA")"
(cd "$WORK" && zip -qry "$OUT_ABS" Payload -x "._*" -x ".DS_Store" -x "__MACOSX")
echo "Packaged $OUT_ABS"
