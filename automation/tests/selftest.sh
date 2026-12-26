#!/usr/bin/env bash
# Runs comparison-refresh.sh against a fake gh. No network.
# shellcheck disable=SC2016 # backticks and $ in single quotes are literal here
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/gh" <<'F'
#!/usr/bin/env bash
case "$*" in
*"api repos/o/gone"*) exit 1 ;;
"api repos/o/moved --jq"*) printf 'new/moved\ttrue\n' ;;
"api repos/o/"*"/compare/"*) echo 7 ;;
"api repos/o/"*"/commits?path=p&since=2026-01-02T00:00:00Z"*) echo 3 ;;
"api repos/o/ok --jq"*) printf 'o/ok\tfalse\n' ;;
"issue list"*) echo "$FAKE_ISSUES" ;;
"issue "*) printf '%s\n' "$*" >>"$FAKE_LOG" ;;
*) echo "unexpected gh call: $*" >&2; exit 9 ;;
esac
F
chmod +x "$tmp/gh"
export PATH="$tmp:$PATH" FAKE_LOG="$tmp/log" FAKE_ISSUES='[]' GITHUB_REPOSITORY=me/skills COMPARISON_SOURCES="$tmp/s.json"
sources() { jq -n --argjson r "$1" '{read_on: "2026-01-02", repositories: $r, documents: [{tool: "Docs", url: "https://d"}]}' >"$tmp/s.json"; }
run() { : >"$FAKE_LOG"; rc=0; bash "$here/../comparison-refresh.sh" >"$tmp/out" 2>&1 || rc=$?; }
check() { local what="$1"; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; cat "$tmp/out" "$FAKE_LOG"; exit 1; fi; }

sources '[{"tool":"A","repo":"o/ok","commit":"abc"},{"tool":"B","repo":"o/ok","commit":"abc","path":"p"},{"tool":"C","repo":"o/moved","commit":"abc"}]'
run
check "every source checked: exit 0" [ "$rc" = 0 ]
check "a new issue, assigned to the owner" grep -q -- "issue create .*" "$FAKE_LOG"
check "assignee is the owner" grep -q -- "--assignee me" "$FAKE_LOG"
check "commits since the one read" grep -qF "| A | [7](https://github.com/o/ok/compare/abc...HEAD) | |" "$FAKE_LOG"
check "a folder counts its own commits" grep -qF "| B | [3](https://github.com/o/ok/commits/HEAD/p) | |" "$FAKE_LOG"
check "moved and archived are said" grep -qF 'Moved to `new/moved`. **Archived.**' "$FAKE_LOG"

FAKE_ISSUES='[{"number":4,"title":"other"},{"number":5,"title":"Comparison refresh: autopilot README"}]' run
check "an open issue is updated" grep -q "issue edit 5" "$FAKE_LOG"
check "and no second one is opened" bash -c '! grep -q "issue create" "$FAKE_LOG"'

sources '[{"tool":"A","repo":"o/ok","commit":"abc"},{"tool":"G","repo":"o/gone","commit":"abc"}]'
run
check "a source that is gone fails the run" [ "$rc" = 1 ]
check "after the issue names it" grep -q "| G | \[?\].*Could not be checked" "$FAKE_LOG"

DRY_RUN=1 run
check "a dry run writes nothing" [ ! -s "$FAKE_LOG" ]
