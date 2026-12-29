#!/usr/bin/env bats
# tools/autopilot.sh against stand-ins for gh and curl: gh answers from JSON files in $GH, runs
# --jq with the real jq like gh does, and logs every call that would change something.

load helpers

AUTOPILOT="$REPO_ROOT/tools/autopilot.sh"

setup() {
  setup_sandbox
  export GH="$SANDBOX/gh" GITHUB_REPOSITORY=vukkt/iglass
  unset DRY_RUN GITHUB_STEP_SUMMARY MOCK_GH_FAIL
  mkdir -p "$GH"
  : >"$GH/changes.log"
  local now
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # A repository where everything is fine: the latest release is out everywhere.
  echo '{"tagName": "v1.7.1", "name": "iglass 1.7.1: fixes", "publishedAt": "2026-11-15T08:12:35Z"}' >"$GH/release.json"
  echo '{"workflows": [{"id": 1, "name": "CI", "state": "active"}]}' >"$GH/workflows.json"
  echo '[{"name": "main", "commit": {"sha": "aaa"}}]' >"$GH/branches.json"
  echo '[]' | tee "$GH/prs-head.json" "$GH/prs-open.json" "$GH/issues.json" >/dev/null
  runs_json "$now" success main schedule >"$GH/runs.json"

  cat >"$MOCK_DIR/bin/gh" <<'SH'
#!/bin/bash
[[ -z "${MOCK_GH_FAIL:-}" || "$*" != *"$MOCK_GH_FAIL"* ]] || { echo "HTTP 502" >&2; exit 1; }
filter=. prev=
for arg in "$@"; do [[ "$prev" != --jq ]] || filter=$arg; prev=$arg; done
case "$*" in
  *"-X "* | "release create"* | "workflow run"* | "issue create"* | "issue edit"* | "issue close"*)
    echo "$*" >>"$GH/changes.log"; exit 0 ;;
  "release view"*) file=release ;;
  "run list"*) file=runs ;;
  "api repos/vukkt/iglass/actions/workflows"*) file=workflows ;;
  "api repos/vukkt/iglass/branches"*) file=branches ;;
  "pr list"*--head*) file=prs-head ;;
  "pr list"*) file=prs-open ;;
  "issue list"*) file=issues ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
jq -r "$filter" "$GH/$file.json"
SH
  cat >"$MOCK_DIR/bin/curl" <<'SH'
#!/bin/bash
case "$*" in
  *homebrew-tap*) echo '  url "https://github.com/vukkt/iglass/archive/refs/tags/v1.7.1.tar.gz"' ;;
  *) echo '{"hero": {"glance": [{"label": "Latest release", "value": "iglass 1.7.1 · fixes · November 2026"}]}}' ;;
esac
SH
  chmod +x "$MOCK_DIR/bin/gh" "$MOCK_DIR/bin/curl"
}

runs_json() { # CREATED CONCLUSION BRANCH EVENT
  jq -n --arg t "$1" --arg c "$2" --arg b "$3" --arg e "$4" '[{status: "completed", conclusion: $c,
    url: "https://example.com/run", workflowName: "CI", headBranch: $b, event: $e, createdAt: $t}]'
}

@test "autopilot: changes nothing when everything is fine" {
  run "$AUTOPILOT"
  assert_success_
  assert_output_has "Everything is running."
  [[ ! -s "$GH/changes.log" ]] || { cat "$GH/changes.log"; false; }
}

@test "autopilot: closes its issue once everything is fine, but not when GitHub can't be asked" {
  echo '[{"number": 7}]' >"$GH/issues.json"
  local call
  for call in "run list" "actions/workflows" "/branches" "pr list"; do
    MOCK_GH_FAIL=$call run "$AUTOPILOT"
    assert_failure_
    [[ ! -s "$GH/changes.log" ]] || { echo "after a failed $call:"; cat "$GH/changes.log"; false; }
  done
  run "$AUTOPILOT"
  assert_success_
  grep -q '^issue close 7 ' "$GH/changes.log"
}

@test "autopilot: reports a failed run on main, not one of a PR from a fork's main" {
  runs_json "$(date -u +%Y-%m-%dT%H:%M:%SZ)" failure main pull_request >"$GH/runs.json"
  run "$AUTOPILOT"
  assert_success_
  assert_output_has "Everything is running."
  runs_json "$(date -u +%Y-%m-%dT%H:%M:%SZ)" failure main push >"$GH/runs.json"
  run "$AUTOPILOT"
  assert_success_
  assert_output_has "ended in failure: https://example.com/run"
  grep -q '^issue create ' "$GH/changes.log"
}

@test "autopilot: deletes a merged PR's branch only when the PR had all its commits" {
  echo '[{"name": "main", "commit": {"sha": "aaa"}}, {"name": "fix", "commit": {"sha": "bbb"}}]' >"$GH/branches.json"
  # Commits pushed after the merge; a fork's branch with the same name; a new PR.
  local prs
  for prs in '[{"state": "MERGED", "headRefOid": "old", "isCrossRepository": false}]' \
    '[{"state": "MERGED", "headRefOid": "bbb", "isCrossRepository": true}]' \
    '[{"state": "OPEN", "headRefOid": "bbb", "isCrossRepository": false}, {"state": "MERGED", "headRefOid": "bbb", "isCrossRepository": false}]' \
    '[]'; do
    echo "$prs" >"$GH/prs-head.json"
    run "$AUTOPILOT"
    assert_success_
    [[ ! -s "$GH/changes.log" ]] || { echo "deleted with $prs"; false; }
  done
  echo '[{"state": "MERGED", "headRefOid": "bbb", "isCrossRepository": false}]' >"$GH/prs-head.json"
  DRY_RUN=1 run "$AUTOPILOT"
  assert_success_
  [[ ! -s "$GH/changes.log" ]] || false
  run "$AUTOPILOT"
  assert_success_
  grep -qx 'api -X DELETE repos/vukkt/iglass/git/refs/heads/fix --silent' "$GH/changes.log"
}
