#!/bin/bash
# Render one matched frame of every appearance with a prebuilt preview harness,
# for before/after comparisons of rendering changes (macOS only).
#
#   ./scripts/preview/appearance-frames.sh <pbpreview-binary> <out-dir> [--size WxH]
#
# Run from the root of the checkout the binary was built from: the harness
# finds its assets relative to the working directory. Uses the gallery's
# seed, frame and clock (see theme-shots.sh); Rally Painting uses a later
# frame so its accumulated strokes are compared too. Writes <appearance>.png.
set -euo pipefail

bin=$1 out=$2
shift 2
SIZE=1920x1080
while [ $# -gt 0 ]; do
  case "$1" in
    --size) SIZE=$2; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
SEED=42 FRAME=210 PAINTING_FRAME=3000 CLOCK=90

mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for appearance in classic blacklight living-court ink-and-paper rally-painting sun-faded-rec-league \
                  saturday-broadcast picture-reveal valentines halloween christmas fourth-of-july; do
  frame=$FRAME
  [ "$appearance" = rally-painting ] && frame=$PAINTING_FRAME
  "$bin" "$work/$appearance" $((frame / 30 + 1)) "$CLOCK" "--seed=$SEED" --doubles \
    "--appearance=$appearance" --motion=still "--frame=$frame" --widgets=Dallas "--size=$SIZE" >/dev/null
  cp "$(printf '%s/%s/frame_%05d.png' "$work" "$appearance" "$frame")" "$out/$appearance.png"
done
echo "wrote $(ls "$out" | wc -l | tr -d ' ') frames to $out"
