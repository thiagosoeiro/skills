#!/usr/bin/env bash
# Opens (or updates) the issue that lists what changed in each compared tool since the commit the README was read
# from (docs/comparison-sources.json). A repository that cannot be checked is named in the issue and fails the run.
# DRY_RUN=1 prints the issue instead of writing it.
set -euo pipefail

sources="${COMPARISON_SOURCES:-$(dirname "$0")/../docs/comparison-sources.json}"
repository="${GITHUB_REPOSITORY:-thiagosoeiro/skills}"
title="Comparison refresh: autopilot README"
read_on="$(jq -er .read_on "$sources")"
failed=0
rows=""

while IFS=$'\t' read -r tool repo commit path; do
	note="" link="https://github.com/$repo/compare/$commit...HEAD"
	if info="$(gh api "repos/$repo" --jq '[.full_name, .archived] | @tsv')"; then
		IFS=$'\t' read -r name archived <<<"$info"
		[[ ${name,,} == "${repo,,}" ]] || note+=" Moved to \`$name\`."
		[[ $archived != true ]] || note+=" **Archived.**"
	else
		info=""
	fi
	if [[ -n $path ]]; then
		# comparing two commits cannot be limited to a folder; the folder's history can
		link="https://github.com/$repo/commits/HEAD/$path"
		query="repos/$repo/commits?path=$path&since=${read_on}T00:00:00Z&per_page=100"
		count="$(gh api "$query" --jq length)" || count=""
	else
		count="$(gh api "repos/$repo/compare/$commit...HEAD" --jq .ahead_by)" || count=""
	fi
	if [[ -z $info || ! $count =~ ^[0-9]+$ ]]; then
		failed=1
		count="?"
		note+=" **Could not be checked:** gone, private, or its history was rewritten."
	fi
	rows+="| $tool | [$count]($link) |$note |"$'\n'
done < <(jq -r '.repositories[] | [.tool, .repo, .commit, .path // ""] | @tsv' "$sources" | tr -d '\r')

[[ -n $rows ]] || { echo "::error::no repository in $sources"; exit 1; }
documents="$(jq -r '.documents[] | "- [\(.tool)](\(.url)): documentation only, read it again in full."' "$sources")"

body="The [comparison](https://github.com/$repository/blob/main/plugins/autopilot/skills/autopilot/README.md#how-it-compares) in the autopilot README was last read on **$read_on**. What changed since then:

| Tool | New commits | Notes |
|---|---|---|
$rows
$documents

**To refresh it:** read what changed, starting with the rows that age fastest (usage limits, PR → CI → merge, crash recovery, agents). In one pull request, correct the tables, the date in the README, and \`read_on\` and the commits in \`docs/comparison-sources.json\`. Then close this issue."

if [[ ${DRY_RUN:-0} == 1 ]]; then
	printf '%s\n\n%s\n' "$title" "$body"
	exit "$failed"
fi

# --app: anyone can open an issue with this title in a public repository
number="$(gh issue list -R "$repository" --app github-actions --state open --limit 100 --json number,title |
	jq -r --arg t "$title" '[.[] | select(.title == $t)][0].number // empty')"
if [[ -n $number ]]; then
	gh issue edit "$number" -R "$repository" --body "$body"
	gh issue comment "$number" -R "$repository" --body "Still open; the list above is up to date again."
else
	gh issue create -R "$repository" --title "$title" --body "$body" --assignee "${repository%%/*}"
fi
exit "$failed"
