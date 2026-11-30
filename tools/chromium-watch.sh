#!/usr/bin/env bash
# Starts a build once Chromium tags a newer version of the latest release's
# branch with fixes that release lacks: the release's CEF version on that
# Chromium version, as its next revision (README, "New Chromium versions").
# The build then waits for a reviewer of the environment "build", as every
# build does.
#
#   tools/chromium-watch.sh              # say what it would build, or why nothing
#   tools/chromium-watch.sh --dispatch   # and start that build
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
# puts a line before the JSON against script inclusion.
commits() { curl -fsSL --retry 3 "$gitiles/+log/$1?format=JSON&n=${2:-1000}" | tail -n +2; }

# The latest release's CEF version, read off its archives:
# 156.0.31+ge603d97+chromium-156.0.8078.126.
latest_json="$(gh api "repos/$repo/releases/latest")"
tag="$(jq -r .tag_name <<<"$latest_json")"
latest="$(jq -r '[.assets[].name | capture("^cef_binary_(?<v>.+)_[a-z0-9]+_minimal\\.tar\\.bz2$").v] | first // empty' <<<"$latest_json")"
[[ $latest == *+chromium-*.*.*.* ]] || die "release $tag has no CEF archive"
cef="${latest%%+chromium-*}"        # 156.0.31+ge603d97
released="${latest##*+chromium-}"   # 156.0.8078.126
branch="${released%.*}"             # 156.0.8078

# The branch's newest tag that has everything the release has. Chrome also
# tags side branches cut off an older tag (.113 and .114 off .108), which
# lack the fixes since.
target=""
for candidate in $(git ls-remote --tags "$gitiles" "refs/tags/$branch.*" |
  sed -n 's#.*refs/tags/\([0-9.]*\)$#\1#p' | sort -rV); do
  newer "$candidate" "$released" || break
  missing="$(commits "$candidate..$released" 1 | jq '.log | length')" || die "Gitiles did not answer for $candidate"
  if [[ $missing == 0 ]]; then
    target="$candidate"
    break
  fi
done
if [[ -z $target ]]; then
  say "Up to date: release $tag is built on Chromium $released, the newest tag of the $branch branch after it."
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
releases="$(gh api "repos/$repo/releases?per_page=100")"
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
  run="$(gh workflow run build.yml --repo "$repo" --ref main -f cef_version="$version" -f revision="$revision")"
  say "Started; it waits for approval: $run"
fi
