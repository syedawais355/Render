#!/usr/bin/env bash
# Prepare: take the package from the draft release, prove every file's SHA-256, then store it encrypted for the runners.
source "$(dirname "$0")/lib.sh"
load_key
gh_download_asset "$PACKAGE_ASSET" "$RUNNER_TEMP/package.zip"
mkdir -p "$RUNNER_TEMP/check" "$GITHUB_WORKSPACE/package"
unzip -q "$RUNNER_TEMP/package.zip" -d "$RUNNER_TEMP/check"
cd "$RUNNER_TEMP/check"/*/
quiet prepare node render.mjs check --quick
encrypt "$RUNNER_TEMP/package.zip" "$GITHUB_WORKSPACE/package/package.enc"
