#!/bin/bash
# Builds the screen saver and packs build/Sandfall.zip for a release.
set -euo pipefail
cd "$(dirname "$0")"

./build.sh
ditto -c -k --norsrc --keepParent build/Sandfall.saver build/Sandfall.zip
echo "Packed build/Sandfall.zip"
