#!/bin/bash
set -euo pipefail
preview=$1
work=$2

expect_invalid() {
  local expected=$1 status=0
  shift
  "$preview" "$work/invalid" "$@" --sim-only >"$work/invalid.log" 2>&1 || status=$?
  if [[ "$status" != 2 ]] || ! grep -Fq -- "$expected" "$work/invalid.log"; then
    cat "$work/invalid.log" >&2
    echo "FAIL: preview must reject invalid arguments with a usage error" >&2
    exit 1
  fi
}

expect_invalid "--frame must identify" 0.375 90 --fps=4 --sample-every=1 --frame=1
expect_invalid "--frame must identify" 0.625 90 --fps=4 --sample-every=2 --frame=1
expect_invalid "--frame must identify" 0.625 90 --fps=4 --sample-every=2 --frame=9223372036854775807
expect_invalid "duration must contain" 0.1 90 --fps=4 --frame=0
expect_invalid "duration must contain" 1e308 90 --fps=4 --frame=0
expect_invalid "unknown --appearance" 1 90 --appearance=invalid
expect_invalid "bad --date" 1 90 --date=yesterday
expect_invalid "unknown --profile" 1 90 --profile=invalid
expect_invalid "--local-time must be HH:MM" 1 90 --weather=61 --local-time=25:00
expect_invalid "unknown --widgets" 1 90 --widgets=Atlantis

flags=(--fps=4 --sample-every=1 --seed=42 --classic --doubles --motion=still --size=320x180)
"$preview" "$work/first" 0.375 0 "${flags[@]}" --frame=0
"$preview" "$work/last" 0.625 0 "${flags[@]}" --frame=1
if [[ ! -f "$work/first/frame_00000.png" || ! -f "$work/last/frame_00001.png" ||
      -e "$work/last/frame_00000.png" ]]; then
  echo "FAIL: valid fractional-duration previews did not write exactly the selected frames" >&2
  exit 1
fi

TZ=UTC "$preview" "$work/utc" 0.25 0 "${flags[@]}" --frame=0 \
  -AppleLocale en_US -AppleLanguages '(en)'
TZ=Pacific/Honolulu "$preview" "$work/buddhist" 0.25 0 "${flags[@]}" --frame=0 \
  -AppleLocale 'th_TH@calendar=buddhist' -AppleLanguages '(th)'
TZ=Asia/Tokyo "$preview" "$work/japanese" 0.25 0 "${flags[@]}" --frame=0 \
  -AppleLocale 'fr_FR@calendar=japanese' -AppleLanguages '(fr)' -AppleICUForce24HourTime YES
for profile in buddhist japanese; do
  if ! cmp "$work/utc/frame_00000.png" "$work/$profile/frame_00000.png"; then
    echo "FAIL: seeded preview changed across locale, calendar, or time zone" >&2
    exit 1
  fi
done
"$preview" "$work/profile" 30 0 "${flags[@]}" --profile=fast-hands --sim-only --stats >"$work/profile.log"
grep -Fq "rally " "$work/profile.log"
"$preview" "$work/rotation" 2 0 "${flags[@]}" --rotation=classic,blacklight \
  --rotation-minutes=1 --sim-only
"$preview" "$work/weather" 0.25 0 "${flags[@]}" --weather=61 --local-time=07:00 --frame=0
holidays=(valentines halloween christmas fourth-of-july)
for appearance in classic blacklight living-court ink-and-paper rally-painting sun-faded-rec-league saturday-broadcast picture-reveal "${holidays[@]}"; do
  "$preview" "$work/$appearance" 8 55 --seed=42 --appearance="$appearance" \
    --motion=standard --size=320x180 --sample-every=60 --frame=7
  "$preview" "$work/$appearance-repeat" 8 55 --seed=42 --appearance="$appearance" \
    --motion=standard --size=320x180 --sample-every=60 --frame=7
  cmp "$work/$appearance/frame_00007.png" "$work/$appearance-repeat/frame_00007.png"
done
for appearance in blacklight living-court ink-and-paper rally-painting sun-faded-rec-league saturday-broadcast picture-reveal "${holidays[@]}"; do
  if cmp -s "$work/classic/frame_00007.png" "$work/$appearance/frame_00007.png"; then
    echo "FAIL: $appearance has no visible appearance change" >&2
    exit 1
  fi
done
# Sample weather and tournament cards are deterministic and actually draw
for run in widgets widgets-repeat; do
  "$preview" "$work/$run" 8 55 --seed=42 --appearance=classic --widgets=Denver \
    --motion=standard --size=320x180 --sample-every=60 --frame=7
done
cmp "$work/widgets/frame_00007.png" "$work/widgets-repeat/frame_00007.png"
if cmp -s "$work/classic/frame_00007.png" "$work/widgets/frame_00007.png"; then
  echo "FAIL: --widgets drew no weather or tournament cards" >&2
  exit 1
fi
# Holiday Auto wears each holiday for its whole month and is Classic otherwise
auto_check() {   # auto_check <date> <expected appearance>
  local date=$1 expected=$2
  "$preview" "$work/auto-$date" 8 55 --seed=42 --appearance=holiday-auto --date="$date" \
    --motion=standard --size=320x180 --sample-every=60 --frame=7
  "$preview" "$work/expect-$date" 8 55 --seed=42 --appearance="$expected" --date="$date" \
    --motion=standard --size=320x180 --sample-every=60 --frame=7
  if ! cmp "$work/auto-$date/frame_00007.png" "$work/expect-$date/frame_00007.png"; then
    echo "FAIL: holiday-auto on $date does not match $expected" >&2
    exit 1
  fi
}
auto_check 2026-02-27 valentines
auto_check 2026-07-01 fourth-of-july
auto_check 2026-10-05 halloween
auto_check 2026-12-31 christmas
auto_check 2026-03-05 classic
echo "All preview regression checks passed"
