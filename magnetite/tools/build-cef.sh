#!/usr/bin/env bash
# Builds CEF's minimal binary distribution from source, with the H.264, AAC
# and HEVC decoders the official builds leave out, for the machine it runs on:
# macOS on Apple silicon (macosarm64) or Linux on x86_64 (linux64).
#
#   local                   check out or update the tree, build, distrib
#   publish-local           create the release from this machine
#   release-state           is the release made already (a re-run)?
#   publish                 create the release with every platform's archive
#
# With CEF_TARGET, `local` builds for another platform instead, with
# Chromium's cross build:
#
#   macosx64     macOS on Intel, on the Mac, in the same tree (README, "Intel
#                Macs and Linux on arm64")
#   linuxarm64   Linux on arm64, on Linux, in the same tree (same section)
#   windows64    Windows on x86_64, on Linux, in a tree of its own (README,
#                "Windows, built on Linux")
#   windowsarm64 Windows on arm64, on Linux, in the tree of windows64 (same
#                section)
#
# Their stages on other machines:
#
#   check                   on the machine the archive is for: does it load?
#   win-toolchain           on Windows: package Visual Studio and the SDK
#   win-toolchain-unpack    on Linux: take that package into the tree's folder
#
# .github/workflows/build.yml runs `local` on our own runners, one job per
# platform, `check` and the Windows stages around the cross builds, and the
# last two in its publish job. On a machine of your own, `local` and
# `publish-local` do the same without the workflow (README, "Building on a
# machine of our own").
#
# Settings come from the environment: CEF_VERSION (required), CEF_REVISION,
# DEPOT_TOOLS_COMMIT, CEF_WORK for the folder to build in
# (default ~/cef, for both Windows targets ~/cef-windows64) and
# CEF_FRESH=true to delete that folder first.
# Written for bash 3.2, the bash of macOS.
#
# Based on OpenArch's scripts/cef-codecs.sh
# (https://github.com/dpfaffenbauer/OpenArch), Copyright (c) 2026 Dominik
# Pfaffenbauer, MIT licence: magnetite/LICENSES/OpenArch-MIT.txt.
set -euo pipefail

CEF_VERSION="${CEF_VERSION:?CEF_VERSION is required}"
# 156.0.26+g8ea0c73+chromium-156.0.8078.88, as in Magnetite's Cargo.lock.
if [[ ! "$CEF_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+g[0-9a-f]{7,}\+chromium-[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::CEF_VERSION is not a full CEF version (156.0.26+g8ea0c73+chromium-156.0.8078.88): $CEF_VERSION" >&2
  exit 1
fi
SHORT_VERSION="${CEF_VERSION%%+*}"             # 156.0.26
# The Chromium version to build with. It is the one the CEF commit names
# (CHROMIUM_BUILD_COMPATIBILITY.txt) or a later one of the same branch: a
# Chromium security release that CEF has not followed yet.
CHROMIUM_VERSION="${CEF_VERSION##*+chromium-}" # 156.0.8078.88
# CEF names its release branches after Chromium's build number (8078) ...
CEF_BRANCH="$(echo "$CHROMIUM_VERSION" | cut -d. -f3)"
# ... and its versions after the commit ("+gcf671c0+").
commit="${CEF_VERSION#*+g}"
CEF_COMMIT="${commit%%+*}"

# depot_tools: the commit the CEF version's CHROMIUM_BUILD_COMPATIBILITY.txt
# names as depot_tools_checkout (automate-git.py leaves it to us with
# --no-depot-tools-update). For a version that names none, pick one on
# purpose (git ls-remote https://chromium.googlesource.com/chromium/tools/depot_tools.git main).
# The release notes record it.
DEPOT_TOOLS_COMMIT="${DEPOT_TOOLS_COMMIT:-2e69d2953ddf4a4c671c701773991ff68475db00}"
# A commit, not a branch: a name would be another commit on another day.
if [[ ! "$DEPOT_TOOLS_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error::DEPOT_TOOLS_COMMIT is not a full commit hash: $DEPOT_TOOLS_COMMIT" >&2
  exit 1
fi

# Magnetite's changes to CEF, and through CEF to Chromium, are the commits of
# this branch on top of CEF's commit of CEF_VERSION (README, "Magnetite's
# changes"). The build checks out CEF's commit, from which CEF computes its
# version, and applies the difference to this checkout's commit (sync). These
# are CEF's paths in it: everything but our own folders and files.
CEF_PATHS=(. ':(exclude)magnetite' ':(exclude).github' ':(exclude).coderabbit.yaml')

# What differs between the platforms:
#   ARCH         CEF's name for the architecture: automate-git.py's and
#                make_distrib.py's --<arch>-build, out/Release_GN_<arch>
#   PLATFORM     the archive's platform name
#   TARGETS      what ninja builds; make_distrib.py takes the files from them
#   PLATFORM_GN  GN args of CEF's official builds for the platform
#                (docs/automated_build_setup.md in CEF): on Linux, Chromium's
#                Debian sysroot instead of the host's libraries, and no CFI.
#   SYSROOTS     on Linux, the sysroots CEF installs (CEF_INSTALL_SYSROOT):
#                the platform's, and in a cross build the build machine's
#                for its own tools.
#   CROSS_OS     GN's target_os for a build for another operating system
#                (Windows), which needs a tree of its own; empty otherwise.
OS="$(uname -s)"
# On Windows this runs under Git Bash, whose uname names its environment, not
# the system (MINGW64_NT-<version>, and in its build for arm64 another name);
# Git Bash always has cygpath.
if [[ "$OS" != Darwin && "$OS" != Linux ]] && command -v cygpath > /dev/null; then OS=Windows; fi
CEF_TARGET="${CEF_TARGET:-}"
SYSROOTS="" CROSS_OS=""
case "$OS-$(uname -m):$CEF_TARGET" in
  Darwin-arm64:)
    ARCH=arm64 PLATFORM=macosarm64 TARGETS=cefclient PLATFORM_GN=""
    ;;
  # macOS on Intel: the build on Apple silicon, which needs no Rosetta
  # (Chromium's docs/mac_arm64.md); `check` on an Intel Mac.
  Darwin-arm64:macosx64 | Darwin-x86_64:macosx64)
    ARCH=x64 PLATFORM=macosx64 TARGETS=cefclient PLATFORM_GN=""
    ;;
  Linux-x86_64:)
    # Not cefclient: it needs GTK's headers, which CEF leaves out with
    # use_sysroot=true, and the distribution takes nothing from it.
    ARCH=x64 PLATFORM=linux64 TARGETS="libcef chrome_sandbox" SYSROOTS=x64
    PLATFORM_GN="use_sysroot=true is_cfi=false"
    ;;
  # Linux on arm64: the build on x86_64; `check` on arm64. CEF's official
  # builds for it also leave out ThinLTO and PGO.
  Linux-x86_64:linuxarm64 | Linux-aarch64:linuxarm64)
    ARCH=arm64 PLATFORM=linuxarm64 TARGETS="libcef chrome_sandbox" SYSROOTS=x64,arm64
    PLATFORM_GN="use_sysroot=true is_cfi=false use_thin_lto=false chrome_pgo_phase=0"
    ;;
  # Windows: on Linux the build, with Chromium's cross build
  # (docs/win_cross.md), whose tools for the build machine use the Debian
  # sysroot, GN's default. Under Git Bash on Windows only win-toolchain and
  # check (for windowsarm64 on arm64, as whichever architecture Git Bash's
  # own tools report).
  Linux-x86_64:windows64 | Windows-x86_64:windows64)
    # The targets of CEF's official builds (automate-git.py).
    ARCH=x64 PLATFORM=windows64 TARGETS="cefclient bootstrap bootstrapc"
    PLATFORM_GN="target_os=win" CROSS_OS=win
    ;;
  Linux-x86_64:windowsarm64 | Windows-*:windowsarm64)
    # As CEF's official builds for Windows on arm64 are made
    # (docs/automated_build_setup.md in CEF): cefsimple, as cefclient is not
    # built for it, and no ThinLTO or PGO. V8's snapshot and builtins from an
    # mksnapshot for arm64, without V8's control-flow integrity as in
    # libcef.dll: V8 would build it in Linux's host toolchain, which makes
    # x86_64 code (.github/README.md, "Windows, built on Linux").
    ARCH=arm64 PLATFORM=windowsarm64 TARGETS="cefsimple bootstrap bootstrapc"
    PLATFORM_GN="target_os=win use_thin_lto=false chrome_pgo_phase=0"
    PLATFORM_GN+=" v8_snapshot_toolchain=//build/toolchain/linux:clang_x64_v8_arm64 v8_control_flow_integrity=false"
    CROSS_OS=win
    ;;
  *)
    echo "::error::This builds CEF on macOS on Apple silicon or Linux on x86_64 (with CEF_TARGET: for macosx64 on the Mac, linuxarm64, windows64 or windowsarm64 on Linux), not $OS $(uname -m) with CEF_TARGET='$CEF_TARGET'." >&2
    exit 1
    ;;
esac
if [[ "$CROSS_OS" == win ]]; then
  # CEF's tools take the platform from the machine they run on; with our
  # changes for this build (the commits "build(windows): …") they take it
  # from here, and CEF's patcher applies our Chromium patches for it only
  # when it is set.
  export MAGNETITE_TARGET_PLATFORM=windows
  # The Windows SDK that Chromium's build/vs_toolchain.py asks for
  # (SDK_VERSION) and GitHub's Windows image lacks: Microsoft's installer
  # for it, as winget's Microsoft.WindowsSDK.10.0.28000 names it.
  WIN_SDK_VERSION=10.0.28000.0
  WIN_SDK_URL=https://download.microsoft.com/download/e6cfffdc-0d3e-4c6c-96d7-d491da459a07/KIT_BUNDLE_WINDOWSSDK_MEDIACREATION/winsdksetup.exe
  WIN_SDK_SHA256=e8e264aca8bc34abdf592352bf09f986a85cdb96db0efba405ca9e149181fe61
fi

REPO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
# The tree: depot_tools, Chromium with CEF in it, and the build output. It
# stays between builds, so the next one only does what changed. A build for
# another architecture of the same system shares it, with a build output of
# its own (out/Release_GN_<arch>); one for another system needs a checkout of
# its own, which both Windows builds share, named after the first of them.
WORK="${CEF_WORK:-$HOME/cef${CROSS_OS:+-windows64}}"
# Git Bash gets the runner's folders as Windows paths; tar takes "D:" for a
# machine's name.
if [[ "$OS" == Windows && -n "${RUNNER_TEMP:-}" ]]; then
  RUNNER_TEMP="$(cygpath -u "$RUNNER_TEMP")"
fi
# The cross build's Visual Studio and Windows SDK, packaged by win-toolchain:
# <the toolchain Chromium asks for>/<the package's hash>.zip. Next to the
# tree, so CEF_FRESH leaves it.
WIN_TOOLCHAIN="$WORK-toolchain"
SRC="$WORK/chromium/src"
OUT="$SRC/out/Release_GN_$ARCH"
NINJA="$SRC/third_party/ninja/ninja"
# In a workflow job the runner's temp folder, which the next step uploads
# from; otherwise next to the tree (/tmp is emptied on restart). Each
# platform's files go into a folder of their own in it (DIST_DIR/PLATFORM),
# so the publish job can hold all of them.
DIST_DIR="${RUNNER_TEMP:-$WORK}/cef-distrib"
DIST_NAME="cef_binary_${CEF_VERSION}_${PLATFORM}_minimal"
# A release is never replaced: another build of a version is a revision of it.
CEF_REVISION="${CEF_REVISION:-}"
if [[ -n "$CEF_REVISION" && ! "$CEF_REVISION" =~ ^([2-9]|[1-9][0-9]+)$ ]]; then
  echo "::error::The revision must be empty or a number from 2: $CEF_REVISION" >&2
  exit 1
fi
RELEASE_TAG="$SHORT_VERSION${CEF_REVISION:+-$CEF_REVISION}"

# For the stages that build: depot_tools first on PATH, no self-updates.
# Never for the ones that call gh with a token.
use_depot_tools() {
  export PATH="$WORK/depot_tools:$PATH" DEPOT_TOOLS_UPDATE=0
}

# sha256sum on Linux, shasum on macOS; each one's -c reads what the other wrote.
sha256() {
  if command -v sha256sum > /dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi
}

# Fails unless the archive $1 has the SHA-256 that the file next to it
# ($1.sha256) names for it.
verify_archive() {
  local name sum recorded
  name="$(basename "$1")"
  sum="$(cd "$(dirname "$1")" && sha256 "$name" | cut -d' ' -f1)"
  recorded="$(awk -v n="$name" '{ f = $2; sub(/^\*/, "", f) } f == n { print $1 }' "$1.sha256")"
  [[ -n "$sum" && "$recorded" == "$sum" ]] ||
    fail "$name does not have the SHA-256 that $name.sha256 names for it."
  echo "$name: SHA-256 $sum"
}

# Free GB on the disk that holds $1.
free_gb() {
  df -Pk "$1" | awk 'NR == 2 { print int($4 / 1048576) }'
}

host_os() {
  if [[ "$OS" == Darwin ]]; then
    echo "macOS $(sw_vers -productVersion), $(uname -m)"
  else
    # shellcheck disable=SC1091
    (. /etc/os-release && echo "$PRETTY_NAME, Linux $(uname -r), $(uname -m)")
  fi
}

output() {
  echo "$1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then echo "$1" >> "$GITHUB_OUTPUT"; fi
}

fail() {
  echo "::error::$*" >&2
  exit 1
}

disk() {
  df -h "$WORK" | awk 'NR == 2 { print $4 " free of " $2 }'
}

# The GN args on top of what CEF sets itself (tools/gn_args.py).
#   proprietary_codecs, ffmpeg_branding  H.264, AAC and HEVC; the point of it.
#                                        With them Chromium also builds the
#                                        OpenH264 encoder (media_use_openh264,
#                                        rtc_use_h264), which WebRTC needs to
#                                        send H.264 at all: without it, it
#                                        does not offer the hardware encoder
#                                        either (seen: a screen shared in a
#                                        Microsoft Teams call did not arrive).
#   symbol_level=0                       no debug symbols: a smaller tree.
#   treat_warnings_as_errors=false       a newer macOS SDK than Chromium was
#                                        tested with must not stop the build.
# And the platform's own, PLATFORM_GN.
gn_defines() {
  echo "is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome" \
    "symbol_level=0 treat_warnings_as_errors=false $PLATFORM_GN"
}

# The GN args the release must have, as `gn args --short` prints them.
EXPECTED_ARGS='proprietary_codecs = true
ffmpeg_branding = "Chrome"
media_use_openh264 = true
rtc_use_h264 = true'

# Brings the tree in WORK to CEF_VERSION with our changes applied. The first time that is a full checkout of Chromium with its git
# history, which an update needs. After that it is an update in place: git
# rewrites only the files that differ between the versions, and ninja builds
# only what depends on them. configure comes after it, for each platform that
# builds in the tree.
sync() {
  echo "CEF $CEF_VERSION: branch $CEF_BRANCH, commit $CEF_COMMIT"
  mkdir -p "$WORK"
  # From here to the end the tree is in no state to build from, and no
  # build output in it is configured for what it will be.
  rm -f "$WORK/patches-applied" "$SRC"/out/*/magnetite-configured
  # A CEF version this branch is not for is better found before the update
  # moves the tree to it. (A first checkout has no CEF to ask yet.)
  if [[ -d "$SRC/cef" ]]; then
    fetch_our_commit
    git -C "$SRC/cef" merge-base --is-ancestor "$CEF_COMMIT" refs/magnetite/ours 2> /dev/null ||
      fail "This branch is not based on CEF's commit $CEF_COMMIT, the one of CEF $SHORT_VERSION. Build the CEF version the branch is based on, from the branch for it."
  fi
  # The commit's own checkout tool, not the branch's newest.
  curl -fsSL -o "$WORK/automate-git.orig.py" \
    "https://raw.githubusercontent.com/chromiumembedded/cef/$CEF_COMMIT/tools/automate/automate-git.py"
  # In an update in place the tool applies CEF's runhooks patch for the hooks
  # and then once more with all the others, which stops it as "already
  # applied" (issue #6). Take the patch back in between.
  local hooks='  run("gclient runhooks", chromium_dir)'
  [[ "$(grep -cxF -- "$hooks" "$WORK/automate-git.orig.py")" == 1 ]] ||
    fail "automate-git.py has changed: no single line '$hooks' to fix it at (issue #6)"
  # The .gclient of a build for another system also names that system, so
  # gclient fetches what a build for Windows needs (Chromium's
  # docs/win_cross.md). The tool writes the file once, with the first
  # checkout.
  local gclient='      "}]"'
  [[ -z "$CROSS_OS" || "$(grep -cxF -- "$gclient" "$WORK/automate-git.orig.py")" == 1 ]] ||
    fail "automate-git.py has changed: no single line '$gclient' to end .gclient at"
  # The tool puts CEF's patches onto Chromium from src/cef, which has CEF's
  # files then: ours come in after the update (apply_our_changes). Where a
  # commit of ours fits one of CEF's patches to a newer Chromium, the tool
  # takes our version of it instead: it copies our patch files over CEF's
  # before each run of the patcher that applies them. Not before the one
  # that takes them out ahead of the CEF checkout, where src/cef may still
  # be another CEF version. That one goes by CEF's files, so our version of
  # a patch must touch the same files as CEF's; and runhooks.patch, which
  # the tool applies on its own, stays CEF's.
  local updater="def run_patch_updater(args='', output_file=None):"
  [[ "$(grep -cxF -- "$updater" "$WORK/automate-git.orig.py")" == 1 ]] ||
    fail "automate-git.py has changed: no single line '$updater' to take our patch files in at"
  GCLIENT_END="      \"}]\\ntarget_os = ['$CROSS_OS']\"" OUR_PATCHES="$(cat <<'EOF'
def magnetite_patch_files():
  """ Our version of each of CEF's patch files (Magnetite's build-cef.sh). """
  import filecmp
  ours = os.environ['MAGNETITE_PATCHES']
  patches = os.path.join(cef_src_dir, 'patch', 'patches')
  for name in sorted(os.listdir(patches)):
    source = os.path.join(ours, name)
    target = os.path.join(patches, name)
    if os.path.isfile(source) and not filecmp.cmp(source, target, shallow=False):
      msg('Taking our version of %s' % name)
      shutil.copyfile(source, target)

EOF
)" OUR_PATCHES_CALL="$(cat <<'EOF'
  if args in ('', '--reapply --restore'):
    magnetite_patch_files()
EOF
)" awk -v hooks="$hooks" -v updater="$updater" \
    -v gclient="$gclient" -v cross="$CROSS_OS" '
    cross != "" && $0 == gclient { print ENVIRON["GCLIENT_END"]; next }
    $0 == updater {
      print ENVIRON["OUR_PATCHES"]
      print ""
      print
      print ENVIRON["OUR_PATCHES_CALL"]
      next
    }
    { print }
    $0 == hooks {
      print "  if cef_dir == cef_src_dir:"
      print "    run_patch_updater(\"--revert --patch runhooks\")"
    }' "$WORK/automate-git.orig.py" > "$WORK/automate-git.py"
  # depot_tools, set up as update_depot_tools would (its packages and
  # Python), without moving it (its scripts do not run under `set -u`).
  get_depot_tools
  (
    set +u
    cd "$WORK/depot_tools"
    # shellcheck disable=SC1091
    source ./cipd_bin_setup.sh
    cipd_bin_setup > /dev/null
    # shellcheck disable=SC1091
    source ./bootstrap_python3
    bootstrap_python3
  )
  use_depot_tools
  if [[ -n "$CROSS_OS" ]]; then
    # Chromium's hooks unpack the toolchain; the tree may still be another
    # version's, or not there.
    fetch_vs_toolchain
    use_win_toolchain "$WORK/vs_toolchain.py"
  fi

  # Our own changes to Chromium come out first: the magnetite_* patches that
  # our changes add to CEF's list. CEF's tool takes out the patches of CEF's
  # list as git has it, which the reset below brings back, so ours would stay
  # in Chromium through the update. A file that CEF patches as well is then
  # restored and the others are not, and putting the patch back fails as
  # neither applied nor missing. Only our own hunks are taken back, file by
  # file: a file may carry CEF's changes too, and after a build that stopped
  # a patch may be there in part. A hunk that is there and does not come out
  # stops the build.
  if [[ -d "$SRC/cef" ]]; then
    local ours file
    for ours in "$SRC"/cef/patch/patches/magnetite_*.patch; do
      [[ -f "$ours" ]] || continue
      echo "Taking $(basename "$ours") out of Chromium"
      sed -n 's|^+++ ||p' "$ours" | while IFS= read -r file; do
        # Not there is fine; there but not coming out (a full disk, a file
        # that cannot be written) is not: nothing later would find it.
        if git -C "$SRC" apply -p0 -R --ignore-whitespace --check --include="$file" "$ours" 2> /dev/null; then
          git -C "$SRC" apply -p0 -R --ignore-whitespace --include="$file" "$ours" ||
            fail "$(basename "$ours") does not come out of $file: see git's message above (disk space, the file's permissions), then run the build again; if that does not help, run it with \"fresh\"."
        else
          echo "  $file: not in it, left as it is"
        fi
      done
    done
  fi

  # The update below wants CEF's files as git has them: take the last
  # build's changes out again.
  if [[ -d "$SRC/cef" ]]; then
    git -C "$SRC/cef" reset --quiet --hard
    git -C "$SRC/cef" clean --quiet -fd
  fi

  # CEF's checkout tool: CEF at the commit, Chromium at CHROMIUM_VERSION,
  # Chromium's hooks (clang, rust ...) and the PGO profiles official builds
  # optimise with. For a Chromium version other than the one CEF names, the
  # tool puts CEF's patches onto it and stops when one does not apply; CEF,
  # or a commit of ours that fits the patch (taken in, above), then has to
  # follow first. With --fast-update it
  # moves an existing tree to the version: it takes CEF's patches out of
  # Chromium, checks out, puts them back, and restores every patched file
  # that came out the same, so ninja does not build it again. It keeps the
  # build output while CEF's branch (Chromium's build number) is the same and
  # drops it for a new one. It would also build; that is done by build.
  # --force-update makes every run such an update, also one for the version
  # the tree is at already: every patch of CEF's is taken out by its files and
  # put back with `patch`, which fits a patch to a newer Chromium, or the run
  # stops. Below, the patch files are saved from the tree.
  MAGNETITE_PATCHES="$REPO_DIR/patch/patches" \
    python3 "$WORK/automate-git.py" --download-dir="$WORK" \
    --depot-tools-dir="$WORK/depot_tools" --branch="$CEF_BRANCH" \
    --checkout="$CEF_COMMIT" --chromium-checkout="refs/tags/$CHROMIUM_VERSION" \
    --with-pgo-profiles --fast-update --force-update \
    --no-depot-tools-update "--$ARCH-build" --no-debug-build --no-build --no-distrib
  # The first checkout clones CEF there and copies it to src/cef; build
  # output of other branches is parked there.
  rm -rf "$WORK/cef" "$WORK"/out_*
  [[ -z "$CROSS_OS" ]] || grep -q target_os "$WORK/chromium/.gclient" ||
    fail "$WORK/chromium/.gclient names no target_os: the tree was not checked out for a build for $CROSS_OS. Build with CEF_FRESH=true."

  # CEF's patcher, run by configure, takes a patch only as it is (git), and
  # the tool saves a patch it fitted to a newer Chromium only when a file came
  # out other than before. On a tree already at the version, the reset above
  # had brought CEF's original back, which the patcher found neither applied
  # nor missing (webkit_move_pip on 156.0.8078.142). Each patch is saved from
  # the tree now, which holds all of CEF's patches after the update (in our
  # version where we fitted one), and only CEF's: ours come out before and go
  # into CEF after this.
  (cd "$SRC/cef" && python3 tools/patch_updater.py --resave) ||
    fail "CEF's patches could not be saved from the tree: see the patch updater's message above."

  # The version is computed from git, as make_distrib.py will do; it names
  # the archive, so a mismatch is better found now than after the build.
  local actual
  actual="$(python3 "$SRC/cef/tools/cef_version.py" current)"
  [[ "$actual" == "$CEF_VERSION" ]] || fail "The checkout is CEF $actual, not $CEF_VERSION."
  # The Chromium version CEF made the commit for, for the release notes.
  sed -n "s|.*'chromium_checkout': 'refs/tags/\(.*\)'.*|\1|p" \
    "$SRC/cef/CHROMIUM_BUILD_COMPATIBILITY.txt" > "$WORK/cef-chromium-version"
  [[ -s "$WORK/cef-chromium-version" ]] || fail "No chromium_checkout in CEF's CHROMIUM_BUILD_COMPATIBILITY.txt."

  # Magnetite's own changes to CEF, before CEF's files are translated and
  # configured. They change no commit, so the version stays the one checked
  # above.
  apply_our_changes

  changes_id > "$WORK/patches-applied"
}

# Names our changes to CEF: CEF's files as this checkout's commit has them.
# The tree records it (patches-applied), so a commit that changes only the
# build or the texts leaves the tree as it is.
changes_id() {
  local empty
  empty="$(git -C "$REPO_DIR" hash-object -t tree /dev/null)"
  git -C "$REPO_DIR" diff-tree -r --no-renames "$empty" HEAD -- "${CEF_PATHS[@]}" | git hash-object --stdin
}

# Brings this checkout's commit into the CEF checkout in SRC/cef, as
# refs/magnetite/ours. A workflow's checkout has that commit alone, without
# the history the base is read from, so there it comes from GitHub.
fetch_our_commit() {
  local ours from="$REPO_DIR" what=HEAD
  ours="$(git -C "$REPO_DIR" rev-parse HEAD)"
  if [[ "$(git -C "$REPO_DIR" rev-parse --is-shallow-repository)" == true ]]; then
    from="${GITHUB_SERVER_URL:?}/${GITHUB_REPOSITORY:?}.git" what="$ours"
  fi
  git -C "$SRC/cef" fetch --quiet --no-tags "$from" "+$what:refs/magnetite/ours" ||
    fail "Cannot fetch our commit $ours from $from: see git's message above."
  [[ "$(git -C "$SRC/cef" rev-parse refs/magnetite/ours)" == "$ours" ]] ||
    fail "Fetched another commit than $ours from $from."
}

# Applies Magnetite's changes to the CEF checkout in SRC/cef: the difference
# between CEF's commit (HEAD there) and this checkout's commit in CEF's
# paths, applied to the files, so HEAD and with it CEF's version stay CEF's.
# The difference holds our changes only, as long as our commit is based on
# HEAD and on no newer commit of CEF's branch; anything else stops the build.
apply_our_changes() {
  fetch_our_commit
  local ours base
  ours="$(git -C "$SRC/cef" rev-parse refs/magnetite/ours)"
  echo "Applying our changes to CEF: $ours"
  base="$(git -C "$SRC/cef" merge-base refs/magnetite/ours "origin/$CEF_BRANCH")" ||
    fail "No common commit of $ours and CEF's branch (origin/$CEF_BRANCH in $SRC/cef)."
  [[ "$base" == "$(git -C "$SRC/cef" rev-parse HEAD)" ]] ||
    fail "Our commit $ours is based on CEF's commit $base, not on the commit of CEF $SHORT_VERSION ($CEF_COMMIT). Build the CEF version it is based on, from the branch for it."
  # Our versions of CEF's own patch files went in with the update and were
  # saved from the tree since (sync); our own patch files go in now.
  local diff=(git -C "$SRC/cef" -c diff.noprefix=false diff --no-color --no-ext-diff --no-renames --binary HEAD refs/magnetite/ours)
  {
    "${diff[@]}" -- "${CEF_PATHS[@]}" ':(exclude)patch/patches' &&
      "${diff[@]}" --diff-filter=A -- patch/patches
  } | git -C "$SRC/cef" apply --whitespace=nowarn ||
    fail "Our changes ($ours) do not apply to CEF $CEF_VERSION as the update left it: see git's message above."
}

# What automate-git.py does before it builds, for this platform's build
# output only (out/Release_GN_<arch>): translate CEF's API files, apply CEF's
# patches to Chromium (those already there are skipped), write args.gn and
# run gn gen. On Linux it also installs SYSROOTS; without the platform's,
# gn_args.py has no configuration to generate. CEF_ENABLE_* let it generate
# one for either architecture on either Mac. Each platform that builds in the
# tree does this once after sync.
configure() {
  use_depot_tools
  if [[ -n "$CROSS_OS" ]]; then
    # GN reads the SDK, and the hooks that mount it ran only if the Chromium
    # version changed.
    use_win_toolchain "$SRC/build/vs_toolchain.py"
    mount_win_toolchain
  fi
  # CEF's patches go into Chromium here (those already there are skipped).
  # If one does not, the tree is not this version with these patches: the
  # next run updates it again, where it would otherwise take the tree as
  # current and stop here once more.
  if ! (cd "$SRC/cef" && GN_DEFINES="$(gn_defines)" GN_OUT_CONFIGS="Release_GN_$ARCH" \
    CEF_ENABLE_ARM64=1 CEF_ENABLE_AMD64=1 CEF_INSTALL_SYSROOT="$SYSROOTS" \
    python3 tools/gclient_hook.py); then
    rm -f "$WORK/patches-applied"
    fail "CEF's patches did not all go into Chromium: see the patcher's message above. The next run updates the tree again."
  fi
  cat "$OUT/args.gn"
  gn_defines > "$OUT/magnetite-configured"
  echo "Disk: $(disk)"
}

# depot_tools in WORK at DEPOT_TOOLS_COMMIT.
get_depot_tools() {
  if [[ ! -d "$WORK/depot_tools" ]]; then
    git clone --quiet https://chromium.googlesource.com/chromium/tools/depot_tools.git "$WORK/depot_tools"
  else
    git -C "$WORK/depot_tools" fetch --quiet origin
  fi
  git -C "$WORK/depot_tools" checkout --quiet "$DEPOT_TOOLS_COMMIT"
}

# Downloads the Chromium version's build/vs_toolchain.py to WORK: it names
# the Visual Studio and Windows SDK Chromium wants, before there is a tree.
fetch_vs_toolchain() {
  mkdir -p "$WORK"
  curl -fsSL "https://chromium.googlesource.com/chromium/src/+/refs/tags/$CHROMIUM_VERSION/build/vs_toolchain.py?format=TEXT" |
    base64 -d > "$WORK/vs_toolchain.py"
}

# Prints what a vs_toolchain.py ($2) sets $1 to: TOOLCHAIN_HASH = '3bfcb536c8'.
vs_toolchain_value() {
  sed -n "s/^$1 = '\(.*\)'$/\1/p" "$2"
}

# Points Chromium's hooks and GN at our package of Visual Studio and the
# Windows SDK instead of Google's own, which only Google can download
# (docs/win_cross.md, "If you're not at Google"). $1 is the vs_toolchain.py
# that names the toolchain Chromium wants.
use_win_toolchain() {
  local wanted zips
  wanted="$(vs_toolchain_value TOOLCHAIN_HASH "$1")"
  [[ -n "$wanted" ]] || fail "$1 names no TOOLCHAIN_HASH."
  zips=("$WIN_TOOLCHAIN/$wanted"/*.zip)
  [[ -f "${zips[0]}" ]] ||
    fail "No package of Visual Studio for Chromium's toolchain $wanted in $WIN_TOOLCHAIN. Run the workflow with \"toolchain\" ticked."
  export DEPOT_TOOLS_WIN_TOOLCHAIN=1 DEPOT_TOOLS_WIN_TOOLCHAIN_BASE_URL="$WIN_TOOLCHAIN/$wanted"
  export "GYP_MSVS_HASH_$wanted=$(basename "${zips[0]}" .zip)"
}

# The toolchain is in a folder that ignores case (ciopfs, a FUSE mount), as
# the SDK's headers need. The mount does not outlive the job that made it:
# the runner stops ciopfs with the job's other processes, and a restart
# unmounts it. This mounts it again, taking a dead mount away first, and
# unpacks nothing that is there. Needs use_win_toolchain before it.
mount_win_toolchain() {
  (cd "$SRC" && python3 build/vs_toolchain.py update --force)
}

# Fails unless GN resolved the codec args as EXPECTED_ARGS says.
check_args() {
  local actual
  actual="$(cd "$SRC" && for arg in proprietary_codecs ffmpeg_branding media_use_openh264 rtc_use_h264; do
    gn args "$OUT" --short --list="$arg"
  done)"
  echo "$actual"
  [[ "$actual" == "$EXPECTED_ARGS" ]] ||
    fail "GN resolved the codec args differently (above); expected: $(echo "$EXPECTED_ARGS" | tr '\n' ';')"
  [[ "$(cd "$SRC" && gn args "$OUT" --short --list=target_cpu)" == "target_cpu = \"$ARCH\"" ]] ||
    fail "GN did not configure a build for $ARCH."
  [[ -z "$CROSS_OS" || "$(cd "$SRC" && gn args "$OUT" --short --list=target_os)" == "target_os = \"$CROSS_OS\"" ]] ||
    fail "GN did not configure a build for $CROSS_OS."
}

# Builds TARGETS, which make_distrib.py takes the files from. Ninja
# builds only what is out of date, so after an interruption it carries on
# where it stopped.
build() {
  use_depot_tools
  # Scripts the build starts as `env python3` (the linker driver) get
  # Chromium's own Python. /usr/bin/python3 asks xcodebuild for one, and
  # Xcode 27 rejects the SDK link that rustc passes it in SDKROOT.
  export PATH="$SRC/third_party/cpython3/host/bin:$PATH"
  if [[ -n "$CROSS_OS" ]]; then
    use_win_toolchain "$SRC/build/vs_toolchain.py"
    mount_win_toolchain
  fi
  # Before every build, also of an output configured earlier: its args.gn
  # is a file on the machine.
  check_args
  # A failed build names the files that do not compile, up to 100 of them,
  # not the first one only: on a new Chromium version several may need a
  # fix, and a run can take hours. It takes up to a full build to fail.
  # shellcheck disable=SC2086 # TARGETS is a list
  NINJA_STATUS="[%p %f/%t %e] " "$NINJA" -C "$OUT" -j "$(getconf _NPROCESSORS_ONLN)" -k 100 $TARGETS ||
    fail "ninja failed with exit code $?: each file that did not compile is in the log above as 'FAILED:'."
  echo "Disk: $(disk)"
}

# Makes the minimal distribution, the kind Magnetite's build otherwise
# downloads from CEF's CDN, and puts it with its SHA-256 and the build's
# args.gn into DIST_DIR/PLATFORM.
distrib() {
  use_depot_tools
  local out="$WORK/distrib" dist="$DIST_DIR/$PLATFORM"
  rm -rf "$out" "$dist"
  mkdir -p "$out" "$dist"
  # The folder only: the archive is made below, once the patch list is in.
  (cd "$SRC/cef/tools" && python3 make_distrib.py --output-dir="$out" --ninja-build \
    "--$ARCH-build" --minimal --no-symbols --no-docs --no-archive)
  [[ -d "$out/$DIST_NAME/Release" ]] || fail "Expected $DIST_NAME/Release, got: $(ls "$out")"
  # Which of our changes this build has, one a line as `<name>.patch`, next
  # to the library: Magnetite reads from it what its CEF can do (Wayland).
  # Each change it can ask about has its file magnetite/patches/<name>.md.
  local change
  for change in "$REPO_DIR"/magnetite/patches/*.md; do
    [[ -f "$change" ]] || fail "No file in $REPO_DIR/magnetite/patches."
    change="$(basename "$change" .md)"
    echo "$change.patch"
  done > "$out/$DIST_NAME/Release/magnetite-patches.txt"
  # COPYFILE_DISABLE: no ._ files from macOS' tar.
  COPYFILE_DISABLE=1 tar -C "$out" -cjf "$out/$DIST_NAME.tar.bz2" "$DIST_NAME"
  mv "$out/$DIST_NAME.tar.bz2" "$dist/"
  (cd "$dist" && sha256 "$DIST_NAME.tar.bz2" > "$DIST_NAME.tar.bz2.sha256")
  cp "$OUT/args.gn" "$dist/args.gn"
  # What else went into it, for the release notes.
  {
    echo "depot_tools $(git -C "$WORK/depot_tools" rev-parse HEAD)"
    if [[ "$(cat "$WORK/cef-chromium-version")" != "$CHROMIUM_VERSION" ]]; then
      echo "Chromium $CHROMIUM_VERSION; CEF $SHORT_VERSION was made for $(cat "$WORK/cef-chromium-version")"
    fi
    if [[ "$OS" == Darwin ]]; then
      tr '\n' ' ' < "$WORK/xcode-version"
      echo
    fi
    if [[ -n "$CROSS_OS" ]]; then
      echo "built on Linux with Visual Studio and Windows SDK package $(basename "$WIN_TOOLCHAIN"/*/*.zip .zip)"
    fi
    if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
      echo "runner: our own, $(host_os)"
    else
      echo "machine: our own, $(host_os)"
    fi
  } > "$dist/build-info.txt"
  # The changes of ours the tree had, for publish-local.
  cp "$WORK/patches-applied" "$dist/changes"
  cat "$dist/build-info.txt" "$dist/$DIST_NAME.tar.bz2.sha256"
  ls -lh "$dist"
}

# Sets ARCHIVES to this CEF version's archives in DIST_DIR, one per platform
# folder. A folder with another version's archive (a platform built earlier
# and not again) is left out.
find_archives() {
  local dir archive
  ARCHIVES=()
  for dir in "$DIST_DIR"/*/; do
    archive="${dir}cef_binary_${CEF_VERSION}_$(basename "$dir")_minimal.tar.bz2"
    if [[ -f "$archive" ]]; then ARCHIVES+=("$archive"); else echo "No archive of CEF $CEF_VERSION in $dir" >&2; fi
  done
  [[ ${#ARCHIVES[@]} -gt 0 ]] || fail "No distribution of CEF $CEF_VERSION in $DIST_DIR."
}

# Sets the step output "state": "new" when RELEASE_TAG has no release yet,
# "published" when it holds these very files (a re-run after the release
# was made). A release with other files is an error: releases are never
# replaced, since Magnetite pins the archives' hashes.
release_state() {
  local assets archive name tag
  find_archives
  if ! assets="$(gh api "repos/$GITHUB_REPOSITORY/releases/tags/$RELEASE_TAG" \
    --jq '.assets[] | .name + " " + .digest' 2>&1)"; then
    # Only "not found" says there is none; a request that failed says
    # nothing.
    [[ "$assets" == *"HTTP 404"* ]] ||
      fail "GitHub did not say whether release $RELEASE_TAG exists: $assets. Check gh's access (gh auth status), then run this again."
    # No release; a tag of that name would be taken as it is, wherever it
    # points.
    if tag="$(gh api "repos/$GITHUB_REPOSITORY/git/ref/tags/$RELEASE_TAG" 2>&1)"; then
      fail "Tag $RELEASE_TAG exists without a release. Build it again as a new revision."
    fi
    [[ "$tag" == *"HTTP 404"* ]] ||
      fail "GitHub did not say whether tag $RELEASE_TAG exists: $tag. Check gh's access (gh auth status), then run this again."
    output state=new
    return
  fi
  for archive in "${ARCHIVES[@]}"; do
    name="$(basename "$archive")"
    grep -qxF "$name sha256:$(cut -d' ' -f1 "$archive.sha256")" <<< "$assets" ||
      fail "Release $RELEASE_TAG exists without this $name. Build it again as a new revision."
  done
  output state=published
}

# Is the tree in WORK this version with these changes of ours and this
# depot_tools? Then there is nothing to check out.
tree_is_current() {
  [[ "$(cat "$WORK/patches-applied" 2> /dev/null)" == "$(changes_id)" ]] || return 1
  # sync sets depot_tools up at its commit.
  [[ "$(git -C "$WORK/depot_tools" rev-parse HEAD 2> /dev/null)" == "$DEPOT_TOOLS_COMMIT" ]] || return 1
  [[ "$(use_depot_tools && python3 "$SRC/cef/tools/cef_version.py" current)" == "$CEF_VERSION" ]]
}

# Is this platform's build output configured for the tree as it is, with
# these GN args? sync takes the mark away from every platform's output.
is_configured() {
  [[ -f "$OUT/args.gn" && "$(cat "$OUT/magnetite-configured" 2> /dev/null)" == "$(gn_defines)" ]]
}

# The whole build: checks out or updates the tree unless it is this version
# already, configures this platform's build output, builds and makes the
# distribution. Run again after an interruption, it carries on where it
# stopped.
local_build() {
  case "$OS-$(uname -m)" in
    Darwin-arm64 | Linux-x86_64) ;;
    *) fail "The builds run on macOS on Apple silicon or Linux on x86_64; here this script only does check and win-toolchain." ;;
  esac
  if [[ -n "$CROSS_OS" ]]; then
    # Chromium mounts the Windows SDK with ciopfs, which it brings along. It
    # is linked against FUSE 2's library; fusermount alone can be FUSE 3's.
    # Checked here, as the mount comes only after the hours of checkout.
    command -v fusermount > /dev/null || fail "fusermount is missing (the package fuse or fuse3)."
    [[ "$(PATH="$PATH:/usr/sbin:/sbin" ldconfig -p)" == *libfuse.so.2* ]] ||
      fail "libfuse.so.2 is missing (FUSE 2's library: the package libfuse2t64 or libfuse2 on Debian and Ubuntu, fuse-libs on Fedora, fuse2 on Arch)."
  fi
  if [[ "$OS" == Darwin ]]; then
    # ANGLE compiles its Metal shaders with it; from Xcode 26 on it is a
    # download of its own, and the build fails hours in without it. Run, not
    # looked up: Xcode has a `metal` without it too, which only says so. And
    # xcrun's cache, which outlives installing the toolchain, emptied first,
    # so neither this nor the build runs that `metal` from it. Whatever
    # stops that (a licence not accepted yet) stops `metal` too, which says
    # why below.
    local metal
    xcrun --kill-cache > /dev/null 2>&1 || true
    metal="$(xcrun metal --version 2>&1)" ||
      fail "Xcode's metal does not run: ${metal//$'\n'/ }. If the Metal toolchain is missing: xcodebuild -downloadComponent MetalToolchain"
  else
    # Chromium's pkg-config wrapper runs the host's on the sysroot.
    command -v pkg-config > /dev/null || fail "pkg-config is missing (the package pkgconf or pkg-config)."
  fi
  if [[ "${CEF_FRESH:-}" == true ]]; then
    # The build for Windows leaves its SDK mounted in the tree (ciopfs, in
    # the depot_tools Chromium brings along), which rm cannot delete.
    # Looked for in its parent's listing: a mount whose ciopfs died cannot be
    # looked at itself, but is listed. (Read whole first: grep -q stopping
    # early would fail the pipe.)
    local sdk="$SRC/third_party/depot_tools/win_toolchain/vs_files" mounted=0 listing=""
    if [[ -n "$CROSS_OS" && -d "$(dirname "$sdk")" ]]; then
      listing="$(ls -A "$(dirname "$sdk")")" ||
        fail "Cannot list $(dirname "$sdk") to look for the Windows SDK's mount. Make it readable or unmount the SDK (fusermount -u $sdk), then build with CEF_FRESH=true again."
    fi
    if grep -qxF vs_files <<< "$listing"; then
      # 0 mounted, 32 not; anything else (no mountpoint, a dead mount) is
      # no answer, and rm would delete the SDK through the mount.
      mountpoint -q "$sdk" || mounted=$?
      case "$mounted" in
        0)
          fusermount -u "$sdk" ||
            fail "Cannot unmount the Windows SDK at $sdk. Stop what uses it (fuser -m $sdk) or restart the machine, then build with CEF_FRESH=true again."
          ;;
        32) ;;
        *) fail "Cannot tell whether the Windows SDK is mounted at $sdk (mountpoint, of util-linux, exited with $mounted). Unmount it (fusermount -u $sdk) or restart the machine, then build with CEF_FRESH=true again." ;;
      esac
    fi
    echo "Deleting $WORK"
    rm -rf "${WORK:?}"
  fi
  mkdir -p "$WORK"
  local free
  if [[ ! -e "$WORK/chromium" && ! -e "$WORK/depot_tools" ]]; then
    free="$(free_gb "$WORK")"
    ((free >= 200)) || fail "Only $free GB free at $WORK; the tree needs about 200."
  elif [[ ! -d "$SRC/cef" ]]; then
    fail "$WORK holds a checkout that never finished. Build with CEF_FRESH=true (the workflow's \"fresh\") to start over."
  elif [[ "$(git -C "$SRC" rev-parse --is-shallow-repository)" == true ]]; then
    fail "The tree in $WORK has no git history (an older version of this script made it) and cannot be updated. Build with CEF_FRESH=true (the workflow's \"fresh\")."
  fi
  if [[ "$OS" == Darwin ]]; then
    # The compile commands name the SDK's path, not its version: ninja would
    # not notice another Xcode and mix two SDKs in one build.
    if [[ -f "$WORK/xcode-version" && "$(xcodebuild -version)" != "$(cat "$WORK/xcode-version")" ]]; then
      echo "Xcode changed since the last build: building everything again."
      rm -rf "$SRC/out"
    fi
    xcodebuild -version > "$WORK/xcode-version"
  fi

  # The build takes CEF's files from this checkout's commit, and the tree's
  # mark names that commit's: a change that is not committed would be left
  # out without a word.
  git -C "$REPO_DIR" diff --quiet HEAD -- "${CEF_PATHS[@]}" ||
    fail "CEF's files in $REPO_DIR have changes that are not committed; the build takes the commit. Commit them first."
  if tree_is_current; then
    echo "The tree in $WORK is CEF $CEF_VERSION already"
  else
    sync
  fi
  if is_configured; then
    echo "$OUT is configured already"
  else
    configure
  fi
  build
  distrib
  echo "Made $DIST_DIR/$PLATFORM/$DIST_NAME.tar.bz2."
  # The workflow names the uploaded files after it.
  output "platform=$PLATFORM"
}

# On Windows with Visual Studio 2026 (GitHub's runner): packages it and the
# Windows SDK Chromium asks for, as Chromium's docs/win_cross.md says, and
# encrypts the package with WIN_TOOLCHAIN_KEY into
# RUNNER_TEMP/win-toolchain/<the toolchain Chromium asks for>/. Encrypted,
# because the workflow hands it to the Linux job as an artifact, which anyone
# can download, and Microsoft's files are not ours to give away.
win_toolchain() {
  [[ "$OS" == Windows ]] || fail "win-toolchain runs on Windows, under Git Bash."
  : "${WIN_TOOLCHAIN_KEY:?WIN_TOOLCHAIN_KEY is required}"
  local vs="$WORK/vs_toolchain.py" kits="/c/Program Files (x86)/Windows Kits/10" sdk wanted zips out
  local vs_path dir extra aside="$WORK/msvc-aside" status=0
  fetch_vs_toolchain
  wanted="$(vs_toolchain_value TOOLCHAIN_HASH "$vs")"
  sdk="$(vs_toolchain_value SDK_VERSION "$vs")"
  [[ -n "$wanted" ]] || fail "$vs names no TOOLCHAIN_HASH."
  [[ "$sdk" == "$WIN_SDK_VERSION" ]] ||
    fail "Chromium $CHROMIUM_VERSION wants the Windows SDK $sdk, not $WIN_SDK_VERSION: change WIN_SDK_VERSION, WIN_SDK_URL and WIN_SDK_SHA256."
  if [[ ! -d "$kits/Include/$sdk" || ! -d "$kits/Debuggers" ]]; then
    echo "Installing the Windows SDK $sdk"
    curl -fsSL -o "$WORK/winsdksetup.exe" "$WIN_SDK_URL"
    echo "$WIN_SDK_SHA256  $WORK/winsdksetup.exe" | sha256 -c
    # Every feature: the package wants the debuggers. Git Bash would turn
    # /q into a path.
    MSYS_NO_PATHCONV=1 "$WORK/winsdksetup.exe" /features + /q /norestart
  fi
  get_depot_tools
  # Writes <the package's hash>.zip next to itself. It knows one Visual
  # Studio, the one Chromium wants.
  rm -f "$WORK"/depot_tools/win_toolchain/*.zip
  # It also wants one MSVC toolset and one redistributable in that Visual
  # Studio, and GitHub's image has several: all but the newest of each wait
  # in $aside while it runs, and go back whether it worked or not.
  vs_path="$("/c/Program Files (x86)/Microsoft Visual Studio/Installer/vswhere.exe" \
    -prerelease -version '[18,19)' -property installationPath | tr -d '\r')"
  # One line, so it is the one the script takes.
  [[ -n "$vs_path" && "$vs_path" != *$'\n'* ]] ||
    fail "vswhere finds no Visual Studio 2026, or more than one: ${vs_path:-none}"
  vs_path="$(cygpath -u "$vs_path")"
  for dir in Tools redist; do
    mkdir -p "$aside/$dir"
    ls -d "$vs_path/VC/$dir/MSVC"/14.*.* | sort -V | sed '$d' | while IFS= read -r extra; do
      echo "Setting aside $extra"
      mv "$extra" "$aside/$dir/"
    done
  done
  (cd "$WORK/depot_tools/win_toolchain" &&
    python package_from_installed.py 2026 -w "$sdk" --allow_multiple_vs_installs) || status=$?
  for dir in Tools redist; do
    for extra in "$aside/$dir"/*; do
      [[ ! -d "$extra" ]] || mv "$extra" "$vs_path/VC/$dir/MSVC/" ||
        echo "::warning::$extra did not go back to $vs_path/VC/$dir/MSVC: move it by hand."
    done
  done
  [[ "$status" == 0 ]] || fail "package_from_installed.py failed ($status)."
  zips=("$WORK"/depot_tools/win_toolchain/*.zip)
  [[ -f "${zips[0]}" ]] || fail "package_from_installed.py made no zip."
  out="${RUNNER_TEMP:-$WORK}/win-toolchain/$wanted"
  rm -rf "$out"
  mkdir -p "$out"
  openssl enc -aes-256-cbc -pbkdf2 -pass env:WIN_TOOLCHAIN_KEY \
    -in "${zips[0]}" -out "$out/$(basename "${zips[0]}").enc"
  ls -lh "$out"
}

# On Linux: decrypts the package the workflow's Windows job made (downloaded
# to RUNNER_TEMP/win-toolchain) into WIN_TOOLCHAIN, in place of the one there.
win_toolchain_unpack() {
  : "${WIN_TOOLCHAIN_KEY:?WIN_TOOLCHAIN_KEY is required}"
  local enc dir
  for enc in "${RUNNER_TEMP:?}"/win-toolchain/*/*.zip.enc; do
    [[ -f "$enc" ]] || fail "No packaged toolchain in $RUNNER_TEMP/win-toolchain."
    dir="$WIN_TOOLCHAIN/$(basename "$(dirname "$enc")")"
    # Decrypted first: a wrong key must not cost the package that is there.
    openssl enc -d -aes-256-cbc -pbkdf2 -pass env:WIN_TOOLCHAIN_KEY \
      -in "$enc" -out "${enc%.enc}"
    rm -rf "$WIN_TOOLCHAIN"
    mkdir -p "$dir"
    mv "${enc%.enc}" "$dir/"
    ls -lh "$dir"
  done
}

# On the machine a cross build is for (GitHub's runners): the archive local
# made is whole, and the system loads its library, which needs the library to
# be for this architecture and every library it links against to be found.
# Whether CEF works only Magnetite shows.
check() {
  case "$OS-$(uname -m)" in
    Darwin-arm64 | Linux-x86_64) fail "check runs on the machine a cross build (CEF_TARGET) is for, not on $OS $(uname -m)." ;;
  esac
  local dist="$DIST_DIR/$PLATFORM" out="$WORK/check" release lib name python=python3
  verify_archive "$dist/$DIST_NAME.tar.bz2"
  rm -rf "$out"
  mkdir -p "$out"
  tar -C "$out" -xjf "$dist/$DIST_NAME.tar.bz2"
  release="$out/$DIST_NAME/Release"
  ls -lh "$release"
  case "$PLATFORM" in
    macosx64) lib="$release/Chromium Embedded Framework.framework/Chromium Embedded Framework" ;;
    linuxarm64) lib="$release/libcef.so" ;;
    windows64 | windowsarm64) lib="$release/libcef.dll" ;;
  esac
  name="$(basename "$lib")"
  # Git Bash's Python is Windows', which takes Windows paths. On arm64 it
  # must be a Python for arm64: one for x86_64 runs emulated and cannot load
  # a library for arm64 (the error then names the architecture).
  if [[ "$OS" == Windows ]]; then lib="$(cygpath -w "$lib")" python=python; fi
  "$python" -c 'import platform; print("Python for", platform.machine())'
  "$python" -c 'import ctypes, sys; ctypes.CDLL(sys.argv[1])' "$lib" ||
    fail "This $PLATFORM machine does not load $name."
  echo "This $PLATFORM machine loads $name."
}

# Publishes what local made, from this machine: gh must be signed in with
# write access. The release names the commit of this checkout, so that has
# to be its branch (magnetite/<CEF branch>) as origin has it, with nothing
# changed.
publish_local() {
  [[ -z "${GITHUB_ACTIONS:-}" ]] || fail "publish-local is for a machine of our own."
  [[ -z "$(git -C "$REPO_DIR" status --porcelain)" ]] || fail "This checkout has changes that are not committed."
  local branch
  branch="$(git -C "$REPO_DIR" branch --show-current)"
  [[ "$branch" == magnetite/* ]] || fail "This checkout is on '$branch', not on a branch magnetite/<CEF branch>."
  git -C "$REPO_DIR" fetch --quiet origin "$branch"
  GITHUB_SHA="$(git -C "$REPO_DIR" rev-parse HEAD)"
  [[ "$GITHUB_SHA" == "$(git -C "$REPO_DIR" rev-parse FETCH_HEAD)" ]] ||
    fail "This checkout is not at origin's $branch; the release would name a commit nobody can see there."
  { [[ "$(cat "$WORK/patches-applied" 2> /dev/null)" == "$(changes_id)" ]] && is_configured; } ||
    fail "The tree in $WORK was made with other changes of ours or build settings than this commit has. Build it again (magnetite/tools/build-cef.sh local), then publish."
  GITHUB_REPOSITORY="$(cd "$REPO_DIR" && gh repo view --json nameWithOwner --jq .nameWithOwner)"
  export GH_REPO="$GITHUB_REPOSITORY"
  local state archive
  find_archives
  for archive in "${ARCHIVES[@]}"; do
    [[ "$(cat "$(dirname "$archive")/changes" 2> /dev/null)" == "$(changes_id)" ]] ||
      fail "$(basename "$archive") was built with other changes of ours than this commit has (a later build that stopped leaves the earlier archive). Build it again (magnetite/tools/build-cef.sh local), then publish."
  done
  state="$(release_state)"
  if [[ "$state" == state=published ]]; then
    echo "Release $RELEASE_TAG holds this file already."
    return
  fi
  publish
}

# Creates the release with every platform's distribution in DIST_DIR and
# their SHA-256s: as a draft with all files, then published, so an immutable
# release is complete.
publish() {
  local notes="${RUNNER_TEMP:-/tmp}/release-notes.md" origin archive dir names files=() platforms="" platform
  find_archives
  # The workflow's release holds every platform: a release cannot take files
  # later.
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    for platform in macosarm64 macosx64 linux64 linuxarm64 windows64 windowsarm64; do
      [[ -f "$DIST_DIR/$platform/cef_binary_${CEF_VERSION}_${platform}_minimal.tar.bz2" ]] ||
        fail "No archive for $platform in $DIST_DIR: the release needs all six."
    done
  fi
  for archive in "${ARCHIVES[@]}"; do
    verify_archive "$archive"
    files+=("$archive" "$archive.sha256")
    platforms="$platforms, $(basename "$(dirname "$archive")")"
  done
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    origin="- Built by $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID from $GITHUB_SHA
- Check an archive: \`gh attestation verify <archive> --repo $GITHUB_REPOSITORY --signer-workflow $GITHUB_REPOSITORY/.github/workflows/build.yml --source-ref $GITHUB_REF\`"
  else
    origin="- Built from $GITHUB_SHA with \`magnetite/tools/build-cef.sh local\` on a machine of the Magnetite maintainers, not by the workflow, so it has no attestation. Each SHA-256 is in the file next to its archive."
  fi
  {
    echo "CEF $CEF_VERSION, the minimal distribution (${platforms#, }; macosarm64 is macOS on Apple silicon, macosx64 macOS on Intel, linux64 Linux on x86_64, linuxarm64 Linux on arm64, windows64 Windows on x86_64, windowsarm64 Windows on arm64), built from source with the H.264, AAC and HEVC decoders that the official builds leave out."
    echo
    echo "$origin"
    for archive in "${ARCHIVES[@]}"; do
      dir="$(dirname "$archive")"
      # shellcheck disable=SC2016 # backticks for Markdown
      printf '\n### %s\n\n```\n%s\n```\n\nargs.gn:\n\n```\n%s\n```\n' \
        "$(basename "$dir")" "$(cat "$dir/build-info.txt")" "$(cat "$dir/args.gn")"
    done
  } > "$notes"
  gh release create "$RELEASE_TAG" "${files[@]}" --draft --target "$GITHUB_SHA" \
    --title "CEF $RELEASE_TAG with H.264 and AAC" --notes-file "$notes"
  # GitHub renames some characters in asset names; "+" must survive. (Read
  # whole first: grep -q stopping early would fail the pipe.)
  names="$(gh release view "$RELEASE_TAG" --json assets --jq '.assets[].name')"
  for archive in "${ARCHIVES[@]}"; do
    grep -qxF "$(basename "$archive")" <<< "$names" || fail "The draft has no asset named $(basename "$archive")."
  done
  gh release edit "$RELEASE_TAG" --draft=false
  echo "Published $RELEASE_TAG"
}

case "${1:-}" in
  local) local_build ;;
  publish-local) publish_local ;;
  release-state) release_state ;;
  publish) publish ;;
  check) check ;;
  win-toolchain) win_toolchain ;;
  win-toolchain-unpack) win_toolchain_unpack ;;
  *)
    echo "usage: $0 local|publish-local|release-state|publish|check|win-toolchain|win-toolchain-unpack" >&2
    exit 2
    ;;
esac
