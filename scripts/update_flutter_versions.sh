#!/usr/bin/env bash
#
# Writes the current stable and beta Flutter releases to flutter-versions.yml.
# Requires curl, jq and yq (https://github.com/mikefarah/yq).
#
# Usage: scripts/update_flutter_versions.sh [versions-file]

set -euo pipefail

readonly manifest_url="https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json"
readonly versions_file="${1:-flutter-versions.yml}"

manifest="$(curl --fail --silent --show-error --location "$manifest_url")"

# The manifest maps each channel to a commit hash; look up that hash's version.
# jq exits non-zero if the channel or release is missing.
current_version() {
  jq --exit-status --raw-output --arg channel "$1" '
    .current_release[$channel] as $hash
    | first(.releases[] | select(.hash == $hash) | .version)
  ' <<<"$manifest"
}

for channel in stable beta; do
  version="$(current_version "$channel")"
  echo "$channel: $version"
  CHANNEL="$channel" VERSION="$version" \
    yq --inplace '.[strenv(CHANNEL)] = strenv(VERSION)' "$versions_file"
done
