#!/usr/bin/env bash
# Fixture test for scripts/ci/check_done_gates.rb.
#
# The checker exists so a writer cannot archive an unfinished task: a file the
# branch adds or moves into docs/plans/tasks/done/ with an open `- [ ]` gate
# must fail, while the archive's older open items stay recorded history. The
# negative cases are the point, so one scenario walks the full lifecycle:
# moved-with-open-gate fails (naming every open line), ticked passes, moved back
# passes, a modified old done file is ignored, a fenced example is not a gate,
# and a newly added done file fails again. The origin/main fallback is exercised
# because CI has no local main branch.
#
# Usage: test_done_gates.sh
# Exit:  0 every case passed, 1 a case failed.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
checker="$script_dir/check_done_gates.rb"

temp="$(mktemp -d "${TMPDIR:-/tmp}/sanad-done-gates.XXXXXX")"
trap 'rm -rf "$temp"' EXIT

fail() {
  echo "done-gate test: $*" >&2
  exit 1
}

# The real archive is the case CI enforces, and a passing run stays silent.
real_output="$(cd "$root" && "$checker" 2>&1)" ||
  fail "the current archive should pass"
[[ -z "$real_output" ]] || fail "a passing run should print nothing"

repo="$temp/repo"
mkdir -p "$repo"
git -C "$repo" init -q -b main
git -C "$repo" config user.email done-gate@example.invalid
git -C "$repo" config user.name "Done Gate Test"

write() {
  local path="$1"
  mkdir -p "$repo/$(dirname "$path")"
  cat >"$repo/$path"
}

commit() { git -C "$repo" add -A && git -C "$repo" commit -q -m "$1"; }
# Fixture runs resolve main/origin/main inside their own repository; an
# inherited CI BASE_SHA points at the real repository's object, not this one.
run() { (unset BASE_SHA; cd "$repo" && "$checker" "$@"); }

# main keeps an old archived file with an open gate: history, not this branch.
write docs/plans/tasks/done/100-old.md <<'EOF'
## Gates
- [ ] an old open gate is recorded history
EOF
commit base

git -C "$repo" switch -q -c work

# A task file still in the active folder with two open gates.
write docs/plans/tasks/200-moved.md <<'EOF'
## Gates
- [x] closed gate — a non-ASCII line must not depend on the machine's locale
- [ ] first open gate
- [ ] second open gate
EOF
commit active

git -C "$repo" mv docs/plans/tasks/200-moved.md docs/plans/tasks/done/200-moved.md
commit moved

# A moved file with open gates fails, naming the file and every open line.
expect_open_failure() {
  local description="$1" output
  if output="$(run 2>&1)"; then
    fail "$description should fail"
  fi
  grep -Fq 'docs/plans/tasks/done/200-moved.md' <<<"$output" ||
    fail "$description should name the moved file"
  grep -Fq 'first open gate' <<<"$output" ||
    fail "$description should name the first open line"
  grep -Fq 'second open gate' <<<"$output" ||
    fail "$description should name the second open line"
  if grep -Fq 'closed gate' <<<"$output"; then
    fail "$description should not name a closed gate"
  fi
}
expect_open_failure "a moved file with open gates"
LC_ALL=C expect_open_failure "a moved file with open gates under the C locale"

# CI has no local main: the origin/main fallback must select the same base.
main_sha="$(git -C "$repo" rev-parse main)"
git -C "$repo" update-ref refs/remotes/origin/main "$main_sha"
git -C "$repo" branch -q -D main
expect_open_failure "a moved file with only origin/main as the base"
git -C "$repo" branch -q main "$main_sha"

# Ticking the gates passes.
write docs/plans/tasks/done/200-moved.md <<'EOF'
## Gates
- [x] closed gate
- [x] first open gate
- [x] second open gate
EOF
commit ticked
run >/dev/null || fail "ticked gates should pass"

# Moving the file back out of the archive passes.
git -C "$repo" mv docs/plans/tasks/done/200-moved.md docs/plans/tasks/200-moved.md
commit moved-back
run >/dev/null || fail "a file moved back out of done/ should pass"

# A modified old done file with open gates is history, not this branch.
write docs/plans/tasks/done/100-old.md <<'EOF'
## Gates
- [ ] an old open gate is recorded history
- [ ] another old open gate
EOF
commit old-modified
run >/dev/null || fail "a modified old done file should pass"

# Renaming an old done file keeps its recorded gates as history.
git -C "$repo" mv docs/plans/tasks/done/100-old.md docs/plans/tasks/done/100-renamed.md
commit renamed-old
run >/dev/null || fail "a renamed old done file should pass"

# An item inside a fenced code block is an example, not a gate.
write docs/plans/tasks/done/300-fenced.md <<'EOF'
## Gates
- [x] real gate closed

```markdown
- [ ] fenced example only
```
EOF
commit fenced
run >/dev/null || fail "a fenced item should not be a gate"

# A newly added done file is checked like a moved one.
write docs/plans/tasks/done/400-added.md <<'EOF'
## Gates
- [ ] added file open gate
EOF
commit added
if output="$(run 2>&1)"; then
  fail "a newly added done file with an open gate should fail"
fi
grep -Fq 'docs/plans/tasks/done/400-added.md' <<<"$output" ||
  fail "a newly added done file should be named"
grep -Fq 'added file open gate' <<<"$output" ||
  fail "a newly added done file should name its open line"

echo 'Archived plan gate checks passed.'
