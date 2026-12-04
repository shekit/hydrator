#!/usr/bin/env bash
# Cuts and levels the CC0 recordings listed in resources/Sounds/CREDITS.md into bundle-ready clips.
# Usage: scripts/prepare-sounds.sh <dir containing <freesound-id>/src.mp3>
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${1:?source directory required}"
OUT="$REPO_ROOT/resources/Sounds"
mkdir -p "$OUT"

# name id start length highpass_hz mode(rms|peak) target_db
clip() {
  local name="$1" id="$2" start="$3" length="$4" hp="$5" mode="$6" target="$7"
  local cut="highpass=f=$hp:p=2,aresample=44100,aformat=sample_fmts=fltp:channel_layouts=stereo"
  local field="RMS level dB"
  [ "$mode" = peak ] && field="Peak level dB"
  local level gain
  level="$(ffmpeg -hide_banner -ss "$start" -t "$length" -i "$SRC/$id/src.mp3" -af "$cut,astats=measure_perchannel=none" -f null - 2>&1 \
    | awk -F: -v f="$field" 'index($0, f) { v = $NF } END { print v + 0 }')"
  gain="$(awk -v t="$target" -v l="$level" 'BEGIN { print t - l }')"
  local fade_out
  fade_out="$(awk -v l="$length" 'BEGIN { print l - 0.06 }')"
  ffmpeg -y -loglevel error -ss "$start" -t "$length" -i "$SRC/$id/src.mp3" \
    -af "$cut,volume=${gain}dB,alimiter=limit=0.94:level=disabled,afade=t=in:d=0.004,afade=t=out:st=$fade_out:d=0.06" \
    -map_metadata -1 -c:a aac -b:a 160k "$OUT/$name.m4a"
  echo "$name.m4a from $id: ${length}s, gain ${gain} dB"
}

clip rush-1       184301   8.00 10.00  50 rms  -20
clip rush-2       801042  64.00  9.80 130 rms  -20
clip rush-3       184301  22.00  9.50  50 rms  -20
clip boom-1       674909   0.00  4.50  28 peak  -1
clip boom-2       674909   6.69  4.70  28 peak  -1
clip boom-3       674909  12.09  3.90  28 peak  -1
clip splash-1     585744   0.23  3.10  40 peak  -1
clip splash-2     585744   5.31  2.90  40 peak  -1
clip splash-3     585744   9.82  2.80  40 peak  -1
clip splash-4     529793   0.34  1.80  60 peak  -1
clip bubbles-1    490661  10.00  5.20  80 rms  -20
clip bubbles-2    490661  30.00  5.30  80 rms  -20
clip bubbles-3    490661  40.30  4.80  80 rms  -20
clip bubbles-4    490661  24.40  3.60  80 rms  -20
clip drain-1       80932   0.00  3.60  60 rms  -20
clip drain-2      117295  13.10  5.00  70 rms  -20
clip underwater-1 261002 142.00 23.40  40 rms  -20
clip underwater-2 261002  42.50 23.40  40 rms  -20
clip slosh-1      484187   0.20 23.40  50 rms  -20
clip slosh-2      484187  23.80 23.40  50 rms  -20
