#!/usr/bin/env bash
# Join and save: check every AV1 chunk, join them without re-encoding, add the soundtrack, verify the film, then leave
# it in the draft release, where the laptop picks it up.
source "$(dirname "$0")/lib.sh"
load_key
open_package
PKG=$PWD

echo "::group::Unpack the verified chunks"
mkdir -p out/chunks
for f in "$GITHUB_WORKSPACE"/chunks/chunk-*.enc; do
  decrypt "$f" "$RUNNER_TEMP/c.tar"
  rm -f "$f"
  tar -C out/chunks -xf "$RUNNER_TEMP/c.tar"
  rm -f "$RUNNER_TEMP/c.tar"
done
ls -l out/chunks
echo "::endgroup::"

echo "::group::Install ffmpeg"
need_ffmpeg
echo "::endgroup::"

# Join the AV1 chunks without re-encoding and add the original narration (Opus, copied as it is).
# Every chunk is checked first: present, unchanged since its runner verified it, exact frame count.
OUTPUT=$(jq -r .output manifest.json)
FILM="$PKG/out/$OUTPUT"
: > "$RUNNER_TEMP/chunks.txt"
for cid in $(jq -r '.chunks[].id' manifest.json); do
  f="out/chunks/$cid.mp4"; ok="out/chunks/$cid.ok.json"
  [ -f "$f" ] && [ -f "$ok" ] || { echo "::error::chunk $cid is missing"; exit 1; }
  [ "$(sha256sum "$f" | cut -d' ' -f1)" = "$(jq -r .sha256 "$ok")" ] || { echo "::error::chunk $cid changed after it was verified"; exit 1; }
  want=$(jq -r --arg c "$cid" '.chunks[] | select(.id == $c) | .to - .from + 1' manifest.json)
  got=$(ffprobe -v error -count_packets -select_streams v:0 -show_entries stream=codec_name,nb_read_packets -of csv=p=0 "$f")
  [ "$got" = "av1,$want" ] || { echo "::error::chunk $cid is $got, expected av1,$want"; exit 1; }
  echo "file '$PKG/$f'" >> "$RUNNER_TEMP/chunks.txt"
done
# The soundtrack: the package's own (Opus, copied as it is), or for cloud-audio packages the chunks' sound slices,
# stitched sample for sample (PCM), checked against the film's length, mastered (two-pass EBU R128 loudnorm) and
# encoded to Opus once.
AUDIO="$(jq -r .audio manifest.json)"
if [ "$(jq -r '.audioMode // "file"' manifest.json)" = cloud ]; then
  echo "::group::Stitch and master the soundtrack"
  : > "$RUNNER_TEMP/sound.txt"
  for cid in $(jq -r '.chunks[].id' manifest.json); do
    w="out/chunks/$cid.wav"; ok="out/chunks/$cid.ok.json"
    [ -f "$w" ] || { echo "::error::chunk $cid has no sound"; exit 1; }
    [ "$(sha256sum "$w" | cut -d' ' -f1)" = "$(jq -r .audio.sha256 "$ok")" ] || { echo "::error::the sound of chunk $cid changed after it was verified"; exit 1; }
    echo "file '$PKG/$w'" >> "$RUNNER_TEMP/sound.txt"
  done
  ffmpeg -hide_banner -v error -y -f concat -safe 0 -i "$RUNNER_TEMP/sound.txt" -c:a pcm_s16le -ar 48000 "$RUNNER_TEMP/mix.wav"
  SECS=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$RUNNER_TEMP/mix.wav")
  WANT=$(jq -r '.durationInFrames / .fps' manifest.json)
  awk -v a="$SECS" -v b="$WANT" 'BEGIN { d = a - b; if (d < 0) d = -d; exit !(d < 0.2) }' || { echo "::error::the soundtrack is $SECS s, the film $WANT s"; exit 1; }
  LUFS=$(jq -r '.loudness.lufs // -14' manifest.json); TP=$(jq -r '.loudness.truePeak // -1.5' manifest.json); KBPS=$(jq -r '.loudness.kbps // 160' manifest.json)
  M=$(ffmpeg -hide_banner -i "$RUNNER_TEMP/mix.wav" -af "loudnorm=I=$LUFS:TP=$TP:LRA=11:print_format=json" -f null - 2>&1 | sed -n '/^{/,/^}/p')
  g() { jq -r ".$1" <<< "$M"; }
  ffmpeg -hide_banner -v error -y -i "$RUNNER_TEMP/mix.wav" \
    -af "loudnorm=I=$LUFS:TP=$TP:LRA=11:measured_I=$(g input_i):measured_TP=$(g input_tp):measured_LRA=$(g input_lra):measured_thresh=$(g input_thresh):offset=$(g target_offset):linear=true" \
    -ar 48000 -c:a libopus -b:a "${KBPS}k" -vbr on -application audio "$RUNNER_TEMP/mix.opus"
  echo "soundtrack: $SECS s, $(g input_i) LUFS → $LUFS LUFS"
  AUDIO="$RUNNER_TEMP/mix.opus"
  echo "::endgroup::"
fi
ffmpeg -hide_banner -v error -y -f concat -safe 0 -i "$RUNNER_TEMP/chunks.txt" -i "$AUDIO" \
  -map 0:v -map 1:a -c copy -movflags +faststart "$FILM"
FRAMES=$(ffprobe -v error -count_packets -select_streams v:0 -show_entries stream=nb_read_packets -of csv=p=0 "$FILM")
[ "$FRAMES" = "$(jq -r .durationInFrames manifest.json)" ] || { echo "::error::the film has $FRAMES frames, expected $(jq -r .durationInFrames manifest.json)"; exit 1; }
ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 "$FILM" | grep . > /dev/null || { echo "::error::the film has no narration"; exit 1; }
ffprobe -v error -show_entries stream=codec_name,pix_fmt,width,height:format=duration,size,bit_rate -of compact "$FILM"
SIZE=$(stat -c %s "$FILM")
MD5=$(md5sum "$FILM" | cut -d' ' -f1)
echo "film: $SIZE bytes, md5 $MD5"

# Parts stay under GitHub's 2 GB limit. film.json goes last: once it is there, the film is complete.
mkdir -p "$RUNNER_TEMP/film"
split -b 1900m -d -a 3 "$FILM" "$RUNNER_TEMP/film/film.part"
for f in "$RUNNER_TEMP"/film/*; do
  gh_replace_asset "$f" "$(basename "$f")"
done
(cd "$RUNNER_TEMP/film" && printf '%s\n' *) | jq -R . | jq -sc --arg md5 "$MD5" --argjson bytes "$SIZE" \
  '{md5: $md5, bytes: $bytes, parts: .}' > "$RUNNER_TEMP/film.json"
gh_replace_asset "$RUNNER_TEMP/film.json" film.json
echo "the film is ready"
