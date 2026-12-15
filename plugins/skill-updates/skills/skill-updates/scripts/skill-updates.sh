#!/usr/bin/env bash
# skill-updates: report which installed Claude Code skills and plugins have a newer version upstream,
# with the command that applies each update. It reports only; it never updates anything.
#
#   skill-updates.sh          check now and print the report as text
#   skill-updates.sh --hook   SessionStart hook: check at most once a day, print the report as a
#                             systemMessage (nothing when there is nothing to say)
#
# Update sources it recognizes (README.md): an entry in ~/.claude/skill-updates.json, the
# `npx skills` lock, a uv tool or pip package named like the skill, and plugin marketplaces
# without auto-update. Each file is read by one jq call: a process costs ~70 ms on Git Bash.
# jq programs and bash -c bodies are single-quoted on purpose.
# shellcheck disable=SC2016
set -uo pipefail

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
STATE_DIR="${CLAUDE_PLUGIN_DATA:-${XDG_CACHE_HOME:-$HOME/.cache}/skill-updates}"
CONFIG="$CLAUDE_DIR/skill-updates.json"
LOCK="$HOME/.agents/.skill-lock.json"
TIMEOUT="${SKILL_UPDATES_TIMEOUT:-10}"

updates=() pinned=() nosource=() failures=()
declare -A cfg=() lock=() uv_pkg=() uv_ver=() pip_ver=() tree=()
pip_loaded=0

# jq.exe on Windows ends lines with CRLF.
jqr() { jq "$@" | tr -d '\r'; }
http_get() { curl -fsSL --max-time "$TIMEOUT" "$1"; }
# GitHub REST: through gh when it has a token (5000 requests/h), otherwise anonymous (60/h).
gh_api() {
	if command -v gh >/dev/null 2>&1 && gh auth token >/dev/null 2>&1; then
		gh api "$1"
	else
		curl -fsSL --max-time "$TIMEOUT" -H 'Accept: application/vnd.github+json' "https://api.github.com/$1"
	fi
}
# True when version $1 is newer than $2.
newer() { [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1) == "$1" ]]; }
version_in() { grep -oE '[0-9]+(\.[0-9]+)+[^[:space:]]*' | head -n1; }

load_files() {
	local s k v
	if [[ -f $CONFIG ]]; then
		while IFS=$'\t' read -r s k v; do cfg[$s:$k]=$v; done < <(
			jqr -r '.skills // {} | to_entries[] | .key as $s | .value | to_entries[] | [$s, .key, (.value | tostring)] | @tsv' "$CONFIG"
		) || failures+=("could not parse $CONFIG")
	fi
	if [[ -f $LOCK ]]; then
		local t src p h
		while IFS=$'\t' read -r s t src p h; do lock[$s]=$t$'\t'$src$'\t'$p$'\t'$h; done < <(
			jqr -r '(.skills // .) | to_entries[] | select(.value | type == "object") | .key as $k | .value |
				[$k, .sourceType, .source, .skillPath, .skillFolderHash] | @tsv' "$LOCK"
		)
	fi
	if command -v uv >/dev/null 2>&1; then
		local line pkg=""
		while IFS= read -r line; do
			line=${line%$'\r'}
			if [[ $line =~ ^([A-Za-z0-9._-]+)\ v([^ ]+) ]]; then
				pkg=${BASH_REMATCH[1]} uv_ver[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]} uv_pkg[${BASH_REMATCH[1]}]=${BASH_REMATCH[1]}
			elif [[ -n $pkg && $line =~ ^-\ ([^ ]+) ]]; then
				uv_pkg[${BASH_REMATCH[1]}]=$pkg
			fi
		done < <(uv tool list 2>/dev/null)
	fi
}

# pip is slow to start, so it is asked once, and only when a skill matched nothing else.
load_pip() {
	((pip_loaded)) && return 0
	pip_loaded=1
	command -v pip >/dev/null 2>&1 || return 0
	local name ver
	while IFS='=' read -r name _ ver; do pip_ver[${name,,}]=${ver%$'\r'}; done < <(pip list --format=freeze 2>/dev/null)
}

pypi_latest() { http_get "https://pypi.org/pypi/$1/json" | jqr -r '.info.version'; }

# --- an entry in the config: commands that print the current and the latest version ------------------
check_config() {
	local name=$1 have latest
	[[ -n ${cfg[$name:current]:-} && -n ${cfg[$name:latest]:-} ]] || return 1
	have=$(bash -c "${cfg[$name:current]}" 2>/dev/null | version_in)
	latest=$(bash -c "${cfg[$name:latest]}" 2>/dev/null | version_in)
	if [[ -z $have || -z $latest ]]; then
		failures+=("$name: the current or latest command in $CONFIG printed no version")
	elif newer "$latest" "$have"; then
		updates+=("$name ($have -> $latest): ${cfg[$name:update]:-see $CONFIG}")
	fi
}

# --- npx skills lock: the installed folder hash against the folder's git tree hash upstream ----------
upstream_tree() { # repo folder -> tree sha of that folder at the default branch
	local repo=$1 folder=$2 parent n sha
	if [[ $folder == . ]]; then
		gh_api "repos/$repo/commits/HEAD" | jqr -r '.commit.tree.sha'
		return
	fi
	parent=$(dirname "$folder")
	[[ $parent == . ]] && parent=""
	if [[ -z ${tree[$repo:$parent:]+x} ]]; then
		local json
		json=$(gh_api "repos/$repo/contents/$parent") || return 1
		tree[$repo:$parent:]=1
		while IFS=$'\t' read -r n sha; do tree[$repo:$parent:$n]=$sha; done < <(jqr -r '.[] | [.name, .sha] | @tsv' <<<"$json")
	fi
	echo "${tree[$repo:$parent:$(basename "$folder")]:-}"
}

check_lock() {
	local name=$1 type repo path have want
	[[ -n ${lock[$name]:-} ]] || return 1
	IFS=$'\t' read -r type repo path have <<<"${lock[$name]}"
	if [[ $type != github ]]; then
		nosource+=("$name: installed by npx skills from $type, not checked")
		return 0
	fi
	if ! want=$(upstream_tree "$repo" "$(dirname "$path")") || [[ -z $want ]]; then
		failures+=("$name: could not read $repo/$(dirname "$path") on GitHub")
	elif [[ $want != "$have" ]]; then
		updates+=("$name (npx skills, $repo): ${cfg[$name:update]:-npx skills update -g $name}")
	fi
}

# --- a uv tool or pip package named like the skill (or one of its commands) --------------------------
check_python() {
	local name=$1 pkg have latest dir pin
	if [[ -n ${uv_pkg[$name]:-} ]]; then
		pkg=${uv_pkg[$name]} have=${uv_ver[${uv_pkg[$name]}]}
	else
		load_pip
		[[ -n ${pip_ver[${name,,}]:-} ]] || return 1
		pkg=$name have=${pip_ver[${name,,}]}
		latest=$(pypi_latest "$pkg") || { failures+=("$name: could not reach PyPI for $pkg"); return 0; }
		newer "$latest" "$have" && updates+=("$name (pip $pkg $have -> $latest): ${cfg[$name:update]:-pip install -U $pkg}")
		return 0
	fi
	latest=$(pypi_latest "$pkg") || { failures+=("$name: could not reach PyPI for $pkg"); return 0; }
	newer "$latest" "$have" || return 0
	dir=$(uv tool dir 2>/dev/null | tr -d '\r')
	command -v cygpath >/dev/null 2>&1 && dir=$(cygpath -u "$dir")
	pin=$(sed -n 's/.*specifier = "==\([^"]*\)".*/\1/p' "$dir/$pkg/uv-receipt.toml" 2>/dev/null | head -n1)
	if [[ -n $pin ]]; then
		pinned+=("$name: uv tool $pkg pinned at $pin, $latest available")
	else
		updates+=("$name (uv tool $pkg $have -> $latest): ${cfg[$name:update]:-uv tool upgrade $pkg}")
	fi
}

check_skills() {
	local dir name
	for dir in "$CLAUDE_DIR"/skills/*/; do
		name=$(basename "$dir")
		[[ $name == synced || ! -f $dir/SKILL.md || ${cfg[$name:ignore]:-} == true ]] && continue
		check_config "$name" || check_lock "$name" || check_python "$name" ||
			nosource+=("$name: no update source (add it to $CONFIG, or reinstall it with an installer that records where it came from)")
	done
}

# --- plugins from marketplaces without auto-update ----------------------------------------------------
# The marketplace is read from the clone Claude Code keeps of it, after a `git fetch` of its default
# branch: the same git credentials Claude Code installs with, so private and non-GitHub marketplaces
# work. The fetch moves FETCH_HEAD only; the checkout Claude Code uses stays as it is.
fetch_market() { # marketplace clone -> 0 when FETCH_HEAD holds the remote default branch
	local loc=$1 t=()
	command -v timeout >/dev/null 2>&1 && t=(timeout "$((TIMEOUT * 3))")
	GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never "${t[@]}" git -C "$loc" fetch --quiet origin HEAD 2>/dev/null
}

market_version() { # marketplace clone, plugin -> version published upstream
	local loc=$1 plugin=$2 kind val ref
	# The entry's version, or where its plugin.json lives: "path <dir>" in the marketplace, or
	# "repo <owner/name> <ref>" on GitHub.
	IFS=$'\t' read -r kind val ref < <(git -C "$loc" show FETCH_HEAD:.claude-plugin/marketplace.json 2>/dev/null | jqr -r --arg p "$plugin" '
		.plugins[] | select(.name == $p) |
		if .version then ["version", .version]
		elif (.source | type) == "string" then ["path", (.source | sub("^\\./"; "") | sub("/$"; ""))]
		elif .source.repo then ["repo", .source.repo, (.source.ref // "HEAD")]
		elif (.source.url // "" | test("github\\.com")) then
			["repo", (.source.url | capture("github\\.com[/:](?<r>[^/]+/[^/]+?)(\\.git)?$").r), (.source.ref // "HEAD")]
		else ["none", ""] end | @tsv')
	case $kind in
	version) echo "$val" ;;
	path) git -C "$loc" show "FETCH_HEAD:${val:+$val/}.claude-plugin/plugin.json" 2>/dev/null | jqr -r '.version // empty' ;;
	# shortcut: a plugin hosted outside its marketplace is read over HTTPS without credentials, so a
	# private one fails the check; fetch its repository with git too if that comes up.
	repo) http_get "https://raw.githubusercontent.com/$val/$ref/.claude-plugin/plugin.json" | jqr -r '.version // empty' ;;
	*) return 1 ;;
	esac
}

check_plugins() {
	local installed="$CLAUDE_DIR/plugins/installed_plugins.json" known="$CLAUDE_DIR/plugins/known_marketplaces.json"
	local settings="$CLAUDE_DIR/settings.json" key have loc mkt latest
	[[ -f $installed ]] || return 0
	[[ -f $settings ]] || settings=/dev/null
	[[ -f $known ]] || known=/dev/null
	declare -A fetched=()
	# One row per user-scope plugin that is enabled and whose marketplace does not auto-update.
	# shortcut: only Anthropic's official marketplace defaults to auto-update; a marketplace added from
	# claude.ai does too but leaves no trace in these files, so it is checked like a third-party one.
	while IFS=$'\t' read -r key have loc; do
		mkt=${key#*@}
		[[ -n $loc ]] && command -v cygpath >/dev/null 2>&1 && loc=$(cygpath -u "$loc")
		if [[ -z $loc ]] || ! git -C "$loc" rev-parse --git-dir >/dev/null 2>&1; then
			nosource+=("$key: its marketplace has no git clone here, not checked")
			continue
		fi
		if [[ -z ${fetched[$mkt]+x} ]]; then
			fetch_market "$loc" && fetched[$mkt]=ok || fetched[$mkt]=failed
		fi
		if [[ ${fetched[$mkt]} == failed ]]; then
			failures+=("$key: could not fetch its marketplace $mkt (network, or git credentials that need a prompt)")
		elif ! latest=$(market_version "$loc" "${key%@*}") || [[ -z $latest ]]; then
			failures+=("$key: could not read the version $mkt publishes")
		elif newer "$latest" "$have"; then
			updates+=("$key ($have -> $latest): claude plugin marketplace update $mkt && claude plugin update $key")
		fi
	done < <(jqr -rn --slurpfile s "$settings" --slurpfile k "$known" --slurpfile i "$installed" '
		($s[0] // {}) as $set | ($k[0] // {}) as $mk |
		$i[0].plugins | to_entries[] | .key as $key | ($key | split("@")[1]) as $m |
		select($set.enabledPlugins[$key] != false) |
		([$set.extraKnownMarketplaces[$m].autoUpdate, $mk[$m].autoUpdate, ($m == "claude-plugins-official")]
			| map(select(. != null)) | first) as $auto |
		select($auto != true) |
		.value[] | select(.scope == "user") |
		[$key, .version, ($mk[$m].installLocation // "")] | @tsv')
}

report() {
	local l
	((${#updates[@]} + ${#pinned[@]} + ${#nosource[@]} + ${#failures[@]})) || return 0
	echo "skill-updates ($1):"
	if ((${#updates[@]})); then echo "Updates available:"; for l in "${updates[@]}"; do echo "  - $l"; done; fi
	if ((${#pinned[@]})); then echo "Pinned, not upgraded:"; for l in "${pinned[@]}"; do echo "  - $l"; done; fi
	if ((${#nosource[@]})); then echo "Not checked:"; for l in "${nosource[@]}"; do echo "  - $l"; done; fi
	if ((${#failures[@]})); then echo "Check failures:"; for l in "${failures[@]}"; do echo "  - $l"; done; fi
}

run_check() {
	local tool
	for tool in jq curl git; do
		command -v "$tool" >/dev/null 2>&1 || { echo "skill-updates: $tool is not installed, nothing was checked"; return 0; }
	done
	load_files
	check_skills
	check_plugins
	report "$1"
}

main() {
	local today
	today=$(date +%F)
	if [[ ${1:-} != --hook ]]; then
		run_check "$today"
		return 0
	fi
	if ! command -v jq >/dev/null 2>&1; then
		echo "skill-updates: jq is not installed, nothing was checked" >&2
		return 2 # SessionStart shows stderr to the user on exit code 2
	fi
	mkdir -p "$STATE_DIR"
	if [[ $(cat "$STATE_DIR/date" 2>/dev/null) != "$today" ]]; then
		run_check "$today" >"$STATE_DIR/report.txt.tmp" && mv "$STATE_DIR/report.txt.tmp" "$STATE_DIR/report.txt"
		echo "$today" >"$STATE_DIR/date"
	fi
	[[ -s $STATE_DIR/report.txt ]] && jq -Rsc '{systemMessage: .}' <"$STATE_DIR/report.txt" | tr -d '\r'
	return 0
}

main "$@"
