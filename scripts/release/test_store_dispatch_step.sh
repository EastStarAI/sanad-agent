#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
workflow="$repo_root/.github/workflows/release.yml"
work="$(mktemp -d "${TMPDIR:-/tmp}/store-dispatch-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

ruby -ryaml -e '
  step = YAML.load_file(ARGV[0]).dig("jobs", "store-publication-dispatch", "steps").find { |s| s["name"] == "Dispatch the store workflow at the released tag" }
  abort("store dispatch step missing") unless step && !step["run"].to_s.strip.empty?
  print step["run"]
' "$workflow" > "$work/step.sh"

fake_bin="$work/bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
exit "${GH_EXIT_CODE:-0}"
GH
chmod +x "$fake_bin/gh"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

run_step() {
  local name="$1" mode="$2" candidate="$3" tag="$4" gh_exit="$5"
  local dir="$work/$name"
  mkdir -p "$dir"
  : > "$dir/gh.log"
  : > "$dir/summary.md"
  set +e
  PATH="$fake_bin:$PATH" \
    GH_LOG="$dir/gh.log" \
    GH_EXIT_CODE="$gh_exit" \
    GH_TOKEN="test-token" \
    GH_REPO="EastStarAI/sanad-agent" \
    RELEASE_TAG="v1.0.29" \
    PLAY_SWITCH="enabled" \
    APPSTORE_SWITCH="enabled" \
    CANDIDATE_MODE="$mode" \
    CANDIDATE_RUN_ID="$candidate" \
    TAG_RUN_ID="$tag" \
    GITHUB_STEP_SUMMARY="$dir/summary.md" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_REPOSITORY="EastStarAI/sanad-agent" \
    bash -e "$work/step.sh" > "$dir/stdout" 2> "$dir/stderr"
  local rc=$?
  set -e
  printf '%s\n' "$rc" > "$dir/rc"
}

case_call() {
  local name="$1" expected_id="$2"
  local dir="$work/$name"
  local calls
  calls="$(grep -c . "$dir/gh.log" || true)"
  [[ "$calls" == 1 ]] || fail "$name: expected 1 gh call, got $calls"
  grep -Fx -- "workflow run release-stores.yml --ref v1.0.29 -f release_run_id=$expected_id" "$dir/gh.log" >/dev/null ||
    fail "$name: unexpected gh call: $(tr '\n' ';' < "$dir/gh.log")"
  [[ "$(cat "$dir/rc")" == 0 ]] || fail "$name: step exited $(cat "$dir/rc")"
  grep -F -- "- Artifact run: $expected_id" "$dir/summary.md" >/dev/null ||
    fail "$name: summary must name artifact run $expected_id"
  grep -F "### Store publication dispatched" "$dir/summary.md" >/dev/null ||
    fail "$name: summary must record dispatched"
}

case_no_call() {
  local name="$1"
  local dir="$work/$name"
  [[ ! -s "$dir/gh.log" ]] || fail "$name: gh must not be called: $(cat "$dir/gh.log")"
  [[ "$(cat "$dir/rc")" == 0 ]] || fail "$name: step must exit 0, got $(cat "$dir/rc")"
  grep -F "### Store publication failed" "$dir/summary.md" >/dev/null ||
    fail "$name: summary must record failure"
  grep -F -- "- Artifact run: none" "$dir/summary.md" >/dev/null ||
    fail "$name: summary must report no artifact run"
  grep -F "::error::" "$dir/stdout" >/dev/null || fail "$name: stdout must carry an error annotation"
  grep -F "docs/operations/release_and_signing.md" "$dir/stdout" >/dev/null ||
    fail "$name: invalid-ID annotation must point to the recovery runbook"
  ! grep -F "release_run_id=999" "$dir/stdout" >/dev/null ||
    fail "$name: invalid-ID annotation must not guess the tag run id"
}

# Valid promotion names the verified candidate run.
run_step promote-valid promote 123456 999 0
case_call promote-valid 123456

# Rebuild, shadow and skipped candidate paths ignore any selected candidate id.
run_step rebuild-stale rebuild 123456 999 0
case_call rebuild-stale 999
run_step shadow-stale rebuild 123456 999 0
case_call shadow-stale 999
run_step skipped-candidate "" "" 999 0
case_call skipped-candidate 999

# Exact promote mode without a positive-integer candidate id makes no gh call.
run_step promote-empty promote "" 999 0
case_no_call promote-empty
run_step promote-zero promote 0 999 0
case_no_call promote-zero
run_step promote-malformed promote 12abc 999 0
case_no_call promote-malformed

# A gh failure is reported with the validated recovery command and stays nonfatal.
run_step gh-failure promote 123456 999 1
dir="$work/gh-failure"
[[ "$(grep -c . "$dir/gh.log" || true)" == 1 ]] || fail "gh-failure: expected 1 gh call"
grep -Fx -- "workflow run release-stores.yml --ref v1.0.29 -f release_run_id=123456" "$dir/gh.log" >/dev/null ||
  fail "gh-failure: unexpected gh call"
[[ "$(cat "$dir/rc")" == 0 ]] || fail "gh-failure: step must exit 0, got $(cat "$dir/rc")"
grep -F "### Store publication failed" "$dir/summary.md" >/dev/null || fail "gh-failure: summary must record failure"
grep -F "::error::Could not dispatch release-stores.yml at v1.0.29" "$dir/stdout" >/dev/null ||
  fail "gh-failure: stdout must carry the dispatch error annotation"
grep -F "gh workflow run release-stores.yml --repo EastStarAI/sanad-agent --ref v1.0.29 -f release_run_id=123456" "$dir/stdout" >/dev/null ||
  fail "gh-failure: annotation must carry the validated recovery command"

echo "Store dispatch step tests passed."
