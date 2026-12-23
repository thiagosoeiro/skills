#!/usr/bin/env bash
# =============================================================================
# autopilot.sh — turns a brief into reviewed, tested, merged pull requests, one phase at a time.
#
# Split of responsibilities (the why is in ../README.md):
#   - This script is DETERMINISTIC: it plans once, then picks phase and task, creates the branch,
#     runs the gates, reviews, opens the PR, waits for CI, merges and decides when to stop.
#   - Each `claude -p` is a ZERO-CONTEXT session that does ONE thing (plan, a task, a fix, a review),
#     then exits. The end of the process discards the context.
#   - Nothing a session claims is accepted without verification: branch, history, clean tree,
#     Conventional Commits, author, checkboxes, acceptance criteria, local-only paths, blocked terms,
#     integrity of protected files and gates are checked here, by code.
#   - Before the PR, a READ-ONLY session reviews the whole phase diff; blocking findings go back
#     to a fix session, then the gates and the review run again.
#
# State: the code lives in git; everything else lives in .autopilot/ (brief, spec, plan, logs),
# which git never sees (.git/info/exclude). Untracked files survive branch switches, so the loop is
# resumable: run it again and it continues where it stopped. The plan is also copied outside the
# repository after every task and phase (AUTOPILOT_PLAN_BACKUP_DIR): that is the recovery path.
# =============================================================================
# Backticks inside single quotes are Markdown for reports and prompts, not command substitution.
# shellcheck disable=SC2016
set -Eeuo pipefail
shopt -s nullglob
# Bash 5.2+: without this, `&` in the replacement of ${var//x/y} becomes the matched pattern.
shopt -u patsub_replacement 2>/dev/null || true

if [[ ${BASH_VERSINFO[0]} -lt 4 || (${BASH_VERSINFO[0]} -eq 4 && ${BASH_VERSINFO[1]} -lt 4) ]]; then
	echo "autopilot: bash 4.4 or newer is required (macOS: brew install bash)" >&2
	exit 1
fi

readonly AUTOPILOT_VERSION="0.3.1"
# Where the skill is published: the AI-usage document links its prompts at this version's tag.
readonly SKILL_REPO_URL="https://github.com/thiagosoeiro/skills"
readonly SKILL_AUTHOR="thiagosoeiro"
readonly SKILL_PATH="plugins/autopilot/skills/autopilot"

# ----------------------------------------------------------------- exit codes
readonly EXIT_OK=0
readonly EXIT_USAGE=1       # wrong usage or unmet precondition
readonly EXIT_BLOCKED=2     # a session declared a blocker that needs the owner
readonly EXIT_EXHAUSTED=3   # attempts exhausted without passing verification
readonly EXIT_DELIVERY=4    # push, PR, CI or merge failed
readonly EXIT_BUDGET=5      # total budget reached
readonly EXIT_DISK=6        # free space below AUTOPILOT_MIN_FREE_GB even after cleaning Docker
readonly EXIT_INTERRUPTED=130

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
# The installed script (a run executes from a snapshot in .autopilot/bin; messages point at the original).
ORIGIN_SCRIPT="${AUTOPILOT_ORIGIN:-$SCRIPT_PATH}"
# prompts/, schemas/ and templates/ sit next to scripts/ (also inside a run snapshot).
ASSETS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# The target is the git repository of the current directory (AUTOPILOT_REPO overrides it). `cd`
# instead of `git -C <path>`: with MSYS_NO_PATHCONV=1, native Windows git does not understand /tmp/x.
TARGET_DIR="$(cd "${AUTOPILOT_REPO:-$PWD}" 2>/dev/null && pwd)" || {
	echo "autopilot: AUTOPILOT_REPO does not exist: ${AUTOPILOT_REPO:-}" >&2
	exit 1
}
REPO_ROOT=""
STATE_DIR=""
CONFIG_FILE=""
readonly STATE_REL=".autopilot"
readonly PLAN_DIR="$STATE_REL/plan"
# Where every delivered phase commits a copy of the spec and plan (tracked, unlike the plan itself).
readonly PUBLISHED_PLAN_REL="docs/plan"

# ----------------------------------------------------------------- configuration
# Everything can be overridden by environment variables; the flags of `run` take precedence.
BASE_BRANCH="${AUTOPILOT_BASE_BRANCH:-main}"
REMOTE="${AUTOPILOT_REMOTE:-origin}"
CLAUDE_BIN="${AUTOPILOT_CLAUDE_BIN:-claude}"
MODEL="${AUTOPILOT_MODEL:-}"
EFFORT="${AUTOPILOT_EFFORT:-}"
# Window, in tokens, used by the session's automatic compaction (CLAUDE_CODE_AUTO_COMPACT_WINDOW).
# With a 1M window, a long session never compacts and re-reads a huge context on every call.
# With 200k it compacts near 170k; task continuity comes from git and the plan. `0` = model window.
COMPACT_WINDOW="${AUTOPILOT_COMPACT_WINDOW:-200000}"
PERMISSION_MODE="${AUTOPILOT_PERMISSION_MODE:-auto}"
MAX_ATTEMPTS="${AUTOPILOT_MAX_ATTEMPTS:-3}"
SESSION_TIMEOUT="${AUTOPILOT_SESSION_TIMEOUT:-7200}"
SESSION_BUDGET_USD="${AUTOPILOT_SESSION_BUDGET_USD:-}"
GATE_TIMEOUT="${AUTOPILOT_GATE_TIMEOUT:-3600}"
CI_TIMEOUT="${AUTOPILOT_CI_TIMEOUT:-3600}"
TRANSIENT_MAX_WAIT="${AUTOPILOT_TRANSIENT_MAX_WAIT:-21600}"
TRANSIENT_MARGIN="${AUTOPILOT_TRANSIENT_MARGIN:-60}"
MIN_FREE_GB="${AUTOPILOT_MIN_FREE_GB:-10}"
BUILD_CACHE_MAX="${AUTOPILOT_BUILD_CACHE_MAX:-5GB}"
MAX_SESSIONS="${AUTOPILOT_MAX_SESSIONS:-200}"
# Local-only paths bigger than this are guarded against commits but not hashed around each session.
PROTECT_MAX_MB="${AUTOPILOT_PROTECT_MAX_MB:-50}"
NOTIFY_CMD="${AUTOPILOT_NOTIFY_CMD:-}"
QUIET="${AUTOPILOT_QUIET:-0}"
# Multi-account setups. Empty: the gh token of the remote's owner when that account is logged in to gh,
# otherwise gh's active account. "owner": the remote owner's token, required, and the git author identity
# must contain that login. A login: that account's token.
GH_ACCOUNT="${AUTOPILOT_GH_ACCOUNT:-}"
COMMIT_TRAILER="${AUTOPILOT_COMMIT_TRAILER-Co-Authored-By: Claude <noreply@anthropic.com>}"
PR_FOOTER="${AUTOPILOT_PR_FOOTER-🤖 Generated with [Claude Code](https://claude.com/claude-code)}"
readonly DEFAULT_BUDGET_USD=25

# Flags of `run` (empty = not given; the config and then the defaults fill them).
OPT_ONLY_PHASE=""
OPT_UNTIL_PHASE=""
OPT_MAX_PHASES=""
OPT_NO_MERGE=0
OPT_NO_ATTRIBUTION=0
OPT_LOCAL=""
OPT_BUDGET=""
OPT_SKIP_P1=0
OPT_DRY_RUN=0
# Effective settings (resolve_settings).
LOCAL=0
SELF_CONTAINED=0
TOTAL_BUDGET_USD=""
PLAN_ONLY=0

# Run state.
RUN_ID="${AUTOPILOT_RUN_ID:-$(date '+%Y%m%d-%H%M%S')-$$}"
RUN_LOG=""
LOCK_DIR=""
SESSIONS_STARTED=0
EXPECTED_EMAIL=""
GH_USER=""
GH_USER_WHY=""
REPORT_WRITTEN=0
NEEDS_DOCKER=0
ENVIRONMENT_NOTES=""

# Layered safeguards: what a session must not be able to do even if it tries.
# The script also verifies the outcome (branch, ancestry, local-only paths, file integrity).
readonly DISALLOWED_TOOLS=(
	"AskUserQuestion" "EnterPlanMode" "ExitPlanMode" "EnterWorktree" "ExitWorktree"
	"PushNotification" "CronCreate" "ScheduleWakeup" "RemoteTrigger" "PowerShell"
	"Bash(git push)" "Bash(git push *)" "Bash(git merge *)" "Bash(git rebase *)"
	"Bash(git reset --hard *)" "Bash(git switch *)" "Bash(git checkout -b *)"
	"Bash(git branch -D *)" "Bash(gh *)" "Bash(git add -f *)" "Bash(git add --force *)"
)
# The planning session writes only under .autopilot/: it neither commits nor stages.
readonly PLAN_DISALLOWED_TOOLS=("Bash(git commit *)" "Bash(git add *)" "Bash(git stash *)" "Bash(git checkout *)")
readonly CONVENTIONAL_RE='^(feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert)(\([a-z0-9][a-z0-9._/-]*\))?!?: [^ ].*'
# Always local-only, whatever .git/info/exclude says.
readonly ALWAYS_LOCAL_ONLY=("/$STATE_REL/" "/CLAUDE.local.md")
# Files only the owner changes, hashed before and after every session and restored if touched.
readonly STATE_PROTECTED=("$STATE_REL/bin" "$STATE_REL/config" "$STATE_REL/input" "$STATE_REL/templates" "$STATE_REL/spec.md" "$STATE_REL/owner-log.md" "CLAUDE.local.md")

# Built by load_privacy from .git/info/exclude, the config and CLAUDE.local.md.
LOCAL_ONLY_PATTERNS=()
LOCAL_ONLY_RE=""
PROTECTED_PATHS=()
DENY_RULES=()
BLOCKED_FILE=""    # fixed strings (one per line) no commit message or tracked file may contain
PR_BLOCKED_FILE="" # the same plus wording that describes the tooling instead of the change

# =============================================================================
# utilities
# =============================================================================
if [[ -t 2 ]]; then
	C_RED=$'\e[31m' C_GRN=$'\e[32m' C_YEL=$'\e[33m' C_BLU=$'\e[34m' C_RST=$'\e[0m'
else
	C_RED="" C_GRN="" C_YEL="" C_BLU="" C_RST=""
fi

_log() {
	local color="$1" level="$2"
	shift 2
	local line
	line="$(date '+%Y-%m-%d %H:%M:%S') [$level] $*"
	printf '%s%s%s\n' "$color" "$line" "$C_RST" >&2
	if [[ -n $RUN_LOG ]]; then printf '%s\n' "$line" >>"$RUN_LOG"; fi
}
info() { _log "$C_BLU" info "$@"; }
ok() { _log "$C_GRN" ok "$@"; }
warn() { _log "$C_YEL" warn "$@"; }
error() { _log "$C_RED" error "$@"; }

die() {
	local code="$1"
	shift
	error "$@"
	[[ $code != "$EXIT_BLOCKED" ]] || owner_log "stopped for an owner decision: $*" || true
	write_stop_report "$code" "$*" || true
	notify "autopilot stopped (code $code): $*"
	exit "$code"
}

# The owner's part in the run, for the AI-usage document: settings chosen and stops for a decision.
owner_log() {
	[[ -n $STATE_DIR && -d $STATE_DIR ]] || return 0
	printf -- '- %s: %s\n' "$(date '+%Y-%m-%d %H:%M')" "$*" >>"$STATE_DIR/owner-log.md"
}

notify() {
	[[ -n $NOTIFY_CMD ]] || return 0
	AUTOPILOT_MSG="$1" bash -c "$NOTIFY_CMD" >/dev/null 2>&1 || warn "AUTOPILOT_NOTIFY_CMD failed"
}

require_cmd() {
	local c
	for c in "$@"; do
		command -v "$c" >/dev/null 2>&1 || die "$EXIT_USAGE" "required command missing: $c$(install_hint "$c")"
	done
}

install_hint() {
	case "$1" in
	jq) echo " (Windows: winget install jqlang.jq · Debian/Ubuntu: apt install jq · macOS: brew install jq)" ;;
	gh) echo " (https://cli.github.com; or run with --local)" ;;
	claude) echo " (https://code.claude.com; or set AUTOPILOT_CLAUDE_BIN)" ;;
	timeout | sha256sum) echo " (macOS: brew install coreutils)" ;;
	*) echo "" ;;
	esac
}

# macOS ships gtimeout/shasum instead of timeout/sha256sum (coreutils and perl).
portability_shims() {
	if ! command -v timeout >/dev/null 2>&1 && command -v gtimeout >/dev/null 2>&1; then
		timeout() { gtimeout "$@"; }
	fi
	if ! command -v sha256sum >/dev/null 2>&1 && command -v shasum >/dev/null 2>&1; then
		sha256sum() { shasum -a 256 "$@"; }
	fi
}

is_uint() { [[ $1 =~ ^[0-9]+$ ]]; }
is_number() { [[ $1 =~ ^[0-9]+([.][0-9]+)?$ ]]; }
is_windows() { [[ $(uname -s) == MINGW* || $(uname -s) == MSYS* || $(uname -s) == CYGWIN* ]]; }

# Replaces {{KEY}} with value. Usage: render <template> KEY=value ...
render() {
	local text pair key value
	text="$(cat "$1")"
	shift
	for pair in "$@"; do
		key="${pair%%=*}"
		value="${pair#*=}"
		text="${text//"{{$key}}"/"$value"}"
	done
	printf '%s\n' "$text"
}

# Prepends tools often installed outside the default PATH (Go on Windows, winget aliases).
augment_path() {
	local d
	for d in "/c/Program Files/Go/bin" "$HOME/go/bin" "${LOCALAPPDATA:-}/Microsoft/WinGet/Links"; do
		[[ -n $d && -d $d && ":$PATH:" != *":$d:"* ]] && PATH="$d:$PATH"
	done
	export PATH
}

# Sets REPO_ROOT and everything derived from it.
set_repo() {
	# One spelling for the root: native git on Windows says D:/x, the shell says /d/x.
	REPO_ROOT="$(cd "$1" && pwd)"
	STATE_DIR="$REPO_ROOT/$STATE_REL"
	CONFIG_FILE="$STATE_DIR/config"
	BLOCKED_FILE="$STATE_DIR/blocked-strings"
	PR_BLOCKED_FILE="$STATE_DIR/pr-blocked-strings"
	PLAN_BACKUP_ROOT="${AUTOPILOT_PLAN_BACKUP_DIR:-$HOME/.autopilot-backups/$(basename "$REPO_ROOT")}"
}

require_repo() {
	[[ -n $REPO_ROOT ]] || die "$EXIT_USAGE" "$TARGET_DIR is not inside a git repository; run \`autopilot start <brief>\` here to create one"
}

# ----------------------------------------------------------------- config (.autopilot/config)
config_get() { if [[ -f $CONFIG_FILE ]]; then sed -n "s/^$1=//p" "$CONFIG_FILE" | tail -1; fi; }
config_set() {
	mkdir -p "$STATE_DIR"
	local tmp="$CONFIG_FILE.tmp.$$"
	{
		grep -v "^$1=" "$CONFIG_FILE" 2>/dev/null || true
		printf '%s=%s\n' "$1" "$2"
	} >"$tmp" && mv "$tmp" "$CONFIG_FILE"
}
config_add() { # key value — appends to a comma-free list stored one value per line in .autopilot/<key>
	local f="$STATE_DIR/$1"
	[[ -n $2 ]] || return 0
	grep -qxF -- "$2" "$f" 2>/dev/null || printf '%s\n' "$2" >>"$f"
}

# Flag > environment > config > default. Called again after planning, which may fill the config.
resolve_settings() {
	local v
	v="${OPT_LOCAL:-$(config_get local)}"
	if [[ -n $v ]]; then LOCAL="$v"; elif has_remote; then LOCAL=0; else LOCAL=1; fi
	SELF_CONTAINED="$(config_get self_contained)"
	SELF_CONTAINED="${SELF_CONTAINED:-0}"
	TOTAL_BUDGET_USD="${OPT_BUDGET:-${AUTOPILOT_TOTAL_BUDGET_USD:-$(config_get budget_usd)}}"
	TOTAL_BUDGET_USD="${TOTAL_BUDGET_USD:-$DEFAULT_BUDGET_USD}"
	PLAN_ONLY="$(config_get plan_only)"
	PLAN_ONLY="${PLAN_ONLY:-0}"
	# Attribution off (flag or brief) empties both, unless the environment sets them, even to "".
	if [[ $(config_get attribution) == 0 ]]; then
		COMMIT_TRAILER="${AUTOPILOT_COMMIT_TRAILER-}"
		PR_FOOTER="${AUTOPILOT_PR_FOOTER-}"
	fi
}

# =============================================================================
# privacy: local-only paths, deny rules, protected files and blocked strings
# =============================================================================
exclude_file() { (cd "$REPO_ROOT" && git rev-parse --git-path info/exclude); }

ensure_excluded() { # pattern... — appends to .git/info/exclude what is not there yet
	local f p
	f="$REPO_ROOT/$(exclude_file)"
	mkdir -p "$(dirname "$f")"
	touch "$f"
	for p in "$@"; do
		[[ -n $p ]] || continue
		grep -qxF -- "$p" "$f" || printf '%s\n' "$p" >>"$f"
	done
}

# The local-only patterns: every line of .git/info/exclude plus the always-local-only ones.
local_only_patterns() {
	local line
	{
		printf '%s\n' "${ALWAYS_LOCAL_ONLY[@]}"
		cat "$REPO_ROOT/$(exclude_file)" 2>/dev/null || true
	} | while IFS= read -r line; do
		line="${line%$'\r'}"
		line="${line%"${line##*[![:space:]]}"}"
		[[ -z $line || $line == \#* ]] && continue
		if [[ $line == \!* ]]; then
			# shortcut: negations are not modelled; the path stays guarded by its broader pattern.
			continue
		fi
		printf '%s\n' "$line"
	done | awk '!seen[$0]++'
}

# One gitignore pattern -> an ERE that matches repository-relative paths at or under it.
glob_to_ere() {
	local p="$1" anchored=0 dir_only=0 re
	[[ $p == */ ]] && {
		dir_only=1
		p="${p%/}"
	}
	[[ $p == */* ]] && anchored=1
	p="${p#/}"
	re="$(printf '%s' "$p" | sed -e 's/[.+(){}|^$]/\\&/g' \
		-e 's#\*\*/#%%A%%#g' -e 's#/\*\*#%%B%%#g' -e 's#\*\*#%%C%%#g' \
		-e 's#\*#[^/]*#g' -e 's#?#[^/]#g' \
		-e 's#%%A%%#(.*/)?#g' -e 's#%%B%%#(/.*)?#g' -e 's#%%C%%#.*#g')"
	if [[ $anchored -eq 1 ]]; then re="^$re"; else re="(^|/)$re"; fi
	if [[ $dir_only -eq 1 ]]; then re="$re/"; else re="$re(/|\$)"; fi
	printf '%s\n' "$re"
}

# Read and Edit deny rules (Edit covers Write) for one pattern. .autopilot/ is the exception: the
# sessions read the spec and the plan and mark the plan's checkboxes, so only its local-only parts are denied.
deny_rules_for() {
	local p="$1" base
	case "$p" in
	"/$STATE_REL/" | "/$STATE_REL" | "$STATE_REL/")
		for base in "./$STATE_REL/input" "./$STATE_REL/pristine" "./$STATE_REL/bin"; do
			printf '%s\n' "Read($base/**)" "Edit($base/**)"
		done
		return 0
		;;
	"/CLAUDE.local.md" | "CLAUDE.local.md") return 0 ;; # loaded by Claude Code itself; read-only by hash
	esac
	local trimmed="${p%/}"
	if [[ $trimmed == */* ]]; then base="./${trimmed#/}"; else base="**/$trimmed"; fi
	printf '%s\n' "Read($base)" "Read($base/**)" "Edit($base)" "Edit($base/**)"
}

# Absolute paths outside the repository named in a text (CLAUDE.local.md, a brief), one per line.
absolute_paths_in() {
	local file="$1"
	[[ -f $file ]] || return 0
	{
		# Quoted paths may contain spaces ("My Brief.pdf"); bare ones end at the first space.
		grep -oE '`[A-Za-z]:[\\/][^`]+`|"[A-Za-z]:[\\/][^"]+"|`(~|/)[^`]+/[^`]+`|"(~|/)[^"]+/[^"]+"' "$file" | sed -E 's/^[`"]//; s/[`"]$//' || true
		grep -oE '(^|[[:space:](])[A-Za-z]:[\\/][^[:space:]`"'"'"')]+' "$file" | sed -E 's/^[[:space:](]//' || true
		grep -oE '(^|[[:space:](`"])(~|/)[A-Za-z0-9._-]+(/[^[:space:]`"'"'"')]+)+' "$file" | sed -E 's/^[[:space:](`"]//' || true
	} | sed -E 's#[\\]#/#g; s#[/.,;:]+$##' | awk 'length($0) >= 8 && !seen[$0]++'
}

posix_path() { # a path as written (C:/x, C:\x, /x, ~/x) -> a path this shell can test
	local p="$1"
	[[ $p == \~/* ]] && p="$HOME/${p#\~/}"
	if is_windows && [[ $p =~ ^[A-Za-z]:/ ]] && command -v cygpath >/dev/null 2>&1; then p="$(cygpath -u "$p")"; fi
	printf '%s\n' "$p"
}

under_repo() { # path -> 0 if it is the repository or inside it
	local p
	p="$(posix_path "$1")"
	[[ -e $p ]] || return 1
	p="$(cd "$(dirname "$p")" 2>/dev/null && pwd)/$(basename "$p")" || return 1
	[[ $p == "$REPO_ROOT" || $p == "$REPO_ROOT"/* ]]
}

# Builds LOCAL_ONLY_PATTERNS, LOCAL_ONLY_RE, DENY_RULES, PROTECTED_PATHS and the blocked-string files.
load_privacy() {
	local p re="" m size path
	mkdir -p "$STATE_DIR"
	mapfile -t LOCAL_ONLY_PATTERNS < <(local_only_patterns)
	DENY_RULES=()
	for p in "${LOCAL_ONLY_PATTERNS[@]}"; do
		re+="${re:+|}($(glob_to_ere "$p"))"
		mapfile -t -O "${#DENY_RULES[@]}" DENY_RULES < <(deny_rules_for "$p")
	done
	LOCAL_ONLY_RE="$re"

	PROTECTED_PATHS=("${STATE_PROTECTED[@]}")
	(
		cd "$REPO_ROOT"
		for p in "${LOCAL_ONLY_PATTERNS[@]}"; do
			[[ $p == *'**'* ]] && continue
			p="${p#/}"
			p="${p%/}"
			[[ $p == "$STATE_REL" || $p == CLAUDE.local.md ]] && continue
			# Simple globs expand at the root (nullglob); deeper matches stay guarded by the regex.
			# shellcheck disable=SC2086
			for m in $p; do
				[[ -e $m ]] || continue
				size="$(du -sk "$m" 2>/dev/null | awk '{print $1}')"
				if [[ ${size:-0} -gt $((PROTECT_MAX_MB * 1024)) ]]; then
					printf 'warn:%s\n' "$m"
				else
					printf '%s\n' "$m"
				fi
			done
		done
	) >"$STATE_DIR/protected-paths.tmp"
	while IFS= read -r path; do
		if [[ $path == warn:* ]]; then
			warn "local-only path ${path#warn:} is larger than ${PROTECT_MAX_MB} MB: guarded against commits, not hashed around sessions (AUTOPILOT_PROTECT_MAX_MB)"
		else
			PROTECTED_PATHS+=("$path")
		fi
	done <"$STATE_DIR/protected-paths.tmp"
	rm -f "$STATE_DIR/protected-paths.tmp"

	{
		if [[ $SELF_CONTAINED == 1 ]]; then printf '%s\n' "autopilot"; fi
		cat "$STATE_DIR/blocked-terms" 2>/dev/null || true
		while IFS= read -r path; do
			# Only real paths: a drive letter, the home folder, or something that exists.
			[[ $path =~ ^[A-Za-z]:/ || $path == \~/* || -e $(posix_path "$path") ]] || continue
			under_repo "$path" && continue
			printf '%s\n' "$path" "${path//\//\\}"
		done < <(absolute_paths_in "$REPO_ROOT/CLAUDE.local.md")
	} | awk 'NF && !seen[tolower($0)]++' >"$BLOCKED_FILE"
	{
		cat "$BLOCKED_FILE"
		if [[ $SELF_CONTAINED == 1 ]]; then printf '%s\n' "autonomous mode" "phase file" "claude -p" "$STATE_REL"; fi
	} | awk 'NF && !seen[tolower($0)]++' >"$PR_BLOCKED_FILE"
	return 0
}

has_blocked_strings() { [[ -s $BLOCKED_FILE ]]; }
text_has_blocked() { [[ -s $2 ]] && grep -iqF -f "$2" <<<"$1"; } # text blocked-file

# =============================================================================
# plan: front matter and tasks
# =============================================================================
plan_files() {
	local f
	for f in "$REPO_ROOT/$PLAN_DIR"/phase-[0-9][0-9]-*.md; do printf '%s\n' "$f"; done
}

phase_num() { # phase-07-x.md -> 07
	local b
	b="$(basename "$1")"
	b="${b#phase-}"
	printf '%s\n' "${b%%-*}"
}

phase_branch() { printf 'feature/%s\n' "$(basename "$1" .md)"; }

phase_rel() { printf '%s\n' "${1#"$REPO_ROOT"/}"; }

# Reads a scalar from the YAML front matter (only the subset the plan uses).
fm_get() {
	awk -v k="$2" '
		NR == 1 { if ($0 != "---") exit; next }
		$0 == "---" { exit }
		index($0, k ":") == 1 {
			v = substr($0, length(k) + 2)
			sub(/^[ \t]+/, "", v)
			if (v ~ /^".*"$/) { v = substr(v, 2, length(v) - 2) }
			else { sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v) }
			print v; exit
		}' "$1"
}

# Reads a YAML block list (`key:` followed by `  - item`) from the front matter.
fm_list() {
	awk -v k="$2" '
		NR == 1 { if ($0 != "---") exit; next }
		$0 == "---" { exit }
		index($0, k ":") == 1 { inside = 1; next }
		inside && /^[ \t]+- / {
			sub(/^[ \t]+- /, ""); sub(/[ \t]+$/, "")
			if ($0 ~ /^".*"$/) { $0 = substr($0, 2, length($0) - 2) }
			print; next
		}
		inside && !/^[ \t]*$/ { inside = 0 }' "$1"
}

# depends_on: [2, 6] -> "2 6"
fm_deps() { fm_get "$1" depends_on | tr -d '[]' | tr ',' ' '; }

# fm_set <file> <key> <value> — only inside the front matter. An empty value removes the key;
# a missing key is added before the closing `---`. The file changes on disk only (not tracked).
fm_set() {
	local tmp="$1.tmp.$$"
	awk -v k="$2" -v v="$3" '
		NR == 1 && $0 == "---" { fm = 1; print; next }
		fm && $0 == "---" { if (!done && v != "") print k ": " v; fm = 0; print; next }
		fm && index($0, k ":") == 1 { if (v != "") print k ": " v; done = 1; next }
		{ print }' "$1" >"$tmp" && mv "$tmp" "$1"
}

phase_status() { fm_get "$1" status; }
phase_title() { fm_get "$1" title; }

# Next pending task: "line|id|title". Empty if none.
next_task() {
	awk '
		/^### \[ \] [0-9]+\.[0-9]+/ {
			line = $0
			sub(/^### \[ \] /, "", line)
			id = line; sub(/[ \t].*$/, "", id)
			title = line; sub(/^[0-9.]+[ \t]+(—|-)[ \t]*/, "", title)
			print NR "|" id "|" title; exit
		}' "$1"
}

task_counts() { # "done total"
	awk '/^### \[[ x-]\] [0-9]+\.[0-9]+/ { t++ } /^### \[[x-]\] [0-9]+\.[0-9]+/ { d++ } END { print d + 0, t + 0 }' "$1"
}

task_ids() { awk '/^### \[[ x-]\] [0-9]+\.[0-9]+/ { id = $0; sub(/^### \[[ x-]\] /, "", id); sub(/[ \t].*$/, "", id); print id }' "$1"; }

# Task section (from its header to the next ### or ##), by id.
task_section() {
	awk -v id="$2" '
		/^### \[[ x-]\] / {
			line = $0; sub(/^### \[[ x-]\] /, "", line); sub(/[ \t].*$/, "", line)
			inside = (line == id); if (inside) { print; next }
		}
		inside && /^##/ { exit }
		inside { print }' "$1"
}

task_is_done() { task_section "$1" "$2" | head -1 | grep -qE '^### \[x\] '; }
task_is_p1() { task_section "$1" "$2" | grep -qE '^\*\*Priority:\*\*[[:space:]]*P1([^0-9]|$)'; }
task_priority() { if task_is_p1 "$1" "$2"; then echo P1; else echo P0; fi; }

task_unchecked_criteria() { task_section "$1" "$2" | grep -E '^[[:space:]]*- \[ \]' || true; }
task_criteria_count() { task_section "$1" "$2" | grep -cE '^[[:space:]]*- \[[ x-]\]' || true; }

# First phase not done, honouring --phase/--until. Empty if none.
next_phase() {
	local f n
	while IFS= read -r f; do
		n="$((10#$(phase_num "$f")))"
		[[ -n $OPT_ONLY_PHASE && $n -ne $OPT_ONLY_PHASE ]] && continue
		[[ -n $OPT_UNTIL_PHASE && $n -gt $OPT_UNTIL_PHASE ]] && continue
		[[ $(phase_status "$f") == "done" ]] && continue
		printf '%s\n' "$f"
		return 0
	done < <(plan_files)
	return 0
}

phase_file_by_branch() { # feature/phase-13-x -> path of the file, or fail
	local f="$REPO_ROOT/$PLAN_DIR/${1#feature/}.md"
	[[ -f $f ]] && printf '%s\n' "$f"
}

phase_file_by_num() {
	local f
	while IFS= read -r f; do
		[[ $((10#$(phase_num "$f"))) -eq $1 ]] && {
			printf '%s\n' "$f"
			return 0
		}
	done < <(plan_files)
	return 1
}

# A phase marked done whose local branch still exists was not delivered: delivery deletes it.
undelivered_phase() {
	local f
	while IFS= read -r f; do
		[[ $(phase_status "$f") == "done" ]] || continue
		git show-ref --verify --quiet "refs/heads/$(phase_branch "$f")" || continue
		printf '%s\n' "$f"
		return 0
	done < <(plan_files)
	return 0
}

# Everything wrong with the plan, one "- " line each (empty = valid). Used by `validate`, after the
# planning session (the problems go back to it) and by the preflight of every run.
plan_problems() {
	local f rel st n expected=1 d id ids title spec="$STATE_DIR/spec.md"
	[[ -s $spec ]] || echo "- \`$STATE_REL/spec.md\` is missing or empty: write the normalized requirements there."
	[[ -s $REPO_ROOT/$PLAN_DIR/00-roadmap.md ]] || echo "- \`$PLAN_DIR/00-roadmap.md\` is missing or empty."
	if [[ -z $(plan_files) ]]; then
		echo "- No phase file: expected \`$PLAN_DIR/phase-01-<slug>.md\`, \`phase-02-<slug>.md\`..."
		return 0
	fi
	for f in "$REPO_ROOT/$PLAN_DIR"/*.md; do
		case "$(basename "$f")" in 00-roadmap.md | phase-[0-9][0-9]-*.md) ;; *) echo "- Unexpected file \`$(phase_rel "$f")\`: only 00-roadmap.md and phase-NN-<slug>.md belong in the plan." ;; esac
	done
	while IFS= read -r f; do
		rel="$(phase_rel "$f")"
		n="$((10#$(phase_num "$f")))"
		[[ $n -eq $expected ]] || echo "- \`$rel\`: phase numbers must be consecutive from 01; expected $(printf '%02d' "$expected")."
		expected=$((n + 1))
		[[ $(basename "$f") =~ ^phase-[0-9]{2}-[a-z0-9][a-z0-9-]*\.md$ ]] || echo "- \`$rel\`: the file name must be phase-NN-<lowercase-slug>.md."
		if [[ $(head -1 "$f") != "---" ]]; then
			echo "- \`$rel\`: no YAML front matter (the first line must be \`---\`)."
			continue
		fi
		[[ $(fm_get "$f" phase) == "$n" ]] || echo "- \`$rel\`: front matter \`phase: $n\` is missing or different."
		st="$(phase_status "$f")"
		[[ $st == pending || $st == "done" ]] || echo "- \`$rel\`: \`status\` must be pending or done (got '$st')."
		[[ -n $(phase_title "$f") ]] || echo "- \`$rel\`: front matter without \`title\`."
		[[ -n $(fm_list "$f" task_gates) ]] || echo "- \`$rel\`: \`task_gates\` must list at least one command."
		[[ -n $(fm_list "$f" phase_gates) ]] || echo "- \`$rel\`: \`phase_gates\` must list at least one command."
		for d in $(fm_deps "$f"); do
			if ! is_uint "$d" || [[ $((10#$d)) -ge $n ]]; then echo "- \`$rel\`: \`depends_on\` may only name earlier phases (got '$d')."; fi
		done
		mapfile -t ids < <(task_ids "$f")
		[[ ${#ids[@]} -gt 0 ]] || echo "- \`$rel\`: no task in the format \`### [ ] NN.M — Title\`."
		for id in "${ids[@]}"; do
			[[ $id =~ ^0*$n\.[0-9]+$ ]] || echo "- \`$rel\`: task id $id must start with the phase number ($(printf '%02d' "$n").M)."
			[[ $(task_criteria_count "$f" "$id") -gt 0 ]] || echo "- \`$rel\`: task $id has no acceptance criterion (\`- [ ] ...\`)."
			title="$(task_section "$f" "$id" | head -1)"
			[[ $title =~ ^###\ \[[\ x-]\]\ [0-9]+\.[0-9]+\ +(—|-)\ +[^[:space:]] ]] || echo "- \`$rel\`: task header \`$title\` must read \`### [ ] $id — Title\`."
		done
		[[ $(printf '%s\n' "${ids[@]}" | sort | uniq -d | head -1) == "" ]] || echo "- \`$rel\`: duplicated task ids."
	done < <(plan_files)
}

check_dependencies() {
	local f="$1" d dep_file
	for d in $(fm_deps "$f"); do
		dep_file="$(phase_file_by_num "$((10#$d))")" || die "$EXIT_USAGE" "$(phase_rel "$f"): depends on phase $d, which does not exist"
		[[ $(phase_status "$dep_file") == "done" ]] ||
			die "$EXIT_USAGE" "$(phase_rel "$f") depends on phase $d, which is not done yet"
	done
}

# Copies the plan outside the repo (git does not hold it). A failure warns but does not stop the run.
backup_plan() { # label
	local dest
	dest="$PLAN_BACKUP_ROOT/$(date '+%Y%m%d-%H%M%S')-$1"
	if mkdir -p "$dest" && cp -R "$REPO_ROOT/$PLAN_DIR/." "$dest/"; then
		info "plan backed up to $dest"
	else
		warn "could not back up $PLAN_DIR to $dest; git does not hold the plan, so fix this before relying on a recovery"
	fi
}

# =============================================================================
# git
# =============================================================================
current_branch() { git symbolic-ref --quiet --short HEAD 2>/dev/null || echo "(detached)"; }
tree_dirty() { [[ -n $(git status --porcelain) ]]; }

# A dirty tree left by an interrupted session (usage limit, timeout, Ctrl+C): phase branch and a
# task with a saved base. The next attempt gets the fix prompt, which assesses and finishes the
# half-done work. Tampering with protected files is caught by check_interrupted_integrity.
interrupted_session_tree() {
	local br f
	br="$(current_branch)"
	[[ $br == feature/phase-* ]] || return 1
	f="$(phase_file_by_branch "$br")" || return 1
	compgen -G "$STATE_DIR/phases/$(phase_num "$f")/task-*.base" >/dev/null
}
has_remote() { [[ -n $REPO_ROOT ]] && (cd "$REPO_ROOT" && git remote get-url "$REMOTE" >/dev/null 2>&1); }

git_state_summary() {
	echo '```'
	git status --short | head -40
	echo "--- diff --stat (uncommitted)"
	git diff --stat HEAD | tail -15
	echo '```'
}

# "owner" from https://github.com/owner/x.git or git@github.com:owner/x.git
remote_owner() {
	local url
	url="$(git remote get-url "$REMOTE")"
	url="${url%.git}"
	url="${url#*github.com[:/]}"
	printf '%s\n' "${url%%/*}"
}

# Sets GH_USER, the account whose gh token delivery uses ("" = gh's active account), and GH_USER_WHY.
resolve_gh_user() {
	GH_USER=""
	GH_USER_WHY="gh's active account"
	case "$GH_ACCOUNT" in
	"")
		local owner
		owner="$(remote_owner)"
		if command -v gh >/dev/null 2>&1 && gh auth token --user "$owner" >/dev/null 2>&1; then
			GH_USER="$owner"
			GH_USER_WHY="the remote's owner, logged in to gh"
		fi
		;;
	owner) GH_USER="$(remote_owner)" GH_USER_WHY="the remote's owner (AUTOPILOT_GH_ACCOUNT=owner)" ;;
	*) GH_USER="$GH_ACCOUNT" GH_USER_WHY="AUTOPILOT_GH_ACCOUNT" ;;
	esac
}

gh_() {
	if [[ -n $GH_USER ]]; then
		GH_TOKEN="$(gh auth token --user "$GH_USER")" gh "$@"
	else
		gh "$@"
	fi
}

sync_base() {
	git checkout --quiet "$BASE_BRANCH"
	if [[ $LOCAL -eq 0 ]]; then
		git fetch --quiet "$REMOTE" "$BASE_BRANCH"
		git merge --ff-only --quiet "$REMOTE/$BASE_BRANCH" ||
			die "$EXIT_USAGE" "local $BASE_BRANCH diverged from $REMOTE/$BASE_BRANCH; resolve it by hand"
	fi
}

# Ensures the phase branch is checked out: resumes the local one, the remote one, or creates it from the base.
ensure_phase_branch() {
	local f="$1" br
	br="$(phase_branch "$f")"
	if [[ $(current_branch) == "$br" ]]; then
		info "resuming on branch $br"
	elif git show-ref --verify --quiet "refs/heads/$br"; then
		git checkout --quiet "$br"
		info "resuming local branch $br"
	elif [[ $LOCAL -eq 0 ]] && git ls-remote --exit-code --heads "$REMOTE" "$br" >/dev/null 2>&1; then
		git fetch --quiet "$REMOTE" "$br"
		git checkout --quiet -b "$br" --track "$REMOTE/$br"
		info "resuming remote branch $br"
	else
		sync_base
		git checkout --quiet -b "$br"
		info "branch $br created from $BASE_BRANCH ($(git rev-parse --short HEAD))"
	fi
}

# check_commits <range> -> prints the offenders; returns 1 if any.
# Rules: Conventional Commits on the subject, no blocked string anywhere in the message, and, when the
# commit trailer is empty, no AI attribution (Claude Code adds its own unless told not to).
readonly AI_ATTRIBUTION_RE='^co-authored-by:.*(claude|anthropic)|generated with \[?claude code'
check_commits() {
	local range="$1" bad c
	# The regex applies to the whole subject (anchored at ^), so it is applied to the subject field only.
	# It goes through ENVIRON, not -v, because -v interprets escapes and would turn \( into a group.
	bad="$(git log --format='%h%x09%s' "$range" | RE="$CONVENTIONAL_RE" awk -F '\t' '$2 !~ ENVIRON["RE"] { print $1 " " $2 " (not Conventional Commits)" }')"
	if has_blocked_strings; then
		while IFS= read -r c; do
			if git log -1 --format=%B "$c" | grep -iqF -f "$BLOCKED_FILE"; then
				[[ -z $bad ]] || bad+=$'\n'
				bad+="$(git log -1 --format='%h %s' "$c") (message contains a protected word: $(git log -1 --format=%B "$c" | grep -ioF -f "$BLOCKED_FILE" | head -1))"
			fi
		done < <(git rev-list "$range")
	fi
	if [[ -z $COMMIT_TRAILER ]]; then
		while IFS= read -r c; do
			if git log -1 --format=%B "$c" | grep -iqE "$AI_ATTRIBUTION_RE"; then
				[[ -z $bad ]] || bad+=$'\n'
				bad+="$(git log -1 --format='%h %s' "$c") (AI attribution in the message, which this run leaves out: $(git log -1 --format=%B "$c" | grep -iE "$AI_ATTRIBUTION_RE" | head -1))"
			fi
		done < <(git rev-list "$range")
	fi
	if [[ -n $bad ]]; then
		printf '%s\n' "$bad"
		return 1
	fi
}

# Local-only paths touched by any commit of the range (also ones added and removed again).
local_only_paths_in() {
	git log --no-renames --format= --name-only "$1" | grep -E "$LOCAL_ONLY_RE" | sort -u | paste -sd ' ' - || true
}

# What in the tracked tree would expose local-only material. Prints it and returns 1 if anything.
repo_exposures() {
	local out="" tracked files
	tracked="$(git ls-files | grep -E "$LOCAL_ONLY_RE" | head -20 | paste -sd ' ' - || true)"
	[[ -z $tracked ]] || out+="tracked local-only paths: $tracked; "
	if has_blocked_strings && git rev-parse --verify --quiet HEAD >/dev/null; then
		files="$(git grep -I -i -l -F -f "$BLOCKED_FILE" HEAD -- 2>/dev/null | sed 's/^HEAD://' | head -10 | paste -sd ' ' - || true)"
		[[ -z $files ]] || out+="committed files contain a protected word ($(git grep -I -i -h -o -F -f "$BLOCKED_FILE" HEAD -- 2>/dev/null | head -1)): $files; "
	fi
	[[ -z $out ]] || {
		printf '%s\n' "${out%; }"
		return 1
	}
}

changed_files() { git diff --name-only "$1" HEAD; }

only_docs_changed() {
	local f any=0
	while IFS= read -r f; do
		[[ -z $f ]] && continue
		any=1
		[[ $f == docs/* || $f == *.md ]] || return 1
	done < <(changed_files "$1")
	[[ $any -eq 1 ]]
}

# =============================================================================
# integrity of protected files and of the phase front matter
# =============================================================================
# Git does not track .autopilot/, CLAUDE.local.md or the local-only paths, so `git diff` cannot see a
# session changing them. Instead: a sha256 manifest before and after each session, restored from a
# pristine copy taken at startup; and the front matter status:/pr: recorded before and compared after.
PRISTINE_DIR=""
PRISTINE_MANIFEST=""
INTEGRITY_BEFORE=""
INTEGRITY_FAILURES=""
FM_FILE=""
FM_STATUS=""
FM_PR=""

manifest_of() { # dir -> "sha256  path" of every protected file under dir, sorted
	(
		cd "$1" || exit 0
		local p file
		for p in "${PROTECTED_PATHS[@]}"; do
			if [[ -e $p ]]; then find "$p" -type f -print0; fi
		done | LC_ALL=C sort -z | while IFS= read -r -d '' file; do sha256sum "$file"; done
	)
}

session_manifest_file() { printf '%s\n' "$STATE_DIR/session-integrity.sha256"; }

# A manifest left behind means a session was killed mid-way: refuse to start if it changed the files,
# because the pristine copy about to be taken would bless the change.
check_interrupted_integrity() {
	local f
	f="$(session_manifest_file)"
	[[ -f $f ]] || return 0
	# Snapshots are left out: this run already added its own and pruned old ones, and never runs another run's.
	[[ $(grep -vF -e " $STATE_REL/bin/" -e "*$STATE_REL/bin/" "$f") == "$(manifest_of "$REPO_ROOT" | grep -vF -e " $STATE_REL/bin/" -e "*$STATE_REL/bin/")" ]] ||
		die "$EXIT_USAGE" "protected files changed during a session that was interrupted. Git does not track them: compare with the pristine copy of that run ($(phase_rel "$STATE_DIR/pristine")), fix them, then delete $(phase_rel "$f") to continue"
	rm -f "$f"
}

take_pristine_copy() {
	local p
	PRISTINE_DIR="$STATE_DIR/pristine"
	rm -rf "$PRISTINE_DIR"
	mkdir -p "$PRISTINE_DIR"
	for p in "${PROTECTED_PATHS[@]}"; do
		if [[ -e $REPO_ROOT/$p ]]; then
			mkdir -p "$PRISTINE_DIR/$(dirname "$p")"
			cp -R "$REPO_ROOT/$p" "$PRISTINE_DIR/$p"
		fi
	done
	PRISTINE_MANIFEST="$(manifest_of "$REPO_ROOT")"
	[[ $(manifest_of "$PRISTINE_DIR") == "$PRISTINE_MANIFEST" ]] ||
		die "$EXIT_USAGE" "could not take a pristine copy of the protected files in $(phase_rel "$PRISTINE_DIR")"
}

restore_protected() {
	local p
	# The pristine copy lives under .autopilot/, which a session could reach too: check it first.
	[[ $(manifest_of "$PRISTINE_DIR") == "$PRISTINE_MANIFEST" ]] ||
		die "$EXIT_USAGE" "the pristine copy in $(phase_rel "$PRISTINE_DIR") was changed too; restore the protected files by hand"
	for p in "${PROTECTED_PATHS[@]}"; do
		rm -rf "${REPO_ROOT:?}/$p"
		if [[ -e $PRISTINE_DIR/$p ]]; then cp -R "$PRISTINE_DIR/$p" "$REPO_ROOT/$p"; fi
	done
	[[ $(manifest_of "$REPO_ROOT") == "$PRISTINE_MANIFEST" ]] ||
		die "$EXIT_USAGE" "could not restore the protected files from $(phase_rel "$PRISTINE_DIR")"
}

integrity_begin() { # phase-file ("" for planning)
	INTEGRITY_FAILURES=""
	INTEGRITY_BEFORE="$(manifest_of "$REPO_ROOT")"
	printf '%s\n' "$INTEGRITY_BEFORE" >"$(session_manifest_file)"
	FM_FILE="$1"
	if [[ -n $FM_FILE ]]; then
		FM_STATUS="$(phase_status "$1")"
		FM_PR="$(fm_get "$1" pr)"
	fi
}

# Restores whatever the session changed and records it in INTEGRITY_FAILURES (read by the verifications).
integrity_end() {
	local after changed="" st pr
	after="$(manifest_of "$REPO_ROOT")"
	if [[ $after != "$INTEGRITY_BEFORE" ]]; then
		changed="$(diff <(printf '%s\n' "$INTEGRITY_BEFORE") <(printf '%s\n' "$after") | sed -nE 's/^[<>] [0-9a-f]+ [ *]?//p' | sort -u | paste -sd ' ' -)" || true
		restore_protected
		warn "the session changed protected files; restored from the pristine copy: $changed"
		INTEGRITY_FAILURES+="- Protected files were changed by the session and have been restored: $changed. Never edit $STATE_REL/ (except the plan's checkboxes), CLAUDE.local.md or any local-only path."$'\n'
	fi
	rm -f "$(session_manifest_file)"
	[[ -n $FM_FILE ]] || return 0
	st="$(phase_status "$FM_FILE")"
	pr="$(fm_get "$FM_FILE" pr)"
	if [[ $st != "$FM_STATUS" || $pr != "$FM_PR" ]]; then
		fm_set "$FM_FILE" status "$FM_STATUS"
		fm_set "$FM_FILE" pr "$FM_PR"
		warn "the session changed the front matter of $(phase_rel "$FM_FILE"); restored status '$FM_STATUS' and pr '$FM_PR'"
		INTEGRITY_FAILURES+="- The front matter of $(phase_rel "$FM_FILE") was changed (status '$FM_STATUS' -> '$st', pr '$FM_PR' -> '$pr'); only the loop changes it, and it has been restored."$'\n'
	fi
}

# =============================================================================
# state on disk (.autopilot/, excluded from git)
# =============================================================================
phase_state_dir() {
	local d
	d="$STATE_DIR/phases/$(phase_num "$1")"
	mkdir -p "$d/logs"
	printf '%s\n' "$d"
}

# Refs of the base branch that exist here: the local and the remote one. The local one can lag
# behind the remote (the owner fetched and rebased the phase branch without updating the local one).
base_refs() {
	local r
	for r in "$BASE_BRANCH" "$REMOTE/$BASE_BRANCH"; do
		git rev-parse --verify --quiet "$r^{commit}" >/dev/null && printf '%s\n' "$r"
	done
	return 0
}

# Point where the current branch left the base: the most recent of the merge-bases with the refs above.
fork_point() {
	local r m best=""
	while IFS= read -r r; do
		m="$(git merge-base HEAD "$r" 2>/dev/null)" || continue
		if [[ -z $best ]] || git merge-base --is-ancestor "$best" "$m"; then best="$m"; fi
	done < <(base_refs)
	printf '%s' "$best"
}

# Task base: the commit before its first session. Persisted so the task can resume.
task_base() {
	local f="$1" id="$2" file base fork
	file="$(phase_state_dir "$f")/task-$id.base"
	if [[ -f $file ]]; then
		base="$(cat "$file")"
		# The base only counts if it belongs to this branch: an ancestor of HEAD and later than the point
		# where the branch left the base. A base from an old branch (deleted and recreated) would put
		# other people's commits in the diff.
		fork="$(fork_point)"
		if [[ -n $fork ]] && git merge-base --is-ancestor "$base" HEAD 2>/dev/null; then
			if git merge-base --is-ancestor "$fork" "$base" 2>/dev/null; then
				printf '%s\n' "$base"
				return 0
			fi
			# The base branch moved after the base was saved (phase rebase, or recreated branch). The commits
			# between the base and the current starting point came from it, not from the session: counting
			# them would flag, for example, "unexpected author" for the owner's own commits.
			if git merge-base --is-ancestor "$base" "$fork" 2>/dev/null; then
				warn "saved base of task $id ($base) does not belong to the current branch: $BASE_BRANCH moved after it; using the phase's current starting point ($fork)"
				printf '%s\n' "$fork" | tee "$file"
				return 0
			fi
		fi
		warn "saved base of task $id ($base) does not belong to the current branch; starting again from the current HEAD"
	fi
	git rev-parse HEAD | tee "$file"
}

add_cost() {
	local cost="${1:-0}" file="$STATE_DIR/total-cost-usd"
	is_number "$cost" || return 0
	awk -v a="$(cat "$file" 2>/dev/null || echo 0)" -v b="$cost" 'BEGIN { printf "%.4f\n", a + b }' >"$file.tmp" && mv "$file.tmp" "$file"
}

total_cost() { cat "$STATE_DIR/total-cost-usd" 2>/dev/null || echo 0; }

check_budget() {
	[[ -n $TOTAL_BUDGET_USD && $TOTAL_BUDGET_USD != 0 ]] || return 0
	if awk -v g="$(total_cost)" -v l="$TOTAL_BUDGET_USD" 'BEGIN { exit !(g >= l) }'; then
		die "$EXIT_BUDGET" "total budget reached: US\$ $(total_cost) of US\$ $TOTAL_BUDGET_USD (raise it with --budget, or budget_usd in $STATE_REL/config)"
	fi
}

acquire_lock() {
	LOCK_DIR="$STATE_DIR/lock"
	if ! mkdir "$LOCK_DIR" 2>/dev/null; then
		local pid
		pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
		[[ $pid == "$$" ]] && return 0
		if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then
			LOCK_DIR=""
			die "$EXIT_USAGE" "another autopilot run is active (pid $pid); stop it with \`autopilot stop\`, or delete $STATE_REL/lock if it is not running"
		fi
		warn "removing orphan lock (pid ${pid:-?})"
		rm -rf "$LOCK_DIR"
		mkdir "$LOCK_DIR"
	fi
	echo "$$" >"$LOCK_DIR/pid"
}

on_exit() {
	local rc=$?
	[[ -n $LOCK_DIR && -d $LOCK_DIR ]] && rm -rf "$LOCK_DIR"
	if [[ -n $RUN_LOG ]]; then
		info "end of run $RUN_ID (code $rc) · sessions: $SESSIONS_STARTED · total cost: US\$ $(total_cost)"
	fi
}

on_signal() {
	trap - INT TERM
	error "interrupted by signal; the state is in git and $STATE_REL/, and the next run resumes from here"
	exit "$EXIT_INTERRUPTED"
}

# =============================================================================
# preconditions
# =============================================================================
docker_up() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

ensure_docker() {
	[[ ${AUTOPILOT_SKIP_DOCKER:-0} == 1 ]] && return 0
	docker_up && return 0
	local exe="${LOCALAPPDATA:-}/Programs/DockerDesktop/Docker Desktop.exe" i
	[[ -f $exe ]] || exe="/c/Program Files/Docker/Docker/Docker Desktop.exe"
	if [[ -f $exe ]]; then
		warn "Docker is stopped; starting Docker Desktop"
		"$exe" >/dev/null 2>&1 &
		disown || true
	elif [[ $(uname -s) == Darwin ]] && open -a Docker >/dev/null 2>&1; then
		warn "Docker is stopped; starting Docker Desktop"
	else
		die "$EXIT_USAGE" "Docker is not running and this phase needs it (a gate uses docker, or the phase sets requires: docker)"
	fi
	for i in $(seq 1 60); do
		sleep 5
		docker_up && {
			ok "Docker available"
			return 0
		}
	done
	die "$EXIT_USAGE" "Docker did not start (a gate of this phase needs it)"
}

phase_needs_docker() { # phase-file
	[[ $(fm_get "$1" requires) == *docker* ]] && return 0
	{ fm_list "$1" task_gates; fm_list "$1" phase_gates; } | grep -qiE '(^|[^a-z])docker([^a-z]|$)'
}

environment_notes() {
	local notes
	case "$(uname -s)" in
	MINGW* | MSYS* | CYGWIN*) notes="- Windows with Git Bash: use forward slashes in shell paths; \`python\` may be the Microsoft Store alias (prefer \`py\`). Use Edit for multi-line file changes instead of \`sed\`/\`perl\`." ;;
	Darwin) notes="- macOS: BSD userland (\`sed -i ''\`, no GNU flags); GNU tools may be installed with a \`g\` prefix." ;;
	*) notes="- $(uname -s)." ;;
	esac
	if docker_up; then
		notes+=$'\n'"- Docker is running: containers (and testcontainers) are available."
	else
		notes+=$'\n'"- Docker is not running: do not depend on it unless the phase requires it."
	fi
	printf '%s\n' "$notes"
}

# How phases are delivered, for the prompts (resolved again after planning, so built on demand).
delivery_note() {
	if [[ $LOCAL -eq 1 ]]; then
		echo "- Delivery is local: each phase is built on its own branch, passes the phase gates and a read-only code review, and is fast-forwarded into \`$BASE_BRANCH\`. Nothing is pushed and no pull requests are opened; documentation must not claim otherwise."
	else
		echo "- Delivery is through pull requests: each phase is built on its own branch, passes the phase gates and a read-only code review, then is pushed as a pull request into \`$BASE_BRANCH\` and merged once CI is green."
	fi
}

# Prerequisites of every command that runs sessions: tools, state, privacy, lock and the pristine copy.
preflight_common() {
	cd "$REPO_ROOT"
	augment_path
	portability_shims
	require_cmd git jq awk timeout sha256sum
	[[ $OPT_DRY_RUN -eq 1 ]] || require_cmd "$CLAUDE_BIN"

	mkdir -p "$STATE_DIR"
	RUN_LOG="$STATE_DIR/autopilot.log"
	info "autopilot $AUTOPILOT_VERSION · run $RUN_ID · repo $REPO_ROOT"
	ensure_excluded "${ALWAYS_LOCAL_ONLY[@]}"
	install_templates
	resolve_settings
	load_privacy

	[[ $OPT_DRY_RUN -eq 1 ]] && return 0

	git rev-parse --verify --quiet HEAD >/dev/null ||
		die "$EXIT_USAGE" "$BASE_BRANCH has no commits yet; make the initial commit first (\`autopilot start\` does it for a new repository)"
	[[ -d $(git rev-parse --git-path rebase-merge) || -d $(git rev-parse --git-path rebase-apply) || -f $(git rev-parse --git-path MERGE_HEAD) ]] &&
		die "$EXIT_USAGE" "a rebase or merge is in progress; finish or abort it first"
	if tree_dirty; then
		interrupted_session_tree ||
			die "$EXIT_USAGE" "dirty working tree; commit or discard first:
$(git status --short | head -20)"
		warn "dirty tree on a phase branch with a task in progress: resuming the interrupted session's work"
	fi
	local exposed
	exposed="$(repo_exposures)" || die "$EXIT_USAGE" "local-only material would be published: $exposed"
	ensure_space

	EXPECTED_EMAIL="$(git config user.email || true)"
	[[ -n $EXPECTED_EMAIL ]] || die "$EXIT_USAGE" "git config user.email is empty"
	ENVIRONMENT_NOTES="$(environment_notes)"

	acquire_lock
	check_interrupted_integrity
	take_pristine_copy
}

# Prerequisites of the delivery: remote, gh account and a base branch with nothing unpublished.
preflight_delivery() {
	[[ $OPT_DRY_RUN -eq 1 ]] && return 0
	if [[ $LOCAL -eq 1 ]]; then
		has_remote || info "no remote '$REMOTE': phases merge locally (delivery: local)"
		return 0
	fi
	has_remote || die "$EXIT_USAGE" "remote '$REMOTE' does not exist; add it, or deliver locally (--local)"
	require_cmd gh
	resolve_gh_user
	if [[ -n $GH_USER ]]; then
		info "gh account: $GH_USER ($GH_USER_WHY)"
		local ident
		ident="$(git var GIT_AUTHOR_IDENT)"
		if [[ ${ident,,} != *"${GH_USER,,}"* ]]; then
			[[ -z $GH_ACCOUNT ]] ||
				die "$EXIT_USAGE" "git identity '$ident' does not match the GitHub account $GH_USER (AUTOPILOT_GH_ACCOUNT); fix the identity for this repository first"
			warn "git identity '$ident' does not mention $GH_USER, whose token delivers the pull requests; set AUTOPILOT_GH_ACCOUNT=owner to make this an error"
		fi
		gh auth token --user "$GH_USER" >/dev/null 2>&1 ||
			die "$EXIT_USAGE" "account '$GH_USER' is not logged in to gh (run: gh auth login)"
	else
		gh auth status >/dev/null 2>&1 || die "$EXIT_USAGE" "gh is not logged in (run: gh auth login), or run with --local"
	fi
	if ! git ls-remote --exit-code --heads "$REMOTE" "$BASE_BRANCH" >/dev/null 2>&1; then
		# An empty remote: the base branch has to exist there before the first pull request.
		info "$REMOTE has no $BASE_BRANCH yet; publishing it (first push)"
		git push --quiet -u "$REMOTE" "$BASE_BRANCH" || die "$EXIT_DELIVERY" "could not publish $BASE_BRANCH to $REMOTE"
	fi
	git fetch --quiet "$REMOTE" "$BASE_BRANCH"
	local ahead
	ahead="$(git rev-list --count "$REMOTE/$BASE_BRANCH..$BASE_BRANCH" 2>/dev/null || echo 0)"
	[[ $ahead -eq 0 ]] || die "$EXIT_USAGE" "local $BASE_BRANCH has $ahead unpublished commit(s); nothing goes straight to $BASE_BRANCH"
}

install_templates() {
	mkdir -p "$STATE_DIR/templates"
	local src dest
	for src in "$ASSETS_DIR"/templates/*; do
		dest="$STATE_DIR/templates/${src##*/}"
		[[ -e $dest ]] || render_template <"$src" >"$dest"
	done
}

# Fills in the skill's links. Lines marked "<!-- author -->" say the owner wrote the skill: they stay only
# when that is true.
render_template() { # < template > rendered
	local ref="$SKILL_REPO_URL/%s/autopilot-v$AUTOPILOT_VERSION/$SKILL_PATH" author='/ <!-- author -->$/d'
	! is_skill_author || author='s/ <!-- author -->$//'
	sed -e "s#{{SKILL_URL}}#$SKILL_REPO_URL#g" -e "s#{{SKILL_AUTHOR}}#$SKILL_AUTHOR#g" \
		-e "s#{{SKILL_VERSION}}#$AUTOPILOT_VERSION#g" -e "s#{{SKILL_TREE}}#${ref/\%s/tree}#g" \
		-e "s#{{SKILL_BLOB}}#${ref/\%s/blob}#g" -e "$author"
}

is_skill_author() {
	{ has_remote && [[ $(remote_owner) == "$SKILL_AUTHOR" ]]; } || [[ $(git config user.name 2>/dev/null) == "$SKILL_AUTHOR" ]]
}

# =============================================================================
# gates
# =============================================================================
# Free space (GB) of the file system of a path.
free_gb() {
	df -Pk "$1" 2>/dev/null | awk 'NR == 2 { print int($4 / 1048576) }'
}

# A full disk stops work midway (Docker cannot grow its disk, builds fail). Checks the repo's disk and
# the system one. Prints what is below the minimum and returns 1 in that case.
check_disk() {
	local p free bad=""
	[[ $MIN_FREE_GB -gt 0 ]] || return 0
	for p in "$REPO_ROOT" /; do
		free="$(free_gb "$p")"
		[[ -n $free ]] || continue
		[[ $free -ge $MIN_FREE_GB ]] || bad+="$p ${free} GB free (minimum $MIN_FREE_GB); "
	done
	[[ -z $bad ]] || {
		printf '%s\n' "${bad%; }"
		return 1
	}
}

# Cleans Docker without touching what is in use. Does nothing without Docker.
# - Untagged images: rebuilding re-tags the service images and leaves the old ones dangling.
# - Build cache above BUILD_CACHE_MAX, least recently used first.
# Stopped containers and volumes stay: they hold the local environment and take little space.
docker_housekeeping() {
	[[ ${AUTOPILOT_SKIP_DOCKER:-0} == 1 ]] && return 0
	docker_up || return 0
	timeout 300 docker image prune -f >/dev/null 2>&1 || true
	# --max-used-space exists from buildx 0.17; before it, --keep-storage does the same.
	timeout 300 docker builder prune -f --max-used-space "$BUILD_CACHE_MAX" >/dev/null 2>&1 ||
		timeout 300 docker builder prune -f --keep-storage "$BUILD_CACHE_MAX" >/dev/null 2>&1 || true
}

# Before each task: if space is short, clean Docker and check again. If still short, stop with
# code 6. Nothing is lost: the state is in git and on disk, and the next run resumes from here.
ensure_space() {
	local bad
	bad="$(check_disk)" && return 0
	warn "low disk space ($bad); cleaning unused Docker cache"
	docker_housekeeping
	bad="$(check_disk)" && return 0
	die "$EXIT_DISK" "insufficient disk space: $bad. Free space and run again; or adjust AUTOPILOT_MIN_FREE_GB (0 disables the check)"
}

# run_gates <label> <report-file> <command>... — runs all; returns 1 if any fails.
# On failure, the summary (command + log path + tail) goes to $GATE_FAILURES.
GATE_FAILURES=""
run_gates() {
	local label="$1" report="$2"
	shift 2
	local cmd i=0 failed=0 log start dur
	GATE_FAILURES=""
	[[ $# -gt 0 ]] || return 0
	[[ $NEEDS_DOCKER -eq 1 ]] && ensure_docker
	for cmd in "$@"; do
		i=$((i + 1))
		log="${report%.md}-gate$i.log"
		info "gate [$label] $cmd"
		start=$SECONDS
		if timeout --kill-after=30 "$GATE_TIMEOUT" bash -c "$cmd" >"$log" 2>&1; then
			dur=$((SECONDS - start))
			ok "gate green in ${dur}s: $cmd"
			printf -- '- ✅ `%s` (%ss)\n' "$cmd" "$dur" >>"$report"
		else
			dur=$((SECONDS - start))
			failed=1
			error "gate red in ${dur}s: $cmd (log: $(phase_rel "$log"))"
			printf -- '- ❌ `%s` (%ss)\n' "$cmd" "$dur" >>"$report"
			GATE_FAILURES+="- Gate \`$cmd\` failed. Full log: \`$(phase_rel "$log")\`. Last lines:
\`\`\`
$(tail -40 "$log")
\`\`\`
"
		fi
	done
	docker_housekeeping
	return "$failed"
}

task_gates_for() { fm_list "$1" task_gates; } # phase file -> commands, one per line

phase_gates_for() {
	local gates
	gates="$(fm_list "$1" phase_gates)"
	if [[ -n $gates ]]; then printf '%s\n' "$gates"; else task_gates_for "$1"; fi
}

# =============================================================================
# Claude session
# =============================================================================
progress_filter() {
	if [[ $QUIET == 1 ]]; then
		cat >/dev/null
		return 0
	fi
	jq -R --unbuffered -r '
		fromjson? |
		if .type == "assistant" then
			(.message.content[]? | select(.type == "tool_use") |
				"    ↳ \(.name): \((.input.command // .input.file_path // .input.pattern // .input.description // .input.url // "") | tostring | gsub("[\r\n]+"; " ") | .[0:150])")
		elif .type == "rate_limit_event" and (.rate_limit_info.status // "allowed") != "allowed" then
			"    ! usage limit: \(.rate_limit_info.status) (resets at \(.rate_limit_info.resetsAt // "?"))"
		else empty end' >&2 || true
}

# Directories outside the repository the planning session may read: where the brief came from and
# every existing absolute path a text brief names (a PDF, a reference repository...).
PLAN_ADD_DIRS=()
collect_plan_dirs() {
	local f p origin
	PLAN_ADD_DIRS=()
	origin="$(config_get input_origin)"
	[[ -n $origin && -d $origin ]] && PLAN_ADD_DIRS+=("$origin")
	for f in "$STATE_DIR"/input/*; do
		case "$f" in *.md | *.txt | *.markdown | *.text) ;; *) continue ;; esac
		while IFS= read -r p; do
			p="$(posix_path "$p")"
			[[ -f $p ]] && p="$(dirname "$p")"
			[[ -d $p ]] || continue
			under_repo "$p" && continue
			PLAN_ADD_DIRS+=("$p")
		done < <(absolute_paths_in "$f")
	done
	return 0
}

# run_session <kind> <prompt> <schema> <log> <name> <phase-file>
# kind: task (writes code), plan (writes the plan only) or read-only (review, PR text).
# Runs in the current shell (never in $(...)), so counters and `die` work.
# Result in SESSION_OUTCOME (ok | transient | interrupted) and SESSION_JSON (structured output).
# Protected files and the phase front matter are checked around every session (INTEGRITY_FAILURES).
SESSION_OUTCOME=""
SESSION_JSON=""
run_session() {
	local kind="$1" prompt="$2" schema="$3" log="$4" name="$5" phase_file="$6"
	SESSION_OUTCOME="interrupted"
	SESSION_JSON=""
	SESSIONS_STARTED=$((SESSIONS_STARTED + 1))
	[[ $SESSIONS_STARTED -le $MAX_SESSIONS ]] || die "$EXIT_EXHAUSTED" "limit of $MAX_SESSIONS sessions per run reached (AUTOPILOT_MAX_SESSIONS)"
	check_budget

	# No MCP (--strict-mcp-config without --mcp-config) and no slash commands: the user's connectors do
	# not serve the session but add tokens to the prefix re-read on every call. The dynamic sections
	# (git status, cwd) go into the first message, so the fixed prefix is reused from the cache.
	local args=(-p --output-format stream-json --verbose --json-schema "$(cat "$schema")"
		--permission-prompts none --name "$name" --no-chrome
		--strict-mcp-config --disable-slash-commands --exclude-dynamic-system-prompt-sections)
	case "$kind" in
	read-only)
		# Nothing is written, nothing outside the allowlist runs.
		args+=(--permission-mode dontAsk --tools "Read,Grep,Glob,Bash"
			--allowedTools "Read" "Grep" "Glob" "Bash(git log *)" "Bash(git diff *)" "Bash(git show *)" "Bash(git status)"
			--disallowedTools "${DENY_RULES[@]}")
		;;
	plan)
		args+=(--permission-mode "$PERMISSION_MODE" --disallowedTools "${DISALLOWED_TOOLS[@]}" "${PLAN_DISALLOWED_TOOLS[@]}")
		local d
		for d in "${PLAN_ADD_DIRS[@]}"; do args+=(--add-dir "$d"); done
		;;
	*)
		args+=(--permission-mode "$PERMISSION_MODE" --disallowedTools "${DISALLOWED_TOOLS[@]}" "${DENY_RULES[@]}")
		;;
	esac
	# Claude Code adds its own attribution to the commits a session makes: make it exactly the run's.
	args+=(--settings "$(jq -cn --arg c "$COMMIT_TRAILER" '{attribution: {commit: $c, pr: ""}}')")
	[[ -n $MODEL ]] && args+=(--model "$MODEL")
	[[ -n $EFFORT ]] && args+=(--effort "$EFFORT")
	[[ -n $SESSION_BUDGET_USD ]] && args+=(--max-budget-usd "$SESSION_BUDGET_USD")

	info "session $name · log: $(phase_rel "$log")"
	local rc
	integrity_begin "$phase_file"
	set +e
	# A subshell, not `env`: on macOS `timeout` may be a shell function (gtimeout), which env cannot run.
	(
		[[ $COMPACT_WINDOW -gt 0 ]] && export CLAUDE_CODE_AUTO_COMPACT_WINDOW="$COMPACT_WINDOW"
		timeout --kill-after=60 "$SESSION_TIMEOUT" "$CLAUDE_BIN" "${args[@]}"
	) <"$prompt" 2>"$log.stderr" | tee "$log" | progress_filter
	rc=${PIPESTATUS[0]}
	set -e
	integrity_end

	local result
	result="$(jq -R -c 'fromjson? | select(.type == "result")' "$log" 2>/dev/null | tail -1)"
	if [[ -z $result ]]; then
		if [[ $rc -eq 124 || $rc -eq 137 ]]; then
			warn "session exceeded the ${SESSION_TIMEOUT}s timeout"
		else
			warn "session ended without a result (code $rc); stderr: $(tail -c 400 "$log.stderr" 2>/dev/null | tr '\n' ' ')"
		fi
		if usage_limit_rejected "$log" || is_transient_text "$(cat "$log.stderr" 2>/dev/null)"; then SESSION_OUTCOME="transient"; fi
		return 0
	fi

	# A process can emit more than one `result`: when the session ends without the structured output,
	# the CLI asks for it and the session goes on. The last total_cost_usd is already the process total,
	# but num_turns covers only the last stretch; so the turns are summed.
	local cost subtype is_error structured text turns
	turns="$(jq -R -r 'fromjson? | select(.type == "result") | .num_turns // 0' "$log" 2>/dev/null | awk '{s += $1} END {print s + 0}')"
	cost="$(jq -r '.total_cost_usd // 0' <<<"$result")"
	subtype="$(jq -r '.subtype // ""' <<<"$result")"
	is_error="$(jq -r '.is_error // false' <<<"$result")"
	structured="$(jq -c '.structured_output // empty' <<<"$result")"
	text="$(jq -r '.result // ""' <<<"$result")"
	add_cost "$cost"
	info "session ended · $subtype · US\$ $cost · $turns turns · total US\$ $(total_cost)"

	if [[ $is_error == true || $subtype != success ]]; then
		if usage_limit_rejected "$log" || is_transient_text "$text $subtype"; then
			SESSION_OUTCOME="transient"
		else
			warn "session ended with an error ($subtype): ${text:0:300}"
		fi
		return 0
	fi
	if [[ -z $structured ]]; then
		warn "session did not return the structured output"
		return 0
	fi
	SESSION_OUTCOME="ok"
	SESSION_JSON="$structured"
}

# The CLI ends with is_error and "You've hit your 5-hour limit" when the usage window closes;
# the reliable signal is the last rate_limit_event with status "rejected", not the text.
usage_limit_rejected() {
	[[ $(jq -R -r 'fromjson? | select(.type == "rate_limit_event") | .rate_limit_info.status // empty' "$1" 2>/dev/null | tail -1) == rejected ]]
}

is_transient_text() {
	grep -qiE 'rate.?limit|usage limit|limit reached|hit your .*limit|overloaded|529|503 service|5[0-9][0-9] (internal|bad gateway)|ECONNRESET|ETIMEDOUT|socket hang up|network error|credit balance' <<<"$1"
}

# Waits for the usage window to reopen (resetsAt of the last rate_limit_event) or backs off exponentially.
TRANSIENT_WAITED=0
TRANSIENT_STREAK=0
wait_transient() {
	local log="$1" now reset wait
	TRANSIENT_STREAK=$((TRANSIENT_STREAK + 1))
	now="$(date +%s)"
	reset="$(jq -R -r 'fromjson? | select(.type == "rate_limit_event" and .rate_limit_info.status == "rejected") | .rate_limit_info.resetsAt // empty' "$log" 2>/dev/null | tail -1)"
	if [[ $reset =~ ^[0-9]+$ ]]; then
		# Usage window with a known reopening time: wait until it, plus a margin.
		wait=$(((reset > now ? reset - now : 0) + TRANSIENT_MARGIN))
	else
		wait=$((60 * (1 << (TRANSIENT_STREAK > 5 ? 5 : TRANSIENT_STREAK))))
	fi
	TRANSIENT_WAITED=$((TRANSIENT_WAITED + wait))
	[[ $TRANSIENT_WAITED -le $TRANSIENT_MAX_WAIT ]] ||
		die "$EXIT_EXHAUSTED" "transient errors for more than ${TRANSIENT_MAX_WAIT}s in total; stopping"
	warn "transient error (usage limit or API); waiting ${wait}s before repeating the same attempt"
	notify "autopilot waiting ${wait}s (usage limit/API)"
	sleep "$wait"
}

# =============================================================================
# independent verification of what the session delivered
# =============================================================================
# verify_common <base> <branch> -> accumulates in $VERIFY_FAILURES
VERIFY_FAILURES=""
fail_verify() { VERIFY_FAILURES+="- $*"$'\n'; }

verify_common() {
	local base="$1" br="$2" bad authors touched files
	[[ $(current_branch) == "$br" ]] || {
		fail_verify "The session ended on branch '$(current_branch)', not on '$br'. Go back to '$br'."
		git checkout --quiet "$br" 2>/dev/null || true
	}
	git merge-base --is-ancestor "$base" HEAD ||
		fail_verify "The history below $base was rewritten (rebase/reset). Only this task's commits may be redone."
	tree_dirty && fail_verify "The working tree was left dirty; commit what is deliverable and remove the rest:
$(git status --short | head -20)"
	if bad="$(check_commits "$base..HEAD")"; then :; else
		fail_verify "Commits that break the commit rules (Conventional Commits; no protected word in the message; no AI attribution when the run leaves it out). Redo them with \`git reset --soft $base\` and new commits:
$bad"
	fi
	authors="$(git log --format='%ae' "$base..HEAD" | sort -u | grep -vxF "$EXPECTED_EMAIL" || true)"
	[[ -z $authors ]] || fail_verify "Commits with an unexpected author ($authors); expected $EXPECTED_EMAIL. Do not change the git identity."
	touched="$(local_only_paths_in "$base..HEAD")"
	[[ -z $touched ]] || fail_verify "Commits touch local-only paths, which must never be committed: $touched. Redo them with \`git reset --soft $base\`, \`git reset\` and new commits without those paths (never \`git add -f\`)."
	if has_blocked_strings; then
		files="$(git diff --name-only "$base" HEAD | while IFS= read -r f; do
			[[ -f $f ]] && grep -IiqF -f "$BLOCKED_FILE" "$f" && printf '%s ' "$f"
		done || true)"
		[[ -z $files ]] || fail_verify "Committed files contain a protected word (the tooling or a local-only path): $files. Rewrite those lines in engineering terms."
	fi
	VERIFY_FAILURES+="$INTEGRITY_FAILURES"
	return 0
}

# verify_task <phase-file> <id> <base> <result-json> -> 0 if approved
# The checkboxes are read from the file on disk; the mark needs no commit (the plan is not tracked).
verify_task() {
	local f="$1" id="$2" base="$3" result="$4" br pending report reason="" no_commits=0
	br="$(phase_branch "$f")"
	VERIFY_FAILURES=""
	verify_common "$base" "$br"
	if [[ $(git rev-parse HEAD) == "$base" ]]; then
		no_commits=1
		reason="$(jq -r '.no_commit_reason // ""' <<<"$result")"
		[[ -n $reason ]] || fail_verify "No new commit since $base. If the task really needs no change to tracked files, explain why in \`no_commit_reason\`."
	fi
	task_is_done "$f" "$id" || fail_verify "The task header is not marked: change \`### [ ] $id\` to \`### [x] $id\` in $(phase_rel "$f") (on disk only: the plan is not tracked, do not git add it)."
	pending="$(task_unchecked_criteria "$f" "$id")"
	[[ -z $pending ]] || fail_verify "Acceptance criteria of task $id still with \`- [ ]\` (mark \`[x]\` or \`[-] ... (not applicable: reason)\`):
$pending"

	if [[ -n $VERIFY_FAILURES ]]; then return 1; fi

	if [[ $no_commits -eq 1 ]]; then
		info "task $id made no commit ($reason); code gates skipped"
		return 0
	fi
	if only_docs_changed "$base"; then
		info "task $id changed documentation only; code gates skipped"
		return 0
	fi
	report="$(phase_state_dir "$f")/gates-task-$id.md"
	: >"$report"
	local gates=()
	mapfile -t gates < <(task_gates_for "$f")
	if ! run_gates "task $id" "$report" "${gates[@]}"; then
		VERIFY_FAILURES+="$GATE_FAILURES"
		return 1
	fi
}

# =============================================================================
# planning: one session turns the brief into the spec and the plan
# =============================================================================
plan_needed() { [[ -n $(plan_problems) ]]; }

# Problems with what the planning session left (empty = approved).
verify_plan() { # head-before
	local problems
	[[ $(git rev-parse HEAD) == "$1" ]] || echo "- HEAD moved during planning: the planning session must not commit."
	if tree_dirty; then
		echo "- The planning session changed files outside $STATE_REL/; revert them (planning writes only the spec and the plan):"
		git status --short | head -20 | sed 's/^/    /'
	fi
	printf '%s' "$INTEGRITY_FAILURES"
	problems="$(plan_problems)"
	[[ -z $problems ]] || printf '%s\n' "$problems"
}

# The rules the planner, the task sessions and both reviews share, written once.
design_rules() { cat "$ASSETS_DIR/prompts/design-rules.md"; }

build_plan_prompt() { # failures attempt
	local inputs
	inputs="$(for f in "$STATE_DIR"/input/*; do printf -- '- `%s`\n' "$(phase_rel "$f")"; done)"
	render "$ASSETS_DIR/prompts/plan.md" \
		"INPUTS=$inputs" "SPEC=$STATE_REL/spec.md" "PLAN_DIR=$PLAN_DIR" \
		"TEMPLATES=$STATE_REL/templates" "BASE_BRANCH=$BASE_BRANCH" \
		"FAILURES=${1:-(none: first attempt)}" "ATTEMPT=$2" "MAX_ATTEMPTS=$MAX_ATTEMPTS" \
		"DESIGN_RULES=$(design_rules)" \
		"SELF_CONTAINED=$([[ $SELF_CONTAINED == 1 ]] && echo on || echo off)" \
		"EXISTING_CODE=$(if [[ -n $(git ls-files | head -1) ]]; then echo "The repository already has code: read it before planning and plan on top of it."; else echo "The repository is empty: phase 1 sets the project up from scratch."; fi)" \
		"ENVIRONMENT=$ENVIRONMENT_NOTES"$'\n'"$(delivery_note)"
}

# Fills the config with the settings the planner read from the brief, without overriding flags.
apply_plan_settings() { # json
	local v w
	v="$(jq -r '.settings.self_contained // empty' <<<"$1")"
	[[ -n $(config_get self_contained) || -z $v ]] || config_set self_contained "$([[ $v == true ]] && echo 1 || echo 0)"
	v="$(jq -r '.settings.delivery // empty' <<<"$1")"
	[[ -n $(config_get local) || $v != local ]] || config_set local 1
	v="$(jq -r '.settings.budget_usd // empty' <<<"$1")"
	[[ -n $(config_get budget_usd) || -z $v ]] || ! is_number "$v" || config_set budget_usd "$v"
	v="$(jq -r 'if .settings.attribution == false then "0" else "" end' <<<"$1")"
	[[ -n $(config_get attribution) || -z $v ]] || config_set attribution 0
	# Work that will be judged stops after planning: the owner has to defend these decisions.
	v="$(jq -r '.settings.assessment // empty' <<<"$1")"
	[[ -n $(config_get plan_only) || $v != true ]] || config_set plan_only 1
	while IFS= read -r w; do config_add blocked-terms "$w"; done < <(jq -r '.settings.blocked_terms[]? // empty' <<<"$1")
	while IFS= read -r w; do ensure_excluded "$w"; done < <(jq -r '.settings.local_only_paths[]? // empty' <<<"$1")
	resolve_settings
	load_privacy
	take_pristine_copy
}

plan_project() {
	local sdir="$STATE_DIR/planning" attempt=1 prompt log failures="" head status
	mkdir -p "$sdir/logs"
	collect_plan_dirs
	# The planner writes the spec: it is protected only once the plan is approved (apply_plan_settings).
	local p kept=()
	for p in "${PROTECTED_PATHS[@]}"; do [[ $p == "$STATE_REL/spec.md" ]] || kept+=("$p"); done
	PROTECTED_PATHS=("${kept[@]}")
	take_pristine_copy
	head="$(git rev-parse HEAD)"
	TRANSIENT_WAITED=0
	TRANSIENT_STREAK=0
	info "══════ planning from $(phase_rel "$STATE_DIR/input") ══════"
	while [[ $attempt -le $MAX_ATTEMPTS ]]; do
		prompt="$sdir/prompt-plan-t$attempt.md"
		log="$(fresh_log "$sdir/logs/$RUN_ID-plan-t$attempt")"
		build_plan_prompt "$failures" "$attempt" >"$prompt"
		run_session plan "$prompt" "$ASSETS_DIR/schemas/plan.json" "$log" "autopilot plan t$attempt" ""
		case "$SESSION_OUTCOME" in
		transient)
			wait_transient "$log"
			continue
			;;
		interrupted)
			failures="- The previous planning session ended without a structured answer (timeout, error or interruption). Log: \`$(phase_rel "$log")\`."$'\n'"$INTEGRITY_FAILURES"
			;;
		ok)
			TRANSIENT_STREAK=0
			status="$(jq -r '.status' <<<"$SESSION_JSON")"
			if [[ $status == blocked ]]; then
				write_blocked_report "" "planning" "$SESSION_JSON" "$log"
				die "$EXIT_BLOCKED" "planning blocked: $(jq -r '.blocker // .summary' <<<"$SESSION_JSON")"
			fi
			failures="$(verify_plan "$head")"
			if [[ -z $failures ]]; then
				printf '%s\n' "$SESSION_JSON" >"$sdir/result.json"
				apply_plan_settings "$SESSION_JSON"
				ok "plan approved: $(plan_files | wc -l | tr -d ' ') phase(s), $(for f in $(plan_files); do task_counts "$f"; done | awk '{t += $2} END {print t + 0}') task(s)"
				backup_plan "planning"
				return 0
			fi
			warn "the plan did not pass verification:"$'\n'"$failures"
			;;
		esac
		attempt=$((attempt + 1))
	done
	write_exhausted_report "" "Planning" "$failures"
	die "$EXIT_EXHAUSTED" "the plan did not pass verification after $MAX_ATTEMPTS attempts; see $(phase_rel "$STATE_DIR/REPORT.md")"
}

# =============================================================================
# running a task (with fix attempts)
# =============================================================================
record_notes() { # phase-file json
	printf '%s\n' "$2" >>"$(phase_state_dir "$1")/notes.jsonl"
}

phase_base_ref() { if [[ $LOCAL -eq 1 ]]; then echo "$BASE_BRANCH"; else echo "$REMOTE/$BASE_BRANCH"; fi; }

phase_commits_summary() {
	local s
	s="$(git log --format='- %h %s' "$(phase_base_ref)..HEAD" 2>/dev/null || true)"
	printf '%s\n' "${s:-- (no commits yet)}"
}

# Cuts a P1 task in the plan file on disk; nothing is committed (the plan is not tracked).
skip_p1_task() {
	local f="$1" id="$2"
	local tmp="$f.tmp.$$"
	awk -v id="$id" '
		!done && $0 ~ "^### \\[ \\] " id "[ \t]" { sub(/^### \[ \] /, "### [-] "); done = 1 }
		{ print }' "$f" >"$tmp" && mv "$tmp" "$f"
	info "P1 task $id cut (--skip-p1), on disk only"
}

fresh_log() { # path-without-.jsonl -> a path that does not exist yet
	# The session repeated after a transient error keeps the attempt number and, with the same name,
	# `tee` would overwrite the interrupted session's log. Each repeat gets -r2, -r3...
	local base="$1" n=2 log="$1.jsonl"
	while [[ -e $log ]]; do
		log="$base-r$n.jsonl"
		n=$((n + 1))
	done
	printf '%s\n' "$log"
}

latest_task_log() { # dir id -> path of the task's most recent log, or empty
	local logs=("$1"/logs/*-"$2"-t*.jsonl)
	[[ ${#logs[@]} -gt 0 ]] || return 0
	# Names generated by the script itself (no spaces or newlines).
	# shellcheck disable=SC2012
	ls -t "${logs[@]}" | head -1
}

execute_task() {
	local f="$1" id="$2" title="$3"
	local num sdir base attempt=1 prompt log structured status summary failures=""
	num="$(phase_num "$f")"
	sdir="$(phase_state_dir "$f")"
	base="$(task_base "$f" "$id")"
	TRANSIENT_WAITED=0
	TRANSIENT_STREAK=0

	while [[ $attempt -le $MAX_ATTEMPTS ]]; do
		prompt="$sdir/prompt-$id-t$attempt.md"
		log="$(fresh_log "$sdir/logs/$RUN_ID-$id-t$attempt")"
		if [[ -z $failures ]] && ! tree_dirty && [[ $(git rev-parse HEAD) == "$base" ]]; then
			build_task_prompt "$f" "$id" "$title" "$attempt" >"$prompt"
		else
			[[ -n $failures ]] || failures="- The previous session was interrupted before finishing. Assess the current state and finish the task."
			build_fix_prompt task "$f" "$id" "$title" "$attempt" "$base" "$failures" "$(latest_task_log "$sdir" "$id")" >"$prompt"
		fi

		run_session task "$prompt" "$ASSETS_DIR/schemas/task-result.json" "$log" "autopilot F$num $id t$attempt" "$f"
		structured="$SESSION_JSON"

		case "$SESSION_OUTCOME" in
		transient)
			wait_transient "$log"
			continue
			;;
		interrupted)
			failures="- The previous session ended without a structured answer (timeout, error or interruption). Log: \`$(phase_rel "$log")\`."$'\n'"$INTEGRITY_FAILURES"
			;;
		ok)
			TRANSIENT_STREAK=0
			status="$(jq -r '.status' <<<"$structured")"
			summary="$(jq -r '.summary // ""' <<<"$structured")"
			case "$status" in
			blocked)
				record_notes "$f" "$structured"
				write_blocked_report "$f" "$id" "$structured" "$log"
				die "$EXIT_BLOCKED" "task $id blocked: $(jq -r '.blocker // .summary' <<<"$structured")"
				;;
			failed)
				failures="- The previous session declared failure: $summary"$'\n'"$INTEGRITY_FAILURES"
				;;
			done)
				if verify_task "$f" "$id" "$base" "$structured"; then
					record_notes "$f" "$structured"
					rm -f "$sdir/task-$id.base"
					ok "task $id done and verified ($(git rev-list --count "$base..HEAD") commit(s))"
					backup_plan "phase-$num-task-$id"
					return 0
				fi
				failures="$VERIFY_FAILURES"
				warn "task $id did not pass verification:"$'\n'"$failures"
				;;
			*)
				failures="- Structured output with an invalid status: '$status'."
				;;
			esac
			;;
		esac
		attempt=$((attempt + 1))
	done
	write_exhausted_report "$f" "Task $id — $title" "$failures"
	die "$EXIT_EXHAUSTED" "task $id did not pass verification after $MAX_ATTEMPTS attempts; see $(phase_rel "$STATE_DIR/REPORT.md")"
}

# Fixes something that is not a specific task: phase gates (phase), the PR's CI (ci) or the code
# review's blocking findings (review). Returns 0 when the session finished and the common verification passed.
execute_fix() {
	local mode="$1" f="$2" failures="$3" attempt="$4"
	local num br sdir base prompt log structured status
	num="$(phase_num "$f")"
	br="$(phase_branch "$f")"
	sdir="$(phase_state_dir "$f")"
	base="$(git rev-parse HEAD)"
	TRANSIENT_WAITED=0
	TRANSIENT_STREAK=0
	while :; do
		prompt="$sdir/prompt-$mode-t$attempt.md"
		log="$(fresh_log "$sdir/logs/$RUN_ID-$mode-t$attempt")"
		build_fix_prompt "$mode" "$f" "" "" "$attempt" "$base" "$failures" "" >"$prompt"
		run_session task "$prompt" "$ASSETS_DIR/schemas/task-result.json" "$log" "autopilot F$num $mode t$attempt" "$f"
		if [[ $SESSION_OUTCOME == transient ]]; then
			wait_transient "$log"
			continue
		fi
		break
	done
	[[ $SESSION_OUTCOME == ok ]] || return 1
	structured="$SESSION_JSON"
	status="$(jq -r '.status' <<<"$structured")"
	if [[ $status == blocked ]]; then
		write_blocked_report "$f" "$mode" "$structured" "$log"
		die "$EXIT_BLOCKED" "fix ($mode) blocked: $(jq -r '.blocker // .summary' <<<"$structured")"
	fi
	[[ $status == "done" ]] || return 1
	record_notes "$f" "$structured"
	VERIFY_FAILURES=""
	verify_common "$base" "$br"
	if [[ -n $VERIFY_FAILURES ]]; then
		warn "fix ($mode) did not pass the common verification:"$'\n'"$VERIFY_FAILURES"
		return 1
	fi
}

# =============================================================================
# prompts
# =============================================================================
backticked() { sed 's/^/`/; s/$/`/' | paste -sd ',' - | sed 's/,/, /g'; }

local_only_list() {
	printf '%s\n' "${LOCAL_ONLY_PATTERNS[@]}" | backticked
}

blocked_rule() {
	if [[ $SELF_CONTAINED == 1 ]]; then
		echo "Self-contained mode is on: the repository documents the project only. Never write \`autopilot\`, \`$STATE_REL\`, the plan, phases, tasks or sessions in commit messages, code, comments, documentation or anything tracked; the loop rejects it."
	else
		echo "Commit messages and documentation describe the change in engineering terms; do not mention the plan, phases, tasks or sessions in them."
	fi
	if [[ -s $STATE_DIR/blocked-terms ]] || [[ -n $(absolute_paths_in "$REPO_ROOT/CLAUDE.local.md") ]]; then
		echo "Local-only material (CLAUDE.local.md and the paths it names, and the blocked terms of this run) must never be quoted in anything tracked; the loop rejects any commit or file that contains it."
	fi
}

common_vars() { # phase-file — NUL-separated, because values span several lines
	local f="$1"
	printf '%s\0' \
		"PHASE=$(phase_num "$f")" \
		"PHASE_TITLE=$(phase_title "$f")" \
		"PHASE_FILE=$(phase_rel "$f")" \
		"BRANCH=$(phase_branch "$f")" \
		"BASE_BRANCH=$BASE_BRANCH" \
		"MAX_ATTEMPTS=$MAX_ATTEMPTS" \
		"TASK_GATES=$(task_gates_for "$f" | backticked)" \
		"PHASE_GATES=$(phase_gates_for "$f" | backticked)" \
		"NOTES=$(phase_rel "$(phase_state_dir "$f")/notes.jsonl")" \
		"SPEC=$STATE_REL/spec.md" \
		"ROADMAP=$PLAN_DIR/00-roadmap.md" \
		"LOCAL_ONLY_PATHS=$(local_only_list)" \
		"BLOCKED_RULE=$(blocked_rule)" \
		"DESIGN_RULES=$(design_rules)" \
		"COMMIT_TRAILER=${COMMIT_TRAILER:-(none)}" \
		"ENVIRONMENT=$ENVIRONMENT_NOTES"$'\n'"$(delivery_note)"
}

build_task_prompt() {
	local f="$1" id="$2" title="$3" attempt="$4"
	local vars=()
	mapfile -d '' -t vars < <(common_vars "$f")
	render "$ASSETS_DIR/prompts/task.md" "${vars[@]}" \
		"TASK_ID=$id" "TASK_TITLE=$title" "TASK_PRIORITY=$(task_priority "$f" "$id")" \
		"ATTEMPT=$attempt" "PHASE_COMMITS=$(phase_commits_summary)"
}

build_fix_prompt() {
	local mode="$1" f="$2" id="$3" title="$4" attempt="$5" base="$6" failures="$7" previous_log="$8"
	local vars=() target
	mapfile -d '' -t vars < <(common_vars "$f")
	case "$mode" in
	task) target="finish and fix task **$id — $title** (priority $(task_priority "$f" "$id"))" ;;
	phase) target="fix the phase gates: every task is marked, but the final phase check failed" ;;
	ci) target="fix the CI of the phase's pull request, which failed on GitHub Actions" ;;
	review) target="fix the blocking findings of the review; a finding you prove wrong gets no code change, only the reason in summary" ;;
	esac
	[[ -n $previous_log ]] && previous_log="$(phase_rel "$previous_log")"
	render "$ASSETS_DIR/prompts/fix.md" "${vars[@]}" \
		"MODE=$mode" "TARGET=$target" "TASK_ID=${id:--}" "ATTEMPT=$attempt" "BASE=$base" \
		"FAILURES=$failures" "PREVIOUS_LOG=${previous_log:-(no previous session log)}" \
		"GIT_STATE=$(git_state_summary)" "PHASE_COMMITS=$(phase_commits_summary)"
}

# What a read-only session must read goes into a file: a PreToolUse hook of the user may rewrite
# `git diff` into a command outside the session's allowlist, and then the session never sees the change.
write_phase_diff() { # phase-file -> path
	local out range
	out="$(phase_state_dir "$1")/phase.diff"
	range="$(phase_base_ref)...HEAD"
	{
		git --no-pager diff --no-color --no-ext-diff --stat=200 "$range" &&
			echo &&
			git --no-pager diff --no-color --no-ext-diff "$range"
	} >"$out" || die "$EXIT_EXHAUSTED" "could not write the diff of phase $(phase_num "$1")"
	phase_rel "$out"
}

write_file_list() { # phase-file -> path ("path:lines" of every tracked text file)
	local out
	out="$(phase_state_dir "$1")/files.txt"
	git --no-pager grep --no-color -I -c '' HEAD -- | sed 's/^HEAD://' >"$out" ||
		die "$EXIT_EXHAUSTED" "could not list the tracked files for the final review"
	phase_rel "$out"
}

# Did the session read this file? Only a Read call that did not fail counts.
session_read_file() { # log path
	# The name goes without its slash: Git Bash would rewrite an argument that looks like a path.
	jq -R 'fromjson? | select(type == "object")' "$1" 2>/dev/null | jq -s -e --arg name "${2##*/}" '
		[.[] | select(.type == "user") | .message.content | arrays | .[] | objects
			| select(.type == "tool_result" and .is_error == true) | .tool_use_id] as $failed
		| any(.[] | select(.type == "assistant") | .message.content | arrays | .[] | objects;
			.type == "tool_use" and .name == "Read"
			and ((.input.file_path // "") | gsub("\\\\"; "/") | endswith("/" + $name))
			and (.id as $id | $failed | index($id) | not))' >/dev/null
}

build_final_review_prompt() { # phase-file previous-findings files-path
	local vars=()
	mapfile -d '' -t vars < <(common_vars "$1")
	render "$ASSETS_DIR/prompts/final-review.md" "${vars[@]}" "FILES=$3" \
		"GATES_REPORT=$(cat "$(phase_state_dir "$1")/gates-phase.md" 2>/dev/null)" "PREVIOUS_FINDINGS=$2"
}

build_review_prompt() { # phase-file previous-findings diff-path
	local vars=()
	mapfile -d '' -t vars < <(common_vars "$1")
	render "$ASSETS_DIR/prompts/review.md" "${vars[@]}" "DIFF=$3" \
		"BASE_REF=$(phase_base_ref)" "PHASE_COMMITS=$(phase_commits_summary)" \
		"GATES_REPORT=$(cat "$(phase_state_dir "$1")/gates-phase.md" 2>/dev/null)" "PREVIOUS_FINDINGS=$2"
}

# =============================================================================
# reports for the owner
# =============================================================================
report_head() { # phase-file ("" = planning)
	if [[ -n $1 ]]; then
		printf -- '- **Phase:** %s — %s (`%s`)\n' "$(phase_num "$1")" "$(phase_title "$1")" "$(phase_rel "$1")"
	else
		printf -- '- **Stage:** planning (input in `%s`)\n' "$STATE_REL/input/"
	fi
	printf -- '- **Branch:** `%s` @ %s\n' "$(current_branch)" "$(git rev-parse --short HEAD)"
}

write_blocked_report() { # phase-file id json log
	REPORT_WRITTEN=1
	cat >"$STATE_DIR/REPORT.md" <<EOF
# Autopilot stopped: blocked ($(date '+%Y-%m-%d %H:%M'))

$(report_head "$1")
- **Target:** $2
- **Session log:** \`$(phase_rel "$4")\`

## Reason given by the session
$(jq -r '.blocker // "(not given)"' <<<"$3")

## Summary
$(jq -r '.summary // ""' <<<"$3")

## Git state left by the session
$(git_state_summary)

## How to resume
Resolve the blocker (or record the decision in the brief or the plan), leave the tree clean (commit what
is a deliverable or discard it) and resume: \`/autopilot --resume\` or \`$ORIGIN_SCRIPT run\`. The loop
continues on the same branch and task.
EOF
	error "report: $(phase_rel "$STATE_DIR/REPORT.md")"
}

write_exhausted_report() { # phase-file target failures
	REPORT_WRITTEN=1
	cat >"$STATE_DIR/REPORT.md" <<EOF
# Autopilot stopped: attempts exhausted ($(date '+%Y-%m-%d %H:%M'))

$(report_head "$1")
- **Target:** $2
- **Attempts:** $MAX_ATTEMPTS (AUTOPILOT_MAX_ATTEMPTS)
- **Logs:** \`$(if [[ -n $1 ]]; then phase_rel "$(phase_state_dir "$1")/logs"; else echo "$STATE_REL/planning/logs"; fi)\`

## Last failed verification
$3

## How to resume
Fix it by hand (or adjust the plan) and resume: \`/autopilot --resume\` or \`$ORIGIN_SCRIPT run\`.
EOF
	error "report: $(phase_rel "$STATE_DIR/REPORT.md")"
}

# The body of a roadmap section, subsections included.
roadmap_section() { # title
	awk -v t="$1" '
		/^#+ / { match($0, /^#+/); if (p && RLENGTH <= level) p = 0 }
		p
		/^#+ / && !p && index($0, t) { p = 1; level = RLENGTH }' "$REPO_ROOT/$PLAN_DIR/00-roadmap.md" 2>/dev/null || true
}

# Nits still open: they never block, so the final report is the only place the owner sees them. The final review
# judges the nits of the phases again, so once it has a verdict only its list counts.
open_nits() {
	local files=("$STATE_DIR"/phases/*/*-nits.jsonl) final
	final="$(phase_state_dir "$(plan_files | tail -1)")/final-review-nits.jsonl"
	[[ ! -f $final ]] || files=("$final")
	[[ ${#files[@]} -gt 0 ]] || return 0
	jq -r -s 'unique_by([.file, .summary]) | .[]
		| "- `\(.file)\(if .line then ":\(.line)" else "" end)` \(.summary)\n  - Suggested fix: \(.suggested_fix)"' "${files[@]}"
}

# The stop after planning: the decisions the owner approves, or changes, before any code exists.
write_plan_report() {
	REPORT_WRITTEN=1
	cat >"$STATE_DIR/REPORT.md" <<EOF
# Autopilot stopped: the plan waits for your approval ($(date '+%Y-%m-%d %H:%M'))

No code was written. These are the decisions the whole project will be built on. If you prefer a rejected
option, edit \`$PLAN_DIR/00-roadmap.md\` and the phases it changes, or delete \`$STATE_REL/\` and start again
with your preference in the brief.

## Decisions
$(roadmap_section "Decisions")

## Assumptions
$(roadmap_section "Assumptions")

## How to resume
\`/autopilot --resume\` or \`$ORIGIN_SCRIPT run\`.
EOF
	ok "report: $(phase_rel "$STATE_DIR/REPORT.md")"
}

# The report of a run that delivered everything: what is left to the owner.
write_done_report() {
	local left nits
	left="$(roadmap_section "Left to the owner")"
	nits="$(open_nits)"
	{
		printf '# Autopilot finished (%s)\n\nEvery requested phase is delivered. Total cost: US$ %s.\n' "$(date '+%Y-%m-%d %H:%M')" "$(total_cost)"
		[[ -z ${left//[[:space:]]/} ]] || printf '\n## Left to you by the plan\n%s\n' "$left"
		[[ -z $nits ]] || printf '\n## Notes the reviews left open\nNone blocked the delivery. Read them before you present the work.\n%s\n' "$nits"
		if git cat-file -e HEAD:docs/ai-usage.md 2>/dev/null; then
			printf '\n## Complete docs/ai-usage.md\nIt was written inside the run and cannot know what came after it. Add only what really happens:\n'
			printf -- '- **Human role:** what you check by hand, the fixes you ask for, the code you review.\n'
			printf -- '- **Limits:** what those checks cover and what they do not.\n'
		fi
	} >"$STATE_DIR/REPORT.md"
	ok "report: $(phase_rel "$STATE_DIR/REPORT.md")"
}

# The report of a stop whose caller wrote none of its own: delivery, budget, disk and the other exhaustions.
write_stop_report() { # code message
	case "$1" in "$EXIT_OK" | "$EXIT_USAGE" | "$EXIT_INTERRUPTED") return 0 ;; esac
	[[ $REPORT_WRITTEN -eq 0 && -n $STATE_DIR && -d $STATE_DIR ]] || return 0
	REPORT_WRITTEN=1
	local resume
	case "$1" in
	"$EXIT_DELIVERY") resume="Fix the cause (the gh account or token, branch protection, a remote that moved, or a red CI) and resume" ;;
	"$EXIT_BUDGET") resume="Raise the budget (\`--budget\`, or \`budget_usd\` in \`$STATE_REL/config\`) and resume" ;;
	"$EXIT_DISK") resume="Free disk space (or adjust AUTOPILOT_MIN_FREE_GB) and resume" ;;
	*) resume="Fix it by hand (or adjust the plan) and resume" ;;
	esac
	cat >"$STATE_DIR/REPORT.md" <<EOF
# Autopilot stopped: code $1 ($(date '+%Y-%m-%d %H:%M'))

- **Branch:** \`$(current_branch)\` @ $(git rev-parse --short HEAD 2>/dev/null)

## Reason
$2

## Git state
$(git_state_summary)

## How to resume
$resume: \`/autopilot --resume\` or \`$ORIGIN_SCRIPT run\`.
EOF
	error "report: $(phase_rel "$STATE_DIR/REPORT.md")"
}

# =============================================================================
# closing the phase: gates, review, PR, CI and merge
# =============================================================================
close_phase_gates() {
	local f="$1" report attempt=1 gates=()
	report="$(phase_state_dir "$f")/gates-phase.md"
	mapfile -t gates < <(phase_gates_for "$f")
	while :; do
		: >"$report"
		if run_gates "phase $(phase_num "$f")" "$report" "${gates[@]}"; then
			ok "phase gates green"
			return 0
		fi
		[[ $attempt -le $MAX_ATTEMPTS ]] || {
			write_exhausted_report "$f" "Phase gates" "$GATE_FAILURES"
			die "$EXIT_EXHAUSTED" "gates of phase $(phase_num "$f") still red after $MAX_ATTEMPTS fixes"
		}
		warn "phase gates red; opening a fix session ($attempt/$MAX_ATTEMPTS)"
		execute_fix phase "$f" "$GATE_FAILURES" "$attempt" || warn "the fix session did not finish; trying again"
		attempt=$((attempt + 1))
	done
}

review_findings() { # review-json severity("" = all) -> Markdown list
	jq -r --arg s "$2" '.findings[] | select($s == "" or .severity == $s) |
		"- [\(.severity)] `\(.file)\(if .line then ":\(.line)" else "" end)` \(.summary)\n  - Failure scenario: \(.failure_scenario)\n  - Suggested fix: \(.suggested_fix)"' <<<"$1"
}

# Read-only review after the phase gates and before the PR: of the phase's diff (kind "code") or, before the
# last delivery, of the whole repository (kind "final"), which sees what no single diff shows. The gates
# prove what is tested; the review looks for what is not. A blocking finding opens a fix session, then
# the gates run again and the review repeats (up to MAX_ATTEMPTS fixes). Nits never block; each review gets
# the open ones and lists again those that still hold, and the last list goes to the final report.
review_phase() { # phase-file kind(code|final)
	local f="$1" kind="$2" sdir num report nits evidence prompt log json blocking n=0 fixes=0 broken=0 previous="(none: first review)"
	sdir="$(phase_state_dir "$f")"
	num="$(phase_num "$f")"
	report="$sdir/review.md"
	[[ $kind != final ]] || report="$sdir/final-review.md"
	nits="$sdir/$kind-review-nits.jsonl"
	# New reviews make an earlier final verdict stale.
	rm -f "$nits" "$sdir/final-review-nits.jsonl"
	if [[ $kind == final ]]; then
		json="$(open_nits)"
		[[ -z $json ]] || previous="Nits of the phase reviews:"$'\n'"$json"
	fi
	TRANSIENT_WAITED=0
	TRANSIENT_STREAK=0
	while :; do
		n=$((n + 1))
		prompt="$sdir/prompt-$kind-review-$n.md"
		log="$(fresh_log "$sdir/logs/$RUN_ID-$kind-review-$n")"
		if [[ $kind == final ]]; then
			evidence="$(write_file_list "$f")"
			build_final_review_prompt "$f" "$previous" "$evidence" >"$prompt"
		else
			evidence="$(write_phase_diff "$f")"
			build_review_prompt "$f" "$previous" "$evidence" >"$prompt"
		fi
		run_session read-only "$prompt" "$ASSETS_DIR/schemas/review.json" "$log" "autopilot F$num $kind-review $n" "$f"
		if [[ $SESSION_OUTCOME == transient ]]; then
			wait_transient "$log"
			continue
		fi
		if [[ $SESSION_OUTCOME == ok ]] && ! session_read_file "$log" "$evidence"; then
			warn "the review never read $evidence; its verdict does not count"
			SESSION_OUTCOME="interrupted"
		fi
		if [[ $SESSION_OUTCOME != ok ]]; then
			# No verdict is not an approval: the phase does not ship unreviewed.
			broken=$((broken + 1))
			[[ $broken -lt $MAX_ATTEMPTS ]] || {
				write_exhausted_report "$f" "${kind^} review" "- The review ended $broken times without a verdict, or without reading \`$evidence\`. Last log: \`$(phase_rel "$log")\`."
				die "$EXIT_EXHAUSTED" "$kind review of phase $num gave no valid verdict after $broken sessions"
			}
			warn "review session ended without a valid verdict; reviewing again"
			continue
		fi
		TRANSIENT_STREAK=0
		json="$SESSION_JSON"
		printf '# %s review %s of phase %s\n\n%s\n\n%s\n' "${kind^}" "$n" "$num" "$(jq -r '.summary' <<<"$json")" \
			"$(review_findings "$json" "")" >"$report"
		jq -c '.findings[] | select(.severity == "nit")' <<<"$json" >"$nits"
		blocking="$(review_findings "$json" blocking)"
		if [[ -z $blocking ]]; then
			ok "$kind review approved phase $num ($(jq '.findings | length' <<<"$json") non-blocking note(s); $(phase_rel "$report"))"
			return 0
		fi
		[[ $fixes -lt $MAX_ATTEMPTS ]] || {
			write_exhausted_report "$f" "${kind^} review" "$blocking"
			die "$EXIT_EXHAUSTED" "$kind review of phase $num still has blocking findings after $MAX_ATTEMPTS fixes"
		}
		fixes=$((fixes + 1))
		warn "$kind review found blocking issues; opening a fix session ($fixes/$MAX_ATTEMPTS):"$'\n'"$blocking"
		execute_fix review "$f" "$blocking" "$fixes" || warn "the review fix session did not finish; reviewing again"
		close_phase_gates "$f"
		previous="$(review_findings "$json" "")"
	done
}

# Disk only: the plan is not tracked, so nothing is committed. The backup is the recovery path.
mark_phase_done() {
	local f="$1"
	[[ $(phase_status "$f") == "done" ]] && return 0
	fm_set "$f" status "done"
	rm -f "$(phase_state_dir "$f")"/task-*.base
	ok "phase $(phase_num "$f") marked done in $(phase_rel "$f") (on disk only)"
	backup_plan "phase-$(phase_num "$f")"
}

record_pr() { # phase-file pr-number — disk only, like mark_phase_done
	[[ $(fm_get "$1" pr) == "$2" ]] && return 0
	fm_set "$1" pr "$2"
	info "PR #$2 recorded in $(phase_rel "$1") (on disk only)"
	backup_plan "phase-$(phase_num "$1")"
}

# The spec and plan as project documents: paths to them become relative, so links work in docs/plan/.
published_copy() { # < source > copy
	local s="${STATE_REL//./\\.}"
	sed -E -e "s#$s/plan/##g" -e "s#$s/spec\\.md#spec.md#g" \
		-e "s#\`$s/templates/([^\`]+)\`#the \`\\1\` template#g"
}

published_index() { # dir -> README.md of the published plan
	local f
	printf '# Spec and plan\n\nThe written spec and the phased plan this project was built from, as they stood when the latest phase was delivered. In the phases, `[x]` marks a met criterion and `[-]` one not met or not applicable, with the reason beside it.\n\n'
	[[ ! -f $1/spec.md ]] || printf -- '- [spec.md](spec.md): the requirements, numbered.\n'
	for f in "$1"/*.md; do
		case "${f##*/}" in
		README.md | spec.md) ;;
		00-roadmap.md) printf -- '- [00-roadmap.md](00-roadmap.md): scope, decisions, assumptions and the definition of done.\n' ;;
		*) printf -- '- [%s](%s): %s\n' "${f##*/}" "${f##*/}" "$(fm_get "$f" title)" ;;
		esac
	done
}

# Commits the current spec and plan to docs/plan/ on the phase branch, so the pull request carries them.
# Self-contained mode keeps them local, like the rest of the state.
publish_plan() {
	[[ $SELF_CONTAINED != 1 ]] || return 0
	local tmp="$STATE_DIR/published-plan" src hit trailer=()
	rm -rf "$tmp"
	mkdir -p "$tmp"
	for src in "$STATE_DIR/spec.md" "$REPO_ROOT/$PLAN_DIR"/*.md; do
		[[ -f $src ]] && published_copy <"$src" >"$tmp/${src##*/}"
	done
	# Nothing ever marks the roadmap's checklist, so its empty boxes would read as work not done.
	sed -E 's/^([[:space:]]*[-*]) \[ \] /\1 /' "$tmp/00-roadmap.md" >"$tmp/roadmap" && mv "$tmp/roadmap" "$tmp/00-roadmap.md"
	published_index "$tmp" >"$tmp/README.md"
	if has_blocked_strings; then
		hit="$(grep -rihoF -f "$BLOCKED_FILE" "$tmp" | head -1 || true)"
		[[ -z $hit ]] || die "$EXIT_DELIVERY" "refusing to publish the plan to $PUBLISHED_PLAN_REL/: it contains a protected word ($hit); remove it from the plan and resume"
	fi
	mkdir -p "$REPO_ROOT/$PUBLISHED_PLAN_REL"
	cp "$tmp"/*.md "$REPO_ROOT/$PUBLISHED_PLAN_REL/"
	git add -- "$PUBLISHED_PLAN_REL" || die "$EXIT_DELIVERY" "could not stage $PUBLISHED_PLAN_REL/ (is it ignored?)"
	git diff --cached --quiet -- "$PUBLISHED_PLAN_REL" && return 0
	[[ -z $COMMIT_TRAILER ]] || trailer=(-m "$COMMIT_TRAILER")
	git commit -q -m "docs(plan): publish the spec and plan" "${trailer[@]}" -- "$PUBLISHED_PLAN_REL" ||
		die "$EXIT_DELIVERY" "could not commit $PUBLISHED_PLAN_REL/"
	ok "spec and plan published to $PUBLISHED_PLAN_REL/"
}

# Neutral text built only from the title, the commit subjects (already guarded) and the gate results.
fallback_pr() { # phase-file -> "title\nbody"
	local f="$1"
	printf 'feat: %s\n' "$(phase_title "$f" | tr '[:upper:]' '[:lower:]')"
	printf '## Summary\n\n%s.\n\n### Commits\n%s\n\n### Validation\n%s\n' \
		"$(phase_title "$f")" "$(phase_commits_summary)" \
		"$(cat "$(phase_state_dir "$f")/gates-phase.md" 2>/dev/null)"
}

build_pr_text() { # phase-file -> writes title and body to $sdir/pr-title.txt and pr-body.md
	local f="$1" sdir prompt log title="" body="" vars=()
	sdir="$(phase_state_dir "$f")"
	prompt="$sdir/prompt-pr.md"
	log="$(fresh_log "$sdir/logs/$RUN_ID-pr")"
	mapfile -d '' -t vars < <(common_vars "$f")
	render "$ASSETS_DIR/prompts/pr.md" "${vars[@]}" "DIFF=$(write_phase_diff "$f")" \
		"PHASE_COMMITS=$(phase_commits_summary)" \
		"GATES_REPORT=$(cat "$sdir/gates-phase.md" 2>/dev/null)" >"$prompt"
	# One session only: if writing fails (transient errors included), the fallback text is enough.
	run_session read-only "$prompt" "$ASSETS_DIR/schemas/pr.json" "$log" "autopilot F$(phase_num "$f") pr" "$f"
	if [[ $SESSION_OUTCOME == ok ]]; then
		title="$(jq -r '.title // ""' <<<"$SESSION_JSON" | head -1)"
		body="$(jq -r '.body // ""' <<<"$SESSION_JSON")"
	fi
	if [[ -z $title || -z $body ]] || ! grep -qE "$CONVENTIONAL_RE" <<<"$title"; then
		warn "the session's PR text failed or broke the title format; using the fallback text"
		title=""
	elif text_has_blocked "$title"$'\n'"$body" "$PR_BLOCKED_FILE"; then
		warn "the session's PR text contains a protected word; using the fallback text"
		title=""
	fi
	if [[ -z $title ]]; then
		local fb
		fb="$(fallback_pr "$f")"
		title="$(head -1 <<<"$fb")"
		body="$(tail -n +2 <<<"$fb")"
	fi
	printf '%s\n' "$title" >"$sdir/pr-title.txt"
	if [[ -n $PR_FOOTER ]]; then
		printf '%s\n\n%s\n' "$body" "$PR_FOOTER" >"$sdir/pr-body.md"
	else
		printf '%s\n' "$body" >"$sdir/pr-body.md"
	fi
}

PR_NUMBER=""
open_or_get_pr() { # phase-file -> PR_NUMBER
	local f="$1" br sdir
	br="$(phase_branch "$f")"
	sdir="$(phase_state_dir "$f")"
	PR_NUMBER="$(gh_ pr list --head "$br" --state open --json number -q '.[0].number' 2>/dev/null || true)"
	if [[ -n $PR_NUMBER ]]; then
		info "PR #$PR_NUMBER already open for $br"
		return 0
	fi
	build_pr_text "$f"
	gh_ pr create --base "$BASE_BRANCH" --head "$br" --title "$(cat "$sdir/pr-title.txt")" \
		--body-file "$sdir/pr-body.md" >&2 || die "$EXIT_DELIVERY" "failed to create the PR for $br"
	PR_NUMBER="$(gh_ pr list --head "$br" --state open --json number -q '.[0].number')"
	[[ -n $PR_NUMBER ]] || die "$EXIT_DELIVERY" "PR created, but not found for $br"
	ok "PR #$PR_NUMBER opened: $(cat "$sdir/pr-title.txt")"
}

# Last check before anything leaves the machine.
push_branch() {
	local br="$1" exposed bad
	exposed="$(repo_exposures)" || die "$EXIT_DELIVERY" "refusing to push $br: $exposed"
	exposed="$(local_only_paths_in "$REMOTE/$BASE_BRANCH..HEAD")"
	[[ -z $exposed ]] || die "$EXIT_DELIVERY" "refusing to push $br: commits touch local-only paths: $exposed"
	bad="$(check_commits "$REMOTE/$BASE_BRANCH..HEAD")" || die "$EXIT_DELIVERY" "refusing to push $br: commits break the commit rules:
$bad"
	git push --quiet -u "$REMOTE" "$br" 2>&1 | sed 's/^/    /' >&2 || die "$EXIT_DELIVERY" "push of $br failed (did the remote diverge?)"
}

# Waits for the PR checks. 0 = green or none; 1 = red (logs in $CI_FAILURES).
CI_FAILURES=""
wait_ci() {
	local pr="$1" f="$2" n start
	CI_FAILURES=""
	sleep 20 # the checks take a few seconds to register
	n="$(gh_ pr checks "$pr" --json name -q 'length' 2>/dev/null || echo 0)"
	if [[ ${n:-0} -eq 0 ]]; then
		info "PR #$pr has no CI checks; moving on"
		return 0
	fi
	info "waiting for $n check(s) of PR #$pr"
	start=$SECONDS
	local token_env=""
	[[ -n $GH_USER ]] && token_env="GH_TOKEN=\"\$(gh auth token --user '$GH_USER')\" "
	if timeout "$CI_TIMEOUT" bash -c "${token_env}gh pr checks '$pr' --watch --interval 30 >/dev/null 2>&1"; then
		ok "CI green in $((SECONDS - start))s"
		return 0
	fi
	local sdir log run_ids id
	sdir="$(phase_state_dir "$f")"
	log="$sdir/ci-failure-$RUN_ID.log"
	: >"$log"
	run_ids="$(gh_ run list --branch "$(phase_branch "$f")" --limit 5 --json databaseId,conclusion -q '.[] | select(.conclusion == "failure") | .databaseId' 2>/dev/null || true)"
	for id in $run_ids; do gh_ run view "$id" --log-failed >>"$log" 2>&1 || true; done
	CI_FAILURES="- The CI of PR #$pr failed. Logs of the failed steps: \`$(phase_rel "$log")\`. Last lines:
\`\`\`
$(tail -60 "$log")
\`\`\`
- Checks: $(gh_ pr checks "$pr" 2>&1 | head -20 | tr '\t' ' ')"
	return 1
}

merge_pr() {
	local pr="$1" br="$2" sha state
	sha="$(git rev-parse HEAD)"
	gh_ pr merge "$pr" --rebase --delete-branch --match-head-commit "$sha" >&2 ||
		die "$EXIT_DELIVERY" "merge of PR #$pr failed (conflict with $BASE_BRANCH or branch protection)"
	state="$(gh_ pr view "$pr" --json state -q .state)"
	[[ $state == MERGED ]] || die "$EXIT_DELIVERY" "PR #$pr did not become MERGED (state: $state)"
	git checkout --quiet "$BASE_BRANCH"
	git pull --quiet --ff-only "$REMOTE" "$BASE_BRANCH"
	git branch -D "$br" >/dev/null 2>&1 || true
	git fetch --quiet --prune "$REMOTE"
	ok "PR #$pr merged (rebase); $BASE_BRANCH at $(git rev-parse --short HEAD)"
}

deliver_phase() {
	local f="$1" br pr attempt=1
	br="$(phase_branch "$f")"
	# Here and not in run_phase, so a delivery resumed after a stop publishes too.
	publish_plan
	if [[ $LOCAL -eq 1 ]]; then
		git checkout --quiet "$BASE_BRANCH"
		git merge --quiet --ff-only "$br" || die "$EXIT_DELIVERY" "$br is not a fast-forward of $BASE_BRANCH"
		git branch -d "$br" >/dev/null
		ok "phase $(phase_num "$f") merged locally into $BASE_BRANCH"
		return 0
	fi
	push_branch "$br"
	open_or_get_pr "$f"
	pr="$PR_NUMBER"
	record_pr "$f" "$pr"
	until wait_ci "$pr" "$f"; do
		[[ $attempt -le $MAX_ATTEMPTS ]] || {
			write_exhausted_report "$f" "CI of PR #$pr" "$CI_FAILURES"
			die "$EXIT_DELIVERY" "CI of PR #$pr still red after $MAX_ATTEMPTS fixes"
		}
		warn "CI red; opening a fix session ($attempt/$MAX_ATTEMPTS)"
		execute_fix ci "$f" "$CI_FAILURES" "$attempt" || warn "the CI fix session did not finish"
		push_branch "$br"
		attempt=$((attempt + 1))
	done
	if [[ $OPT_NO_MERGE -eq 1 ]]; then
		ok "PR #$pr ready for review (--no-merge); the loop stops here because the next phase depends on the merge"
		notify "autopilot: PR #$pr of phase $(phase_num "$f") waiting for review"
		exit "$EXIT_OK"
	fi
	merge_pr "$pr" "$br"
}

# =============================================================================
# main loop
# =============================================================================
# No other phase of the plan is pending, whatever range this run was given.
is_last_phase() {
	local other
	while IFS= read -r other; do
		[[ $other == "$1" || $(phase_status "$other") == "done" ]] || return 1
	done < <(plan_files)
}

run_phase() {
	local f="$1" num line id title rest last=""
	num="$(phase_num "$f")"
	info "══════ phase $num — $(phase_title "$f") ══════"
	check_dependencies "$f"
	NEEDS_DOCKER=0
	if phase_needs_docker "$f"; then NEEDS_DOCKER=1; fi
	ensure_phase_branch "$f"

	while :; do
		line="$(next_task "$f")"
		[[ -n $line ]] || break
		rest="${line#*|}"
		id="${rest%%|*}"
		title="${rest#*|}"
		[[ $id != "$last" ]] || die "$EXIT_EXHAUSTED" "task $id is still pending after being approved (bug in the plan or the script)"
		last="$id"
		if [[ $OPT_SKIP_P1 -eq 1 ]] && task_is_p1 "$f" "$id"; then
			skip_p1_task "$f" "$id"
			continue
		fi
		info "────── task $id — $title ($(task_priority "$f" "$id"))"
		ensure_space
		execute_task "$f" "$id" "$title"
	done

	info "every task of phase $num is marked; final phase check"
	close_phase_gates "$f"
	review_phase "$f" code
	if is_last_phase "$f"; then review_phase "$f" final; fi
	mark_phase_done "$f"
	deliver_phase "$f"
	notify "autopilot: phase $num done"
}

cmd_run() {
	parse_run_flags "$@"
	require_repo
	# Saved, so a later run or --resume keeps it.
	[[ $OPT_NO_ATTRIBUTION -eq 0 || $OPT_DRY_RUN -eq 1 ]] || config_set attribution 0
	trap on_exit EXIT
	trap on_signal INT TERM
	preflight_common

	if plan_needed; then
		[[ -n $(ls -A "$STATE_DIR/input" 2>/dev/null) ]] ||
			die "$EXIT_USAGE" "no plan and no brief: start with \`autopilot start <brief>\` (a file or the text itself)"
		if [[ $OPT_DRY_RUN -eq 1 ]]; then
			echo "Next step    : planning from $STATE_REL/input/ (one session writes $STATE_REL/spec.md and $PLAN_DIR/)"
			return 0
		fi
		if [[ -f $STATE_DIR/REPORT.md ]]; then mv -f "$STATE_DIR/REPORT.md" "$STATE_DIR/REPORT.previous.md"; fi
		plan_project
	fi
	if [[ $PLAN_ONLY == 1 ]]; then
		config_set plan_only 0
		write_plan_report
		ok "plan ready in $PLAN_DIR/; read its decisions in $STATE_REL/REPORT.md and resume with \`/autopilot --resume\` or \`$ORIGIN_SCRIPT run\`"
		notify "autopilot: plan ready for review"
		return 0
	fi
	local problems
	problems="$(plan_problems)"
	[[ -z $problems ]] || die "$EXIT_USAGE" "the plan is invalid; fix it or delete $PLAN_DIR/ to plan again:"$'\n'"$problems"
	preflight_delivery

	if [[ $OPT_DRY_RUN -eq 1 ]]; then
		dry_run
		return 0
	fi
	# The previous stop report is no longer "current" once the loop runs again.
	if [[ -f $STATE_DIR/REPORT.md ]]; then mv -f "$STATE_DIR/REPORT.md" "$STATE_DIR/REPORT.previous.md"; fi
	owner_log "run started: delivery by $([[ $LOCAL == 1 ]] && echo "local merge" || echo "pull request and CI"), budget US\$ $TOTAL_BUDGET_USD, $(awk 'NF{n++} END{print n+0}' "$STATE_DIR/blocked-terms" 2>/dev/null || echo 0) protected word(s), self-contained $([[ $SELF_CONTAINED == 1 ]] && echo on || echo off)"

	local f done_count=0 br
	br="$(current_branch)"
	if [[ $br == feature/phase-* ]]; then
		# Resuming on a phase branch: the base does not have its commits yet.
		f="$(phase_file_by_branch "$br")" || die "$EXIT_USAGE" "branch $br matches no file in $PLAN_DIR"
		if [[ $(phase_status "$f") == "done" ]]; then
			info "phase $(phase_num "$f") is done on $br, but not delivered yet; resuming the delivery"
			deliver_phase "$f"
			done_count=1
		fi
	else
		# The plan is on disk, not on the branch: a phase marked done whose branch still exists was never
		# delivered, and the next phase would start from a base without its code.
		f="$(undelivered_phase)"
		[[ -z $f ]] || die "$EXIT_USAGE" "phase $(phase_num "$f") is marked done but its branch $(phase_branch "$f") still exists (not delivered). Check it out and run again to deliver it, or delete the branch"
		[[ $br == "$BASE_BRANCH" ]] || warn "leaving branch '$br' for $BASE_BRANCH"
		sync_base
	fi
	while :; do
		if [[ -n $OPT_MAX_PHASES && $done_count -ge $OPT_MAX_PHASES ]]; then
			ok "limit of $OPT_MAX_PHASES phase(s) per run reached (--max-phases)"
			return 0
		fi
		f="$(next_phase)"
		if [[ -z $f ]]; then
			ok "no pending phase in the requested range — work done (total cost US\$ $(total_cost))"
			write_done_report
			notify "autopilot: every requested phase is done"
			return 0
		fi
		run_phase "$f"
		done_count=$((done_count + 1))
	done
}

# The loop switches branches and bash reads the script lazily. Running from a copy in
# .autopilot/bin guarantees that nothing (a checkout, an update of the skill) changes the code being run.
reexec_from_snapshot() {
	[[ -z ${AUTOPILOT_SNAPSHOT:-} ]] || return 0
	local snap="$STATE_DIR/bin/$RUN_ID" d
	mkdir -p "$snap/scripts"
	cp "$SCRIPT_PATH" "$snap/scripts/autopilot.sh"
	for d in prompts schemas templates; do cp -R "$ASSETS_DIR/$d" "$snap/$d"; done
	find "$STATE_DIR/bin" -mindepth 1 -maxdepth 1 -type d -mtime +7 -exec rm -rf {} + 2>/dev/null || true
	AUTOPILOT_SNAPSHOT=1 AUTOPILOT_RUN_ID="$RUN_ID" AUTOPILOT_ORIGIN="${AUTOPILOT_ORIGIN:-$SCRIPT_PATH}" exec bash "$snap/scripts/autopilot.sh" "$@"
}

dry_run() {
	local f line rest id title
	f="$(next_phase)"
	[[ -n $f ]] || {
		ok "no pending phase"
		return 0
	}
	line="$(next_task "$f")"
	echo "Next phase   : $(phase_num "$f") — $(phase_title "$f") ($(phase_rel "$f"))"
	echo "Branch       : $(phase_branch "$f")"
	echo "Depends on   : $(fm_deps "$f")"
	echo "Task gates   : $(task_gates_for "$f" | paste -sd ';' -)"
	echo "Phase gates  : $(phase_gates_for "$f" | paste -sd ';' -)"
	if [[ -n $line ]]; then
		rest="${line#*|}"
		id="${rest%%|*}"
		title="${rest#*|}"
		echo "Next task    : $id — $title ($(task_priority "$f" "$id"))"
		local p="$STATE_DIR/dry-run-prompt.md"
		build_task_prompt "$f" "$id" "$title" 1 >"$p"
		echo "Prompt       : $(phase_rel "$p") ($(wc -c <"$p" | tr -d ' ') bytes)"
	else
		echo "Next task    : (none — only closing the phase is left: gates, review, PR and merge)"
	fi
	echo "Session      : $CLAUDE_BIN -p --permission-mode $PERMISSION_MODE${MODEL:+ --model $MODEL}${EFFORT:+ --effort $EFFORT} (timeout ${SESSION_TIMEOUT}s, $MAX_ATTEMPTS attempts)"
	echo "Review       : read-only code review of the phase diff after the phase gates (blocking findings → fix, gates, review again); before the last delivery, a final review of the whole repository"
	echo "Delivery     : $([[ $LOCAL -eq 1 ]] && echo 'local merge' || echo "push + PR + CI$([[ $OPT_NO_MERGE -eq 1 ]] && echo ' (no merge)' || echo ' + merge --rebase')")"
	if [[ $LOCAL -eq 0 ]] && has_remote; then
		resolve_gh_user
		echo "GitHub       : ${GH_USER:-active} account ($GH_USER_WHY)"
	fi
	echo "Self-contained: $([[ $SELF_CONTAINED == 1 ]] && echo on || echo off) · budget US\$ $TOTAL_BUDGET_USD (spent US\$ $(total_cost)) · attribution $([[ -n $COMMIT_TRAILER ]] && echo on || echo off)"
	echo "Local-only      : $(local_only_list)"
	echo "Plan backup  : $PLAN_BACKUP_ROOT"
}

parse_run_flags() {
	while [[ $# -gt 0 ]]; do
		case "$1" in
		--phase) OPT_ONLY_PHASE="${2:?--phase needs a number}"; shift ;;
		--until) OPT_UNTIL_PHASE="${2:?--until needs a number}"; shift ;;
		--max-phases) OPT_MAX_PHASES="${2:?--max-phases needs a number}"; shift ;;
		--attempts) MAX_ATTEMPTS="${2:?--attempts needs a number}"; shift ;;
		--model) MODEL="${2:?--model needs a value}"; shift ;;
		--effort) EFFORT="${2:?--effort needs a value}"; shift ;;
		--timeout) SESSION_TIMEOUT="${2:?--timeout needs seconds}"; shift ;;
		--budget) OPT_BUDGET="${2:?--budget needs US dollars}"; shift ;;
		--no-merge) OPT_NO_MERGE=1 ;;
		--no-attribution) OPT_NO_ATTRIBUTION=1 ;;
		--local) OPT_LOCAL=1 ;;
		--skip-p1) OPT_SKIP_P1=1 ;;
		--dry-run) OPT_DRY_RUN=1 ;;
		-q | --quiet) QUIET=1 ;;
		-h | --help) usage; exit 0 ;;
		*) die "$EXIT_USAGE" "unknown flag: $1 (see --help)" ;;
		esac
		shift
	done
	local v
	for v in "$OPT_ONLY_PHASE" "$OPT_UNTIL_PHASE" "$OPT_MAX_PHASES" "$MAX_ATTEMPTS" "$SESSION_TIMEOUT" "$COMPACT_WINDOW"; do
		[[ -z $v ]] || is_uint "$v" || die "$EXIT_USAGE" "invalid numeric value: $v"
	done
	[[ -z $OPT_BUDGET ]] || is_number "$OPT_BUDGET" || die "$EXIT_USAGE" "invalid budget: $OPT_BUDGET"
	[[ -z $OPT_ONLY_PHASE ]] || OPT_ONLY_PHASE=$((10#$OPT_ONLY_PHASE))
	[[ -z $OPT_UNTIL_PHASE ]] || OPT_UNTIL_PHASE=$((10#$OPT_UNTIL_PHASE))
}

# =============================================================================
# start: prepare the repository and the input, then run (detached by default)
# =============================================================================
init_repo() {
	if [[ -z $REPO_ROOT ]]; then
		(cd "$TARGET_DIR" && git init -q -b "$BASE_BRANCH") || die "$EXIT_USAGE" "git init failed in $TARGET_DIR"
		set_repo "$(cd "$TARGET_DIR" && git rev-parse --show-toplevel)"
		info "initialized an empty git repository in $REPO_ROOT"
	fi
	cd "$REPO_ROOT"
	if ! git rev-parse --verify --quiet HEAD >/dev/null; then
		git commit -q --allow-empty -m "chore: initialize repository" || die "$EXIT_USAGE" "could not create the initial commit (is git user.name/user.email set?)"
		info "created the initial commit on $(current_branch)"
	fi
}

cmd_start() {
	local input="" origin="" tmp foreground=0 plan_only="" self_contained="" local_="" budget="" attribution="" a run_args=()
	local excludes=() words=()
	while [[ $# -gt 0 ]]; do
		case "$1" in
		--self-contained) self_contained=1 ;;
		--no-self-contained) self_contained=0 ;;
		--local) local_=1 ;;
		--no-attribution) attribution=0 ;;
		--budget) budget="${2:?--budget needs US dollars}"; shift ;;
		--exclude) excludes+=("${2:?--exclude needs a path pattern}"); shift ;;
		--block-term) words+=("${2:?--block-term needs a term}"); shift ;;
		--plan-only) plan_only=1 ;;
		--no-plan-only) plan_only=0 ;;
		--foreground) foreground=1 ;;
		--model | --effort | --attempts | --timeout) run_args+=("$1" "${2:?$1 needs a value}"); shift ;;
		--no-merge | --skip-p1 | -q | --quiet) run_args+=("$1") ;;
		-h | --help) usage; exit 0 ;;
		-*) die "$EXIT_USAGE" "unknown flag: $1 (see --help)" ;;
		*)
			[[ -z $input ]] || die "$EXIT_USAGE" "start takes one brief (a file path, or the text in quotes)"
			input="$1"
			;;
		esac
		shift
	done
	[[ -n $input ]] || die "$EXIT_USAGE" "start needs a brief: a file (.pdf, .docx, .md, .txt) or the text itself"
	[[ -z $budget ]] || is_number "$budget" || die "$EXIT_USAGE" "invalid budget: $budget"
	require_cmd git jq awk
	init_repo
	mkdir -p "$STATE_DIR"
	ensure_excluded "${ALWAYS_LOCAL_ONLY[@]}" "${excludes[@]}"
	if [[ -n $(plan_files) && -z $(plan_problems) ]]; then
		die "$EXIT_USAGE" "a plan already exists in $PLAN_DIR/; resume it with \`/autopilot --resume\` (or \`$ORIGIN_SCRIPT run\`), or delete $STATE_REL/ to start over"
	fi
	if [[ -d $STATE_DIR/lock ]] && kill -0 "$(cat "$STATE_DIR/lock/pid" 2>/dev/null || echo 0)" 2>/dev/null; then
		die "$EXIT_USAGE" "a run is already active (pid $(cat "$STATE_DIR/lock/pid")); see \`autopilot status\`"
	fi

	# The brief may already sit in .autopilot/input (the skill writes inline text there): copy it aside first.
	tmp="$(mktemp -d)"
	if [[ -f $input ]]; then
		origin="$(cd "$(dirname "$input")" && pwd)"
		if under_repo "$origin"; then origin=""; fi
		cp "$input" "$tmp/"
		info "brief: $input"
	else
		printf '%s\n' "$input" >"$tmp/brief.md"
		info "brief: inline text ($(wc -l <"$tmp/brief.md" | tr -d ' ') lines)"
	fi
	rm -rf "$STATE_DIR/input" "${REPO_ROOT:?}/$PLAN_DIR" "$STATE_DIR/spec.md"
	mkdir -p "$STATE_DIR/input"
	cp "$tmp"/* "$STATE_DIR/input/"
	rm -rf "$tmp"
	config_set input_origin "$origin"
	[[ -z $self_contained ]] || config_set self_contained "$self_contained"
	[[ -z $local_ ]] || config_set local "$local_"
	[[ -z $budget ]] || config_set budget_usd "$budget"
	[[ -z $attribution ]] || config_set attribution "$attribution"
	config_set plan_only "$plan_only"
	for a in "${words[@]}"; do config_add blocked-terms "$a"; done
	install_templates

	if [[ $foreground -eq 1 ]]; then
		reexec_from_snapshot run "${run_args[@]}"
		cmd_run "${run_args[@]}"
		return
	fi
	spawn_detached run "${run_args[@]}"
}

# Starts `autopilot <args>` in the background, outliving the shell that called it (and Claude Code's
# Bash tool, which ends its jobs when the call returns). Output goes to .autopilot/console.log.
spawn_detached() {
	local a log="$STATE_DIR/console.log" pid="" i
	mkdir -p "$STATE_DIR"
	for a in "$@"; do
		[[ $a != *[[:space:]\'\"]* ]] || die "$EXIT_USAGE" "cannot detach with the argument '$a'; use --foreground"
	done
	[[ $ORIGIN_SCRIPT != *\'* && $REPO_ROOT != *\'* ]] || die "$EXIT_USAGE" "cannot detach from a path with a quote; use --foreground"
	: >>"$log"
	rm -f "$STATE_DIR/detached.pid"
	if is_windows; then
		# A process started by Windows itself (Start-Process) is outside the caller's job and survives it.
		# Mixed form (C:/x/y.sh): bash accepts it and dirname still works on it.
		local ps_args bash_exe
		ps_args="'\"$(cygpath -m "$ORIGIN_SCRIPT")\"'"
		for a in "$@"; do ps_args+=",'$a'"; done
		bash_exe="$(cygpath -w "$(command -v bash)")"
		AUTOPILOT_DETACHED=1 powershell.exe -NoProfile -NonInteractive -Command \
			"Start-Process -WindowStyle Hidden -WorkingDirectory '$(cygpath -w "$REPO_ROOT")' -FilePath '$bash_exe' -ArgumentList $ps_args" ||
			die "$EXIT_USAGE" "could not start the detached run; use --foreground"
	else
		if command -v setsid >/dev/null 2>&1; then
			AUTOPILOT_DETACHED=1 nohup setsid bash "$ORIGIN_SCRIPT" "$@" </dev/null >>"$log" 2>&1 &
		else
			AUTOPILOT_DETACHED=1 nohup bash "$ORIGIN_SCRIPT" "$@" </dev/null >>"$log" 2>&1 &
		fi
	fi
	for i in $(seq 1 30); do
		pid="$(cat "$STATE_DIR/detached.pid" 2>/dev/null || true)"
		[[ -n $pid ]] && break
		sleep 1
	done
	[[ -n $pid ]] || die "$EXIT_USAGE" "the detached run did not start; see $log, or use --foreground"
	cat <<EOF
autopilot is running in the background (pid $pid) in $REPO_ROOT
  progress : tail -f $STATE_REL/console.log
  status   : bash "$ORIGIN_SCRIPT" status
  stop     : bash "$ORIGIN_SCRIPT" stop
  resume   : bash "$ORIGIN_SCRIPT" run --detach
EOF
}

# =============================================================================
# other subcommands
# =============================================================================
active_pid() {
	local pid
	pid="$(cat "$STATE_DIR/lock/pid" 2>/dev/null || true)"
	[[ -n $pid ]] && kill -0 "$pid" 2>/dev/null && printf '%s\n' "$pid"
	return 0
}

cmd_status() {
	require_repo
	cd "$REPO_ROOT"
	local f num st done_ total br mark pend pid
	pid="$(active_pid)"
	if [[ -n $pid ]]; then echo "Run          : active (pid $pid) · tail -f $STATE_REL/console.log"; else echo "Run          : not running"; fi
	if [[ -z $(plan_files) ]]; then
		echo "Plan         : none yet$([[ -n $(ls -A "$STATE_DIR/input" 2>/dev/null) ]] && echo " (brief in $STATE_REL/input/, planning pending)")"
	else
		printf '%-4s %-8s %-6s %-8s %s\n' "Ph." "Status" "Tasks" "Next" "Title"
		while IFS= read -r f; do
			num="$(phase_num "$f")"
			st="$(phase_status "$f")"
			read -r done_ total < <(task_counts "$f")
			br="$(phase_branch "$f")"
			pend="$(next_task "$f" | cut -d'|' -f2)"
			mark=""
			git show-ref --verify --quiet "refs/heads/$br" && mark=" [local branch]"
			[[ $(current_branch) == "$br" ]] && mark=" [checked out]"
			printf '%-4s %-8s %-6s %-8s %s%s\n' "F$num" "$st" "$done_/$total" "${pend:--}" "$(phase_title "$f")" "$mark"
		done < <(plan_files)
	fi
	if [[ -f $STATE_DIR/REPORT.md ]]; then printf '\nLast stop report: %s\n' "$(phase_rel "$STATE_DIR/REPORT.md")"; fi
	local budget
	budget="$(config_get budget_usd)"
	printf 'Total session cost: US$ %s (budget US$ %s)\n' "$(total_cost)" "${budget:-$DEFAULT_BUDGET_USD}"
	printf 'Plan backups: %s\n' "$PLAN_BACKUP_ROOT"
}

cmd_stop() {
	require_repo
	local pid
	pid="$(active_pid)"
	[[ -n $pid ]] || {
		echo "no active run"
		return 0
	}
	kill -TERM "$pid"
	echo "sent TERM to pid $pid; it stops when the current session or gate ends (the next run resumes from there)"
}

cmd_validate() {
	require_repo
	local problems
	problems="$(plan_problems)"
	if [[ -z $problems ]]; then
		echo "ok: the plan in $PLAN_DIR/ is valid ($(plan_files | wc -l | tr -d ' ') phases)"
	else
		echo "the plan in $PLAN_DIR/ is invalid:" >&2
		printf '%s\n' "$problems" >&2
		return 1
	fi
}

cmd_check_commits() {
	require_repo
	cd "$REPO_ROOT"
	resolve_settings
	load_privacy
	local range="${1:-HEAD}" bad
	if bad="$(check_commits "$range")"; then
		echo "ok: every commit in '$range' follows the commit rules"
	else
		echo "commits breaking the commit rules in '$range':" >&2
		printf '%s\n' "$bad" >&2
		return 1
	fi
}

usage() {
	cat <<'EOF'
autopilot — turns a brief into reviewed, tested, merged pull requests, one phase at a time
(one zero-context `claude -p` session per task; branch, gates, code review, PR and merge per phase).

Run it from the target directory (or set AUTOPILOT_REPO). An empty directory becomes a git repository.

Usage:
  autopilot.sh start <brief> [flags]   plan from the brief, then run the loop in the background
  autopilot.sh run [flags]             resume: plan if needed, then run the pending phases
  autopilot.sh status                  run state, phases, tasks and total cost
  autopilot.sh next                    what would run now, without running it (= run --dry-run)
  autopilot.sh validate                check the plan's format
  autopilot.sh stop                    stop the active run after its current step
  autopilot.sh check-commits [range]   check the commit rules on a range (default: HEAD)
  autopilot.sh version | help

<brief> is a file (.pdf, .docx, .md, .txt) or the text itself. A brief may name other files (the
requirements PDF, a reference repository) and settings in plain words; the planner reads them.

Flags of start (saved in .autopilot/config; they win over the brief):
  --self-contained / --no-self-contained   the delivered repository references only what it
                   contains: no "autopilot", plan or loop internals in commits, files or PRs (default off)
  --local          no push/PR: each phase merges locally (default: local when there is no remote)
  --budget USD     total budget for the run (default 25; 0 = no limit)
  --exclude PAT    one more local-only path (gitignore pattern), repeatable
  --block-term T    a term nothing tracked may contain, repeatable
  --no-attribution no AI trailer on commits, no footer on PRs (also a flag of run)
  --plan-only / --no-plan-only   stop after planning, so you can review the plan; then `run`
                   (default: only when the brief is an assessment, such as a take-home)
  --foreground     run in this terminal instead of the background

Flags of run (and start):
  --phase N        only phase N             --until N       stop after phase N
  --max-phases K   at most K phases         --attempts N    attempts per task (default 3)
  --model M        model of the sessions    --effort E      low|medium|high|xhigh|max
  --timeout S      timeout per session (s)  --skip-p1       cut "**Priority:** P1" tasks
  --no-merge       open the PR and stop     --local         merge locally this run
  --budget USD     budget for this run      --detach        run in the background
  --dry-run        show the next step and its prompt, without running anything
  -q, --quiet      hide the session's tool progress

Environment variables (default): AUTOPILOT_REPO (current directory), AUTOPILOT_PERMISSION_MODE (auto),
AUTOPILOT_MODEL, AUTOPILOT_EFFORT, AUTOPILOT_COMPACT_WINDOW (200000; 0 = model window),
AUTOPILOT_MAX_ATTEMPTS (3), AUTOPILOT_SESSION_TIMEOUT (7200), AUTOPILOT_SESSION_BUDGET_USD,
AUTOPILOT_TOTAL_BUDGET_USD, AUTOPILOT_GATE_TIMEOUT (3600), AUTOPILOT_CI_TIMEOUT (3600),
AUTOPILOT_TRANSIENT_MAX_WAIT (21600), AUTOPILOT_TRANSIENT_MARGIN (60), AUTOPILOT_MIN_FREE_GB (10; 0
disables), AUTOPILOT_BUILD_CACHE_MAX (5GB), AUTOPILOT_PROTECT_MAX_MB (50), AUTOPILOT_GH_ACCOUNT
(empty | owner | <login>), AUTOPILOT_COMMIT_TRAILER and AUTOPILOT_PR_FOOTER (every commit and PR of
the run, the sessions' included; empty = none; set, they win over --no-attribution), AUTOPILOT_NOTIFY_CMD (gets
$AUTOPILOT_MSG), AUTOPILOT_CLAUDE_BIN, AUTOPILOT_BASE_BRANCH (main), AUTOPILOT_REMOTE (origin),
AUTOPILOT_PLAN_BACKUP_DIR (~/.autopilot-backups/<repo name>).

Exit codes: 0 ok · 1 usage/precondition · 2 declared blocker · 3 attempts exhausted
· 4 push/PR/CI/merge · 5 budget · 6 low disk space · 130 interrupted.
EOF
}

main() {
	local cmd="${1:-help}" a detach=0 args=()
	[[ $# -gt 0 ]] && shift
	REPO_ROOT="$( (cd "$TARGET_DIR" && git rev-parse --show-toplevel) 2>/dev/null)" || REPO_ROOT=""
	[[ -z $REPO_ROOT ]] || set_repo "$REPO_ROOT"
	if [[ ${AUTOPILOT_DETACHED:-} == 1 && -n $REPO_ROOT ]]; then
		unset AUTOPILOT_DETACHED
		mkdir -p "$STATE_DIR"
		exec >>"$STATE_DIR/console.log" 2>&1 </dev/null
		echo "$$" >"$STATE_DIR/detached.pid"
	fi
	case "$cmd" in
	start) cmd_start "$@" ;;
	run)
		for a in "$@"; do if [[ $a == --detach ]]; then detach=1; else args+=("$a"); fi; done
		if [[ $detach -eq 1 ]]; then
			require_repo
			spawn_detached run "${args[@]}"
			return 0
		fi
		[[ -z $REPO_ROOT ]] || reexec_from_snapshot run "${args[@]}"
		cmd_run "${args[@]}"
		;;
	next) cmd_run --dry-run "$@" ;;
	status) cmd_status ;;
	stop) cmd_stop ;;
	validate) cmd_validate ;;
	check-commits) cmd_check_commits "$@" ;;
	version | --version) echo "autopilot $AUTOPILOT_VERSION" ;;
	help | -h | --help) usage ;;
	*)
		usage >&2
		exit "$EXIT_USAGE"
		;;
	esac
}

main "$@"
