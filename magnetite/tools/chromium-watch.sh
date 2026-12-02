#!/usr/bin/env bash
# Starts a build once Chromium tags a newer version of our branch with fixes
# that our newest build lacks: the CEF version Magnetite pins on that
# Chromium version, as its next revision (README, "New Chromium versions").
# The build then waits for a reviewer of the environment "build", as every
# build does.
#
#   magnetite/tools/chromium-watch.sh              # say what it would build, or why nothing
#   magnetite/tools/chromium-watch.sh --dispatch   # and start that build
#
# The Chromium workflow (.github/workflows/chromium.yml) runs it with
# --dispatch every hour. It starts each version once: a build that failed or
# was rejected is the reviewer's to run again. A new CEF version stays a
# build started by hand. Needs curl, jq, git and gh.
set -euo pipefail

case ${1:-} in
  "" | --dispatch) ;;
  -h | --help) sed -n '/^set -euo/q; 2,$p' "$0"; exit 0 ;;
  *) echo "usage: $0 [--dispatch]" >&2; exit 1 ;;
esac

repo="${GITHUB_REPOSITORY:-magnetite-browser/magnetite-cef}"
app_repo="${repo%%/*}/magnetite"
gitiles=https://chromium.googlesource.com/chromium/src

die() { echo "::error::$*" >&2; exit 1; }
# To the log, and to the workflow run's summary page.
say() {
  printf '%s\n' "$*"
  if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then printf '%s\n' "$*" >>"$GITHUB_STEP_SUMMARY"; fi
}
# Whether version $1 is newer than $2.
newer() { [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1) == "$1" ]]; }
# Chromium's commits in the range $1 (a..b), newest first, at most $2. Gitiles
# turns callers away for a minute or so when asked often, and puts a line
# before the JSON against script inclusion.
commits() {
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 15 "$gitiles/+log/$1?format=JSON&n=${2:-1000}" | tail -n +2
}
# 0 when the range $1 is empty, 1 otherwise. Assign it: in a test, a failed
# request would pass for an answer.
any_commit() {
  commits "$1" 1 | jq '.log | length' || die "Gitiles did not answer for $1; the next hourly run tries again"
}

# The CEF version Magnetite pins (its scripts/cef.sh on main): a build of
# another one could not be pinned. 156.0.31+ge603d97+chromium-156.0.8078.126.
pinned="$(gh api -H 'Accept: application/vnd.github.raw' "repos/$app_repo/contents/scripts/cef.sh" |
  sed -n 's/^NAME="cef_binary_\(.*\)"$/\1/p')"
[[ $pinned == *+chromium-*.*.*.* ]] || die "$app_repo's scripts/cef.sh names no CEF build"
cef="${pinned%%+chromium-*}" # 156.0.31+ge603d97

# Our newest release of it, which may not be pinned yet: the newest
# Chromium, then the latest revision.
releases="$(gh api "repos/$repo/releases?per_page=100")"
newest="$(jq -r --arg p "cef_binary_$cef+chromium-" '
  [.[] | select(.draft | not)
    | {tag: .tag_name, chromium: ([.assets[].name | select(startswith($p)) | ltrimstr($p) | split("_")[0]] | first)}
    | select(.chromium // "" | test("^[0-9]+(\\.[0-9]+){3}$"))]
  | sort_by((.chromium | split(".") | map(tonumber)), (.tag | split("-")[1] // "1" | tonumber? // 0))
  | last // empty | "\(.tag) \(.chromium)"' <<<"$releases")"
[[ -n $newest ]] || die "no release of CEF $cef"
tag="${newest% *}"         # 156.0.31-13
released="${newest#* }"    # 156.0.8078.126
branch="${released%.*}"    # 156.0.8078
head="refs/branch-heads/${branch##*.}"

# Chrome also tags side branches cut off an older tag (.113 and .114 off
# .108, refs/branch-heads/8078_108), which lack the fixes since. Only tags on
# the branch's main line are built: each has every fix of the ones before.
off="$(any_commit "$head..$released")"
[[ $off == 0 ]] || die "Release $tag is built on Chromium $released, a tag off the main line of $head, so no newer tag has all it has: start the next build by hand (README, \"Building a release\")."
tags="$(git ls-remote --tags "$gitiles" "refs/tags/$branch.*")" || die "git ls-remote failed; the next hourly run tries again"
[[ -n $tags ]] || die "Chromium has no tag $branch.*"
target=""
while read -r candidate; do
  newer "$candidate" "$released" || break
  off="$(any_commit "$head..$candidate")"
  if [[ $off == 0 ]]; then
    target="$candidate"
    break
  fi
done < <(sed -n 's#.*refs/tags/\([0-9.]*\)$#\1#p' <<<"$tags" | sort -rV)
if [[ -z $target ]]; then
  say "Up to date: release $tag is built on Chromium $released, the newest tag on the main line of $head."
  exit 0
fi

# Its commits, without the two kinds that change nothing in what we ship.
fixes="$(commits "$released..$target" | jq -r --arg g "$gitiles" '.log[]
  | (.message | split("\n")[0]) as $subject
  | select($subject | test("^(Incrementing VERSION to |🌺)") | not)
  | "- [\($subject)](\($g)/+/\(.commit))"')" || die "Gitiles did not answer for $released..$target"
if [[ -z $fixes ]]; then
  say "Nothing to build: Chromium $target adds only version increments and test suppressions to $released (release $tag)."
  exit 0
fi

version="$cef+chromium-$target"
runs="$(gh run list --repo "$repo" --workflow build.yml --limit 100 --json displayTitle,status,url)"
started="$(jq -r --arg t "CEF $version" 'map(select(.displayTitle == $t))[0].url // empty' <<<"$runs")"
if [[ -n $started ]]; then
  say "CEF $version was started once already: $started"
  exit 0
fi
running="$(jq -r 'map(select(.status != "completed"))[0].url // empty' <<<"$runs")"
if [[ -n $running ]]; then
  say "Chromium $target is due; a build is still running or waiting for approval: $running"
  exit 0
fi

# The release's next revision: 156.0.31-14 after 156.0.31-13.
if jq -e --arg p "cef_binary_${version}_" 'any(.[].assets[].name; startswith($p))' <<<"$releases" >/dev/null; then
  say "CEF $version is released already."
  exit 0
fi
revision="$(jq -r --arg c "${cef%%+*}" '[.[].tag_name | select(. == $c or startswith($c + "-"))
  | (split("-")[1] // "1" | tonumber)] | (max // 0) + 1' <<<"$releases")"
[[ $revision != 1 ]] || revision=""

say "## Chromium $target"
say ""
say "Release $tag is built on Chromium $released. [$released..$target]($gitiles/+log/$released..$target) adds:"
say ""
say "$fixes"
say ""
say "Build: CEF $version${revision:+, revision $revision}."
if [[ ${1:-} == --dispatch ]]; then
  # From the branch with our changes for this CEF branch (Chromium's build
  # number): magnetite/8078.
  run="$(gh workflow run build.yml --repo "$repo" --ref "magnetite/$(cut -d. -f3 <<<"$target")" -f cef_version="$version" -f revision="$revision")"
  say "Started; it waits for approval: $run"
fi
