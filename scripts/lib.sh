# Shared helpers for the render jobs. Sourced, never run directly.
#   RELEASE, KEY_ASSET, PACKAGE_ASSET: the render's draft release and its files (workflow inputs)
# A draft release can be read only by people and runs with write access to this repo, so the one-time key, the package,
# the film and the logs of a failure all live there. The public log says nothing about the film.
set -euo pipefail
REPO_API="https://api.github.com/repos/$GITHUB_REPOSITORY"

gh_download_asset() {  # asset id, output file
  curl -sSfL --retry 5 --retry-all-errors --retry-delay 5 -H "Authorization: Bearer $GH_TOKEN" \
    -H "Accept: application/octet-stream" -o "$2" "$REPO_API/releases/assets/$1"
}
gh_put_asset() {  # file, asset name
  curl -sSf --retry 3 --retry-delay 10 -X POST -H "Authorization: Bearer $GH_TOKEN" -H "Content-Type: application/octet-stream" \
    -T "$1" "https://uploads.github.com/repos/$GITHUB_REPOSITORY/releases/$RELEASE/assets?name=$2" > /dev/null
}
gh_replace_asset() {  # file, asset name: removes a copy left by an earlier try first
  local page=1 list old
  while :; do
    list=$(curl -sSf --retry 5 -H "Authorization: Bearer $GH_TOKEN" "$REPO_API/releases/$RELEASE/assets?per_page=100&page=$page")
    old=$(jq -r --arg n "$2" '.[] | select(.name == $n) | .id' <<< "$list")
    [ -z "$old" ] || curl -sSf -X DELETE -H "Authorization: Bearer $GH_TOKEN" "$REPO_API/releases/assets/$old"
    [ "$(jq length <<< "$list")" -lt 100 ] && break
    page=$((page + 1))
  done
  gh_put_asset "$1" "$2"
}

# mark 03 50-7.1: chunk 03 is half done, at 7.1 frames a second. A tiny file in the draft release that the laptop reads; never fails the job.
mark() {
  printf . > "$RUNNER_TEMP/mark"
  gh_put_asset "$RUNNER_TEMP/mark" "mark-$GITHUB_RUN_ID-$1-$2" 2>/dev/null || true
}

# quiet NAME command...: keeps the output out of the public log; if the command fails, the output goes to the draft release.
quiet() {
  local name=$1 log="$RUNNER_TEMP/$1.log"
  shift
  if "$@" > "$log" 2>&1; then return 0; fi
  tail -c 60000 "$log" > "$log.end"
  gh_replace_asset "$log.end" "log-$GITHUB_RUN_ID-$name.txt" || true
  echo "::error::$name failed; the log is in the render's private files"
  exit 1
}

# The one-time key that encrypts everything this run stores as an artifact (the repo is public).
load_key() {
  gh_download_asset "$KEY_ASSET" "$RUNNER_TEMP/key"
  KEY=$(cat "$RUNNER_TEMP/key")
  rm -f "$RUNNER_TEMP/key"
  [ "${#KEY}" -ge 40 ] || { echo "::error::the render key is missing"; exit 1; }
  echo "::add-mask::$KEY"
  export KEY
}
encrypt() { openssl enc -aes-256-ctr -pbkdf2 -iter 200000 -salt -pass env:KEY -in "$1" -out "$2"; }
decrypt() { openssl enc -d -aes-256-ctr -pbkdf2 -iter 200000 -pass env:KEY -in "$1" -out "$2"; }

# Unpacks the encrypted package into ./pkg and cds into it.
open_package() {
  decrypt "$GITHUB_WORKSPACE/package/package.enc" "$RUNNER_TEMP/package.zip"
  rm -rf "$GITHUB_WORKSPACE/pkg"
  mkdir -p "$GITHUB_WORKSPACE/pkg"
  unzip -q "$RUNNER_TEMP/package.zip" -d "$GITHUB_WORKSPACE/pkg"
  rm -f "$RUNNER_TEMP/package.zip"
  cd "$GITHUB_WORKSPACE/pkg"/*/
}

# System ffmpeg with the SVT-AV1 encoder (chunks are encoded to AV1, the film is joined with it).
# Runner images carry third-party apt sources (Microsoft, …) that sometimes answer 403 or lose their signature; one
# broken source makes `apt-get update` fail and ffmpeg never installs. Only Ubuntu's own archive is used, a failed
# update never stops the install, it is retried, and if apt still has no SVT-AV1 a static build (BtbN, GPL) is used.
has_svtav1() { ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libsvtav1; }
need_ffmpeg() {
  if ! has_svtav1; then
    sudo find /etc/apt/sources.list.d -type f ! -name 'ubuntu*' -delete 2>/dev/null || true
    for try in 1 2 3; do
      sudo apt-get update -qq || true
      sudo apt-get install -y -qq ffmpeg > /dev/null && break
      echo "apt install of ffmpeg failed (try $try), retrying"; sleep $((try * 10))
    done
  fi
  if ! has_svtav1; then
    echo "apt's ffmpeg has no SVT-AV1: using the static build"
    local dir="$RUNNER_TEMP/ffmpeg-static"
    mkdir -p "$dir"
    for try in 1 2 3; do
      curl -fsSL --retry 3 https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-linux64-gpl.tar.xz \
        | tar -xJ -C "$dir" --strip-components=1 && break
      sleep $((try * 10))
    done
    export PATH="$dir/bin:$PATH"
    [ -n "${GITHUB_PATH:-}" ] && echo "$dir/bin" >> "$GITHUB_PATH"
  fi
  has_svtav1 || { echo "::error::ffmpeg has no SVT-AV1 encoder"; exit 1; }
  echo "ffmpeg: $(command -v ffmpeg)"
}
