#!/usr/bin/env bash
# Installs a pinned XcodeGen release and verifies its checksum, instead of
# taking whatever version Homebrew serves that day.
#
# To upgrade: change both values together. The checksum is the SHA-256 of
# xcodegen.zip from the release page for that version.
set -euo pipefail

XCODEGEN_VERSION="2.48.0"
XCODEGEN_SHA256="620c9f0dc10849f94728ab5df52d225ebab8187439dd6fee1925e59e80dff892"

install_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/xcodegen-$XCODEGEN_VERSION"
archive="$install_dir.zip"

curl --fail --silent --show-error --location --retry 3 \
  --output "$archive" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip"
echo "$XCODEGEN_SHA256  $archive" | shasum -a 256 --check

rm -rf "$install_dir"
mkdir -p "$install_dir"
unzip -q "$archive" -d "$install_dir"

bin_dir="$install_dir/xcodegen/bin"
"$bin_dir/xcodegen" --version
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$bin_dir" >> "$GITHUB_PATH"
fi
