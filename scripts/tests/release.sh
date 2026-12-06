#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 - "$work" <<'PY'
import pathlib
import sys

workflow = pathlib.Path(".github/workflows/release.yml").read_text()
for name, filename in [
    ("Validate notarization credentials", "credentials"),
    ("Notarize and staple", "notarize"),
    ("Upload complete release as a draft", "draft-upload"),
]:
    step = workflow.split(f"      - name: {name}\n", 1)[1]
    lines = step.split("        run: |\n", 1)[1].splitlines()
    body = []
    for line in lines:
        if line and not line.startswith("          "):
            break
        body.append(line[10:])
    script = "\n".join(body)
    if filename == "notarize":
        script = script[script.index("notarize() {"):script.index("\n# Notarize the zipped")]
        script += '\nnotarize "fixture.zip"\n'
    pathlib.Path(sys.argv[1], filename + ".sh").write_text(script)
PY

cat > "$work/xcrun" <<'SH'
#!/bin/bash
set -euo pipefail
echo "$*" >> "$CALL_LOG"
case "$2" in
  history)
    if [[ "$SCENARIO" == unauthorized ]]; then
      echo "HTTP 401: Invalid credentials" >&2
      exit 1
    fi
    echo '{"history":[]}'
    ;;
  submit)
    if [[ "$SCENARIO" == submit-failure ]]; then
      echo "HTTP 401: Invalid credentials" >&2
      exit 1
    fi
    echo '{"id":"fixture-id"}'
    ;;
  wait) ;;
  *) exit 1 ;;
esac
SH
cat > "$work/gh" <<'SH'
#!/bin/bash
set -euo pipefail
[[ "$1" == release && "$2" == create ]]
printf '%s\n' "$@" >> "$CALL_LOG"
if [[ "$SCENARIO" == upload-failure ]]; then
  echo "Fixture upload failure" >&2
  exit 1
fi
SH
chmod +x "$work/xcrun" "$work/gh"
export PATH="$work:$PATH" CALL_LOG="$work/calls"
export APPLE_ID="test@example.invalid" APPLE_TEAM_ID="TESTTEAM"
export APPLE_APP_PASSWORD="test-placeholder"

check() {
  local script=$1 scenario=$2 expected_status=$3 expected_message=$4 status=0
  export SCENARIO=$scenario
  : > "$CALL_LOG"
  bash -e "$work/$script.sh" > "$work/output" 2>&1 || status=$?
  if [[ "$status" != "$expected_status" ]] ||
      { [[ -n "$expected_message" ]] && ! grep -Fq "$expected_message" "$work/output"; } ||
      grep -Eq 'Traceback|JSONDecodeError' "$work/output"; then
    cat "$work/output" >&2
    echo "FAIL: $script ($scenario)" >&2
    exit 1
  fi
}

APPLE_APP_PASSWORD="" check credentials missing 1 "Set APPLE_ID"
[[ ! -s "$CALL_LOG" ]]
check credentials unauthorized 1 "Apple notarization authentication failed"
grep -Fq "HTTP 401" "$work/output"
check credentials success 0 ""
grep -Fq "notarytool history" "$CALL_LOG"
check notarize submit-failure 1 "Notarization submission failed for fixture.zip"
grep -Fq "HTTP 401" "$work/output"
! grep -Fq "notarytool wait" "$CALL_LOG"
check notarize success 0 "Submitted fixture.zip as fixture-id"
grep -Fq "notarytool wait fixture-id" "$CALL_LOG"
echo "All macOS notarization regression checks passed"
export RUNNER_TEMP="$work" RELEASE_TAG="v2.3" RELEASE_NOTES="macOS installation instructions"
touch "$work/first.dmg" "$work/portable build.zip"
export ASSET_FILES
ASSET_FILES=$(printf '%s\n' "$work/first.dmg" "$work/portable build.zip")
check draft-upload success 0 ""
[[ "$(sed -n '3p' "$CALL_LOG")" == "$RELEASE_TAG" ]]
[[ "$(sed -n '4p' "$CALL_LOG")" == "$work/first.dmg" ]]
[[ "$(sed -n '5p' "$CALL_LOG")" == "$work/portable build.zip" ]]
grep -Fxq -- '--draft' "$CALL_LOG"
grep -Fxq -- '--verify-tag' "$CALL_LOG"
[[ "$(cat "$work/release-notes.md")" == "$RELEASE_NOTES" ]]
check draft-upload upload-failure 1 "Fixture upload failure"
ASSET_FILES="$work/missing.dmg" check draft-upload success 1 "Missing release asset"
[[ ! -s "$CALL_LOG" ]]
echo "All draft release upload regression checks passed"

python3 - <<'INSTALLER'
import os
import xml.etree.ElementTree as ET

def check(condition, message):
    if not condition:
        raise SystemExit(f"FAIL: installer: {message}")

root = ET.parse("installer/Distribution.xml").getroot()
choices = {c.get("id"): c for c in root.findall("choice")}
outline = [line.get("choice") for line in root.find("choices-outline")]
check(outline == ["screensaver", "photos-helper"], "Installer must offer the screensaver and the Photos helper")
saver, helper = choices["screensaver"], choices["photos-helper"]
check(saver.get("enabled") == "false" and saver.get("selected") == "true", "Screensaver choice must be required")
check(helper.get("start_selected") == "true" and helper.get("start_enabled") == "true", "Photos helper must be opt-out")
check(root.find("options").get("customize") == "always", "Installer must show the choices")
refs = {r.get("id"): (r.text or "").strip() for r in root.findall("pkg-ref") if r.text}
check(refs == {
    "com.pickleball.screensaver.pkg": "PickleballScreensaver-component.pkg",
    "com.pickleball.screensaver.photos-helper.pkg": "PickleballPhotos-component.pkg",
}, "Installer package references must match the Makefile")
makefile = open("Makefile").read()
for name in refs.values():
    check(name in makefile, f"Makefile does not build {name}")
check(os.access("installer/helper-scripts/postinstall", os.X_OK), "Helper postinstall must be executable")
print("All installer checks passed")
INSTALLER

ruby - <<'RUBY'
require 'yaml'

def check(condition, message)
  abort "FAIL: release workflow: #{message}" unless condition
end

def load_workflow(name)
  YAML.load_file(".github/workflows/#{name}.yml")
end

release = load_workflow('release')
regressions = load_workflow('regressions')
jobs = release.fetch('jobs')
publisher = jobs.fetch('publish')
check(jobs.keys.sort == ['macos', 'publish'], 'Release must build macOS only')
check(Dir.glob('.github/workflows/*.yml').map { |path| File.basename(path) }.sort == ['regressions.yml', 'release.yml'], 'Unexpected workflows')
check(release.fetch('permissions') == {'contents' => 'read'}, 'Build permissions must be read-only')
check(publisher.fetch('permissions') == {'contents' => 'write'}, 'Only publisher needs write permission')
check(jobs.select { |_, job| job.dig('permissions', 'contents') == 'write' }.keys == ['publish'], 'Competing writer')
check(publisher.fetch('needs') == ['macos'], 'Publish must wait for the macOS build')
check(publisher.fetch('if') == "github.event_name == 'push' && startsWith(github.ref, 'refs/tags/')", 'Manual runs must never publish')
check(!jobs.fetch('macos').key?('if'), 'Every run must build macOS')
check(release.fetch('concurrency').fetch('cancel-in-progress') == false, 'Do not cancel an active release')
check(release.fetch('on', release[true]).dig('push', 'tags') == ['v*'], 'New version tags must trigger releases')
check(release.fetch('on', release[true]).key?('workflow_dispatch'), 'Missing manual dry run')

steps = publisher.fetch('steps')
downloads = steps.select { |step| step['uses'] == 'actions/download-artifact@v4' }
check(downloads.map { |step| step.fetch('with').fetch('name') } == ['PickleballScreensaver-macos'], 'Publisher must download exactly the macOS packages')
inventory = steps.find { |step| step['id'] == 'assets' }
check(inventory && inventory.fetch('run').include?('cmp -s'), 'Versionless assets must be checked against versioned ones')
upload = steps.find { |step| step.fetch('run', '').include?('gh release create') }
check(upload.fetch('run').include?('--draft --verify-tag'), 'Upload must stay private and never create a tag')
check(!upload.fetch('run').include?('--clobber'), 'Do not overwrite release assets')
check(upload.fetch('run').include?('"${assets[@]}"'), 'Upload must pass the exact audited file list')
check(upload.fetch('env').fetch('ASSET_FILES') == '${{ steps.assets.outputs.files }}', 'Upload must use audited inventory')
check(steps.first.fetch('uses') == 'actions/checkout@v4', 'Publisher must use the tagged source')
check(steps[1].fetch('run').include?('already exists'), 'Refuse existing releases before uploads')
check(steps.index(inventory) < steps.index(upload), 'Validate inventory before uploading')
check(steps.last.fetch('run') == 'gh release edit "$RELEASE_TAG" --draft=false --latest', 'Public promotion must be last')
publishers = [release, regressions].flat_map do |workflow|
  workflow.fetch('jobs').values.flat_map { |job| job.fetch('steps', []) }.select { |step| step.fetch('run', '').include?('gh release create') }
end
check(publishers.length == 1, 'Only Release may own publication')
['push', 'pull_request'].each do |event|
  check(regressions.fetch('on', regressions[true]).fetch(event).fetch('paths').include?('.github/workflows/release.yml'), 'Release changes must trigger regression checks')
end
puts 'All release workflow checks passed'
RUBY
