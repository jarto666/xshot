#!/bin/bash
# Builds XShot and installs it into /Applications for everyday use, then starts it.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh
pkill -x XShot 2>/dev/null || true
sleep 1
rm -rf /Applications/XShot.app
cp -R build/XShot.app /Applications/XShot.app
open /Applications/XShot.app
echo "Installed /Applications/XShot.app"
