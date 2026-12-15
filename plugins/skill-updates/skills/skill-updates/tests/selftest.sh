#!/usr/bin/env bash
# skill-updates selftest: a fake home with skills, a skills lock, uv tools, a pip package, a config and
# plugins, and fake gh/curl/uv/pip that answer from fixtures. No network, a few seconds.
# jq programs and bash -c bodies are single-quoted on purpose.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SU="$HERE/../scripts/skill-updates.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

failures=0
passed=0
check() { # description command...
	local d="$1"
	shift
	if "$@"; then
		echo "  ok: $d"
		passed=$((passed + 1))
	else
		echo "  FAILED: $d"
		failures=$((failures + 1))
	fi
}
has() { grep -qF -- "$1" <<<"$out"; }
lacks() { ! grep -qF -- "$1" <<<"$out"; }

export HOME="$TMP/home"
unset CLAUDE_CONFIG_DIR CLAUDE_PLUGIN_DATA XDG_CACHE_HOME
export XDG_CACHE_HOME="$TMP/cache"
C="$HOME/.claude"
STUB="$TMP/stub"
BIN="$TMP/bin"
mkdir -p "$C/plugins" "$HOME/.agents" "$STUB" "$BIN"

# --- fakes: a URL or API path maps to a file named after it ------------------------------------------
cat >"$BIN/curl" <<'EOF'
#!/usr/bin/env bash
f="$STUB/$(printf '%s' "${!#}" | tr -c 'A-Za-z0-9.' '_')"
[[ -f $f ]] && cat "$f" || exit 22
EOF
cat >"$BIN/gh" <<'EOF'
#!/usr/bin/env bash
[[ $1 == auth ]] && exit 0
f="$STUB/$(printf '%s' "https://api.github.com/$2" | tr -c 'A-Za-z0-9.' '_')"
[[ -f $f ]] && cat "$f" || exit 1
EOF
cat >"$BIN/uv" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
"tool list") printf 'bu-tool v1.0.8\n- bu-tool\ngraphy v0.9.1\n- graphify\nfresh v2.0.0\n- fresh\n' ;;
"tool dir") echo "$UV_DIR" ;;
esac
EOF
cat >"$BIN/pip" <<'EOF'
#!/usr/bin/env bash
printf 'pipskill==1.0\nother==3.0\n'
EOF
chmod +x "$BIN"/*
export PATH="$BIN:$PATH" STUB UV_DIR="$TMP/uv"
stub() { printf '%s' "$2" >"$STUB/$(printf '%s' "$1" | tr -c 'A-Za-z0-9.' '_')"; }

mkdir -p "$UV_DIR/bu-tool" "$UV_DIR/graphy"
echo 'requirements = [{ name = "bu-tool", specifier = "==1.0.8" }]' >"$UV_DIR/bu-tool/uv-receipt.toml"
echo 'requirements = [{ name = "graphy" }]' >"$UV_DIR/graphy/uv-receipt.toml"

# --- skills -------------------------------------------------------------------------------------------
for s in stale current rooted bu-tool graphify fresh pipskill configured ignored mystery gone; do
	mkdir -p "$C/skills/$s"
	echo "---" >"$C/skills/$s/SKILL.md"
done
mkdir -p "$C/skills/synced/x" "$C/skills/notaskill"
cat >"$HOME/.agents/.skill-lock.json" <<'EOF'
{"version": 3, "skills": {
  "stale":   {"source": "o/r", "sourceType": "github", "skillPath": "skills/a/stale/SKILL.md", "skillFolderHash": "old"},
  "current": {"source": "o/r", "sourceType": "github", "skillPath": "skills/a/current/SKILL.md", "skillFolderHash": "same"},
  "rooted":  {"source": "o/root", "sourceType": "github", "skillPath": "SKILL.md", "skillFolderHash": "rootold"},
  "gone":    {"source": "o/missing", "sourceType": "github", "skillPath": "skills/gone/SKILL.md", "skillFolderHash": "x"}
}}
EOF
stub "https://api.github.com/repos/o/r/contents/skills/a" '[{"name":"stale","sha":"new"},{"name":"current","sha":"same"}]'
stub "https://api.github.com/repos/o/root/commits/HEAD" '{"commit":{"tree":{"sha":"rootnew"}}}'
stub "https://pypi.org/pypi/bu-tool/json" '{"info":{"version":"1.0.12"}}'
stub "https://pypi.org/pypi/graphy/json" '{"info":{"version":"0.9.10"}}'
stub "https://pypi.org/pypi/fresh/json" '{"info":{"version":"2.0.0"}}'
stub "https://pypi.org/pypi/pipskill/json" '{"info":{"version":"1.1"}}'
cat >"$C/skill-updates.json" <<'EOF'
{"skills": {
  "configured": {"current": "echo tool 0.6.4", "latest": "echo @scope/tool@0.6.7", "update": "tool upgrade"},
  "graphify": {"update": "uv tool upgrade graphy && graphify install"},
  "ignored": {"ignore": true}
}}
EOF

# --- plugins: marketplaces are git clones whose remote moved on after the clone ------------------------
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name Selftest
git config --global user.email selftest@example.com
git config --global init.defaultBranch main
git config --global core.autocrlf false
M="$C/plugins/marketplaces"
publish() { # remote/path content: write a file in a remote marketplace and commit it
	mkdir -p "$(dirname "$TMP/remotes/$1")"
	printf '%s' "$2" >"$TMP/remotes/$1"
	git -C "$TMP/remotes/${1%%/*}" add -A && git -C "$TMP/remotes/${1%%/*}" commit -qm update
}
for m in third urlmkt broken; do git init -q "$TMP/remotes/$m"; done
publish third/.claude-plugin/marketplace.json '{"plugins": [{"name": "old", "version": "1.0.0", "source": "./old"}]}'
publish urlmkt/.claude-plugin/marketplace.json '{"plugins": [
  {"name": "viaurl", "source": {"source": "url", "url": "https://github.com/u/viaurl.git", "ref": "stable"}}]}'
publish broken/.claude-plugin/marketplace.json '{"plugins": []}'
for m in third urlmkt broken; do git clone -q "$TMP/remotes/$m" "$M/$m"; done
mkdir -p "$M/dirmkt"
rm -rf "$TMP/remotes/broken"
# Upstream moves after the clone: the check must read the fetched branch, not the checkout.
publish third/.claude-plugin/marketplace.json '{"plugins": [
  {"name": "old", "version": "1.2.0", "source": "./old"},
  {"name": "uptodate", "version": "2.0.0", "source": "./up"},
  {"name": "viapath", "source": "./"},
  {"name": "nested", "source": "./plugins/nested/"},
  {"name": "off", "version": "9.9.9", "source": "./off"}]}'
publish third/.claude-plugin/plugin.json '{"version": "5.4.0"}'
publish third/plugins/nested/.claude-plugin/plugin.json '{"version": "0.3.0"}'
stub "https://raw.githubusercontent.com/u/viaurl/stable/.claude-plugin/plugin.json" '{"version": "1.72.0"}'

cat >"$C/plugins/installed_plugins.json" <<'EOF'
{"version": 2, "plugins": {
  "old@third":        [{"scope": "user", "version": "1.0.0"}],
  "uptodate@third":   [{"scope": "user", "version": "2.0.0"}],
  "viapath@third":    [{"scope": "user", "version": "5.3.3"}],
  "nested@third":     [{"scope": "user", "version": "0.2.0"}],
  "vanished@third":   [{"scope": "user", "version": "1.0.0"}],
  "viaurl@urlmkt":    [{"scope": "user", "version": "1.71.0"}],
  "off@third":        [{"scope": "user", "version": "0.1.0"}],
  "projectonly@third":[{"scope": "project", "version": "0.0.1"}],
  "official@claude-plugins-official": [{"scope": "user", "version": "0.0.1"}],
  "auto@automkt":     [{"scope": "user", "version": "0.0.1"}],
  "lost@broken":      [{"scope": "user", "version": "1.0.0"}],
  "local@dirmkt":     [{"scope": "user", "version": "1.0.0"}]
}}
EOF
jq -n --arg m "$M" '{
  third: {source: {source: "github", repo: "t/market"}, installLocation: "\($m)/third"},
  urlmkt: {source: {source: "git", url: "https://example.com/u/market.git"}, installLocation: "\($m)/urlmkt"},
  "claude-plugins-official": {source: {source: "github", repo: "anthropics/claude-plugins-official"}, installLocation: "\($m)/official"},
  automkt: {source: {source: "github", repo: "a/market"}, installLocation: "\($m)/automkt"},
  broken: {source: {source: "github", repo: "b/market"}, installLocation: "\($m)/broken"},
  dirmkt: {source: {source: "directory", path: "/somewhere"}, installLocation: "\($m)/dirmkt"}
}' >"$C/plugins/known_marketplaces.json"
cat >"$C/settings.json" <<'EOF'
{"enabledPlugins": {"off@third": false, "old@third": true},
 "extraKnownMarketplaces": {"automkt": {"source": {"source": "github", "repo": "a/market"}, "autoUpdate": true}}}
EOF

# --- the report ---------------------------------------------------------------------------------------
echo "== text report"
out="$(bash "$SU")"
check "lock: a changed folder hash is an update, with the npx command" has "stale (npx skills, o/r): npx skills update -g stale"
check "lock: an unchanged folder hash says nothing" lacks "current"
check "lock: a skill at the repository root compares the root tree" has "rooted (npx skills, o/root)"
check "lock: an unreachable repository is a check failure" has "gone: could not read o/missing/skills/gone on GitHub"
check "uv: a pinned tool is reported as pinned, not as an update" has "bu-tool: uv tool bu-tool pinned at 1.0.8, 1.0.12 available"
check "uv: matched by command name, newer by version order, configured update command" \
	has "graphify (uv tool graphy 0.9.1 -> 0.9.10): uv tool upgrade graphy && graphify install"
check "uv: an up-to-date tool says nothing" lacks "fresh"
check "pip: a package named like the skill" has "pipskill (pip pipskill 1.0 -> 1.1): pip install -U pipskill"
check "config: current and latest commands" has "configured (0.6.4 -> 0.6.7): tool upgrade"
check "config: ignore skips the skill" lacks "ignored"
check "a skill with no source is listed as not checked" has "mystery: no update source"
check "synced skills and folders without SKILL.md are skipped" bash -c '! grep -qE "synced|notaskill" <<<"$1"' _ "$out"
check "plugin: marketplace version newer, read from the fetched branch" has "old@third (1.0.0 -> 1.2.0): claude plugin marketplace update third && claude plugin update old@third"
check "plugin: the marketplace checkout is left as it was" grep -q '"1.0.0"' "$M/third/.claude-plugin/marketplace.json"
check "plugin: up to date says nothing" lacks "uptodate@third"
check "plugin: version from plugin.json at the marketplace root" has "viapath@third (5.3.3 -> 5.4.0)"
check "plugin: version from plugin.json in a subfolder" has "nested@third (0.2.0 -> 0.3.0)"
check "plugin: a plugin the marketplace no longer lists is a check failure" has "vanished@third: could not read the version third publishes"
check "plugin: version from plugin.json at a url source and ref, marketplace not on GitHub" has "viaurl@urlmkt (1.71.0 -> 1.72.0)"
check "plugin: a disabled plugin is skipped" lacks "off@third"
check "plugin: project-scope installs are skipped" lacks "projectonly"
check "plugin: the official marketplace auto-updates by default" lacks "official@"
check "plugin: autoUpdate true in settings is skipped" lacks "auto@automkt"
check "plugin: a marketplace that cannot be fetched is a check failure" has "lost@broken: could not fetch its marketplace broken"
check "plugin: a marketplace with no git clone is not checked" has "local@dirmkt: its marketplace has no git clone here"

# --- the hook -----------------------------------------------------------------------------------------
echo "== hook"
hook="$(bash "$SU" --hook)"
check "hook: prints the report as one systemMessage" bash -c 'jq -e ".systemMessage | test(\"stale\")" <<<"$1" >/dev/null' _ "$hook"
rm -f "$STUB"/*
hook2="$(bash "$SU" --hook)"
check "hook: a second session the same day reuses the report without the network" test "$hook" == "$hook2"
echo "2000-01-01" >"$XDG_CACHE_HOME/skill-updates/date"
rm -rf "$C/skills" "$C/plugins"
hook3="$(bash "$SU" --hook)"
check "hook: a new day checks again, and nothing to say prints nothing" test -z "$hook3"

echo
echo "$passed passed, $failures failed"
((failures == 0))
