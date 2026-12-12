#!/usr/bin/env bash
#
# Builds Zing, installs it into /Applications and relaunches it.
#
#   ./Scripts/install.sh            build, install, launch
#   ./Scripts/install.sh --no-build install the existing build/Zing.app
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Zing.app"
DEST="/Applications/Zing.app"

if [ "${1:-}" != "--no-build" ]; then
  ./Scripts/build_app.sh
fi
if [ ! -d "$APP" ]; then
  echo "error: $APP not found — run Scripts/build_app.sh first" >&2
  exit 1
fi

echo "==> Quitting any running Zing"
pkill -x Zing 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  pgrep -x Zing >/dev/null 2>&1 || break
  sleep 0.2
done

echo "==> Installing to $DEST"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
xattr -cr "$DEST"

echo "==> Launching"
open "$DEST"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  pgrep -x Zing >/dev/null 2>&1 && break
  sleep 0.2
done
if pgrep -x Zing >/dev/null 2>&1; then
  echo "==> Zing is running (pid $(pgrep -x Zing | head -1)). Press ⌃⌘G or click the bolt in the menu bar."
else
  echo "error: Zing did not start" >&2
  exit 1
fi
