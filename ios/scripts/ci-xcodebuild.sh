#!/usr/bin/env bash
# Runs xcodebuild, keeps the full log, and on failure surfaces the lines that
# explain it as GitHub error annotations.
#
# Usage: ci-xcodebuild.sh <label> <xcodebuild arguments...>
# The log is written to $RUNNER_TEMP/logs/xcodebuild-<label>.log.
set -uo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <label> <xcodebuild arguments...>" >&2
  exit 64
fi

label="$1"
shift
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
log_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/logs"
mkdir -p "$log_dir"
log_file="$log_dir/xcodebuild-$label.log"

xcodebuild "$@" 2>&1 | tee "$log_file"
status=${PIPESTATUS[0]}

if [ "$status" -ne 0 ]; then
  awk -f "$script_dir/xcodebuild-failure-summary.awk" "$log_file" \
    | sed -E 's#^.*[/]ios/#ios/#' \
    | while IFS= read -r line; do
        # Escape the characters GitHub workflow commands treat specially.
        line="${line//'%'/'%25'}"
        line="${line//$'\r'/'%0D'}"
        line="${line//$'\n'/'%0A'}"
        printf '::error::%s\n' "$line"
      done
  printf '::error::xcodebuild exited with code %s\n' "$status"
fi
exit "$status"
