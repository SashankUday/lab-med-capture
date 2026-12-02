#!/bin/zsh
set -euo pipefail
root=${0:A:h}
target="${1:-$HOME/Applications/Lab Med Capture.app}"
stage=$(mktemp -d)
trap '/bin/rm -r -- "$stage"' EXIT
bundle="$stage/Lab Med Capture.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "${target:h}"
cp "$root/Info.plist" "$bundle/Contents/Info.plist"
cp "$root/capture.py" "$bundle/Contents/Resources/capture.py"
MACOSX_DEPLOYMENT_TARGET=13.0 /usr/bin/xcrun swiftc -swift-version 5 -O -module-cache-path "$stage/module-cache" \
  "$root/CaptureApp.swift" "$root/RunHistory.swift" -o "$bundle/Contents/MacOS/Lab Med Capture"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
if [[ -e "$target" ]]; then
  if /usr/bin/pgrep -q -x 'Lab Med Capture'; then
    print -u2 'Quit Lab Med Capture from its menu before installing an update.'
    exit 1
  fi
  backup="$target.previous"
  if [[ -e "$backup" ]]; then
    backup="$backup.$(/bin/date +%Y%m%d-%H%M%S)"
  fi
  mv "$target" "$backup"
  if ! mv "$bundle" "$target"; then
    mv "$backup" "$target"
    exit 1
  fi
else
  mv "$bundle" "$target"
fi
print -r -- "$target"
