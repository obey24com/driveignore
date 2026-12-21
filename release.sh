#!/bin/bash
# Builds DriveIgnore.app and packs it as dist/DriveIgnore.zip for a GitHub release.
set -euo pipefail
cd "$(dirname "$0")"
./build-app.sh
cd dist
rm -f DriveIgnore.zip
ditto -c -k --keepParent DriveIgnore.app DriveIgnore.zip
shasum -a 256 DriveIgnore.zip
echo "Upload dist/DriveIgnore.zip to a new GitHub release, for example: gh release create v1.0.0 dist/DriveIgnore.zip"
