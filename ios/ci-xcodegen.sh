#!/usr/bin/env bash
set -euo pipefail

# Homebrew builds from source on Intel runners. Keep the official universal
# binary and its sibling share/ directory together for the setting presets.
cd "${RUNNER_TEMP:?}"
curl -fsSL --retry 3 --max-time 120 \
  https://github.com/yonaskolb/XcodeGen/releases/download/2.49.0/xcodegen.zip \
  -o xcodegen.zip
echo 'ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53  xcodegen.zip' | shasum -a 256 -c -
unzip -qo xcodegen.zip
chmod +x xcodegen/bin/xcodegen
xcodegen/bin/xcodegen --version
echo "$PWD/xcodegen/bin" >> "$GITHUB_PATH"
