#!/usr/bin/env bash
# Use the same universal binary and presets on Intel and Apple silicon runners.
set -euo pipefail
version=2.49.1
digest=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
folder=$(mktemp -d "$RUNNER_TEMP/inkwell-xcodegen.XXXXXX")
cd "$folder"
curl -fLsS --retry 3 "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" -o xcodegen.zip
echo "$digest  xcodegen.zip" | shasum -a 256 -c -
unzip -q xcodegen.zip
"$folder/xcodegen/bin/xcodegen" --version
echo "$folder/xcodegen/bin" >> "$GITHUB_PATH"
