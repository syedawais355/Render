#!/usr/bin/env bash
# Chunk: render one chunk straight to AV1 (render-chunk.mjs: self-healing segments, every one verified), then store it
# encrypted for the join job.
source "$(dirname "$0")/lib.sh"
CHUNK=$1
load_key
open_package
quiet "setup-$CHUNK" node render.mjs setup
need_ffmpeg

# GitHub allows a repo 1000 calls an hour from its runs, so long films report less often.
MARKS="25 50 75"
[ "$(jq length <<< "$CHUNKS")" -le 100 ] || MARKS="50"

quiet "chunk-$CHUNK" node "$GITHUB_WORKSPACE/scripts/render-chunk.mjs" "$PWD" "$CHUNK" --concurrency "${CONCURRENCY:-4}" &
pid=$!
while kill -0 "$pid" 2>/dev/null; do
  sleep 8
  pct=$(tr '\r' '\n' < "$RUNNER_TEMP/chunk-$CHUNK.log" | sed -nE "s/.*chunk $CHUNK +([0-9]+)%.*/\1/p" | tail -n 1 || true)
  fps=$(tr '\r' '\n' < "$RUNNER_TEMP/chunk-$CHUNK.log" | sed -nE "s/.*chunk $CHUNK .* ([0-9]+(\.[0-9]+)?) fps.*/\1/p" | tail -n 1 || true)
  while [ -n "$MARKS" ] && [ "${pct:-0}" -ge "${MARKS%% *}" ]; do
    mark "$CHUNK" "${MARKS%% *}-${fps:-0}"
    case "$MARKS" in *" "*) MARKS=${MARKS#* } ;; *) MARKS="" ;; esac
  done
done
wait "$pid"
[ -f "out/chunks/$CHUNK.ok.json" ] || { echo "::error::chunk $CHUNK was not verified"; exit 1; }

mkdir -p "$GITHUB_WORKSPACE/result"
files=("$CHUNK.mp4" "$CHUNK.ok.json")
[ -f "out/chunks/$CHUNK.wav" ] && files+=("$CHUNK.wav")   # cloud-audio packages: this chunk's slice of the soundtrack
tar -C out/chunks -cf "$RUNNER_TEMP/$CHUNK.tar" "${files[@]}"
encrypt "$RUNNER_TEMP/$CHUNK.tar" "$GITHUB_WORKSPACE/result/chunk-$CHUNK.enc"
rm -f "$RUNNER_TEMP/$CHUNK.tar"
