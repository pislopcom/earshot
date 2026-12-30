#!/bin/bash
# Removes the app and its permissions.
set -euo pipefail
cd "$(dirname "$0")"
source ./installed-app.sh
stop_app
tccutil reset All com.pislop.earshot >/dev/null 2>&1 || true
rm -rf "$DEST"
echo "Removed."
