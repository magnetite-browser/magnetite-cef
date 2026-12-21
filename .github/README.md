# magnetite-cef

The build of the Chromium Embedded Framework (CEF) that the
[Magnetite](https://github.com/magnetite-browser/magnetite) browser ships:
CEF as its official builds are, plus the H.264, AAC and HEVC decoders those
leave out. Without them, sites that serve only these formats do not play.

This repository is CEF's own (its files and history, from
[chromiumembedded/cef](https://github.com/chromiumembedded/cef)) with
Magnetite's changes as commits on top, and the build in `magnetite/` and
`.github/`.

## Branches

`magnetite/<CEF branch>`, for example `magnetite/8078` (Chromium 156): CEF's
release branch at the commit Magnetite builds, with our commits on top. The
default branch is the one being built. `main` is the repository as it was
before CEF's history came in, with our changes as patch files; the releases
up to `156.0.31-15` were built from it. It no longer changes.

## Magnetite's changes

Magnetite's own changes to CEF, and through CEF to Chromium, are commits on
this branch, one per change.

- A change to CEF's own code is a plain commit.
- A change to Chromium is a CEF patch file,
  `patch/patches/magnetite_<name>.patch` (paths without `a/` and `b/`), with
  its entry in `patch/patch.cfg`, as CEF has its own. The entry goes next to
  a related one of CEF's, not at the end of the list, where CEF adds new
  ones.
- Two of our Chromium patches do not change lines within three lines of each
  other. CEF's patcher finds a patch that is in already by applying it in
  reverse with the lines around it, and a second platform that builds in the
  same tree (macOS on Intel, Linux on arm64, Windows on arm64) runs the
  patcher once more.
- Each change that Magnetite can ask about has a file
  `magnetite/patches/<name>.md`: what it does, for which platforms, how it
  was tried. Every archive lists these in `Release/magnetite-patches.txt`,
  one a line, as `<name>.patch`. Magnetite packages the file next to the
  library and reads from it what its CEF can do: with
  `wayland-child-windows.patch` in the list it runs as a Wayland client.
  Renaming such a file breaks that.
- The changes for the Windows build on Linux (the commits `build(windows):
  …`) have no such file. They act only when `MAGNETITE_TARGET_PLATFORM` is
  set, which only that build does: their Chromium patches have
  `'condition': 'MAGNETITE_TARGET_PLATFORM'` in `patch.cfg`, and CEF's tools
  read the variable.

A change is a pull request against the branch being built, one commit per
change, merged with "Rebase and merge", which keeps the commits as they
are. A fix to an existing change is a commit `fixup! <that change's
subject>`, which is folded into it when the branch moves to a newer CEF.
Nothing is compiled before the merge; the next build has the change.

### How the build takes them

CEF computes its version from the commit checked out
(`tools/cef_version.py`), and Magnetite's bindings and checks expect CEF's
own version (`156.0.31+ge603d97`). So `magnetite/tools/build-cef.sh` checks
CEF out at CEF's commit of the version it builds, and applies the difference
between that commit and the commit the build runs from to the files,
without `magnetite/`, `.github/` and `.coderabbit.yaml`. The build stops if
its commit is not based on that CEF commit, or if the difference does not
apply. A branch therefore builds the CEF version it is based on, with any
Chromium version of that branch.

### Moving to a newer CEF

- **A newer version of the same CEF branch:** a pull request that merges
  CEF's commit into the branch (a merge commit, the one case for it), then a
  build of that CEF version.
- **A new CEF branch:** a new branch `magnetite/<branch>` from CEF's commit,
  with our commits on it (`git rebase --autosquash --onto <CEF commit> <old
  base>` on a copy of the old branch). A Chromium patch that no longer
  applies is refitted in a checkout of that version with CEF's
  `tools/patch_updater.py --resave --patch <name>`; name the patch, since the
  updater ignores `condition` and would resave the Windows ones from a tree
  that does not have them. Then the new branch becomes the default one,
  which the hourly Chromium check runs from, and Magnetite's bindings move
  along.

## Releases

One release per CEF version, tagged with it (`156.0.15`; another build of
the same version gets a revision, `156.0.15-2`), with:

- `cef_binary_<version>_macosarm64_minimal.tar.bz2`: the minimal distribution
  for macOS on Apple silicon, laid out like the official one on CEF's CDN;
- `cef_binary_<version>_macosx64_minimal.tar.bz2`: the same for macOS on
  Intel;
- `cef_binary_<version>_linux64_minimal.tar.bz2`: the same for Linux on
  x86_64;
- `cef_binary_<version>_linuxarm64_minimal.tar.bz2`: the same for Linux on
  arm64;
- `cef_binary_<version>_windows64_minimal.tar.bz2`: the same for Windows on
  x86_64, with one difference ("Windows, built on Linux");
- `cef_binary_<version>_windowsarm64_minimal.tar.bz2`: the same for Windows
  on arm64, with the same difference;
- each one's SHA-256 (`.sha256`);
- provenance attestations signed by GitHub, when the workflow built them.

The release notes name the commit the release was built from, which holds
our changes, and list each build's GN args, the depot_tools commit, Xcode
(macOS), and where it was built: by the workflow (with the run) or by hand
on a machine of the maintainers.

### Checking a release

For a release the workflow built, the attestation shows which workflow
built the archive, from which branch. Check both before Magnetite pins a new
archive:

```sh
gh attestation verify <archive> --repo magnetite-browser/magnetite-cef \
  --signer-workflow magnetite-browser/magnetite-cef/.github/workflows/build.yml \
  --source-ref refs/heads/magnetite/8078
```

The source ref is the branch for the archive's CEF branch (Chromium's build
number in its name: `magnetite/8078`), or `refs/heads/main` for a release up
to `156.0.31-15`.

The workflow builds and releases from the `magnetite/*` branches only. They
are protected: they change by pull request only, once the pull request's
CodeRabbit check has passed (`.coderabbit.yaml`), for administrators as
well, and cannot be force-pushed or deleted. No person has to approve a pull
request; a build needs an approval of its own (below). Turn on immutable
releases in the repository's settings, so a published archive cannot be
replaced.

The commit a release names holds our changes and the build that made it, so
the attestation covers both.

The workflow builds on machines of ours (below), so the attestation says which
code was built by which workflow, not that the machine was clean.

A release built by hand on a machine of the maintainers has no attestation: GitHub
signs only what its workflows build. Its notes say so and name the commit
it was built from. What can be checked is the SHA-256, which Magnetite pins,
and the build itself, by building that commit again.

## Building a release

Actions → Build CEF → Run workflow on the branch for the CEF version
(`magnetite/8078`), with the full CEF version, as CEF names its archives
(`156.0.31+ge603d97+chromium-156.0.8078.142`). The CEF commit in it is the
one the branch is based on.

The Chromium version in it is the one that gets built. Usually it is the one
the CEF commit was made for. For a Chromium security release that CEF has not
followed yet, name the newer Chromium version of the same branch with the
same CEF commit (`156.0.31+ge603d97+chromium-156.0.8078.150`) and, as the
CEF version has a release already, a revision. CEF's patches and ours are put
onto that Chromium version; if one does not apply, the build stops and CEF
(or our patch) has to follow first. A commit on the branch can fit one of
CEF's patches to the newer Chromium: the build then puts our version of it
on. The release notes say which Chromium version CEF was made for.

The run then waits for approval: its jobs start once a reviewer of the
environment `build` (Settings → Environments) approved it on the run's page.

It builds the six platforms, each in one job on a machine of our own
(below; macOS on Intel on the Mac after macOS on Apple silicon, Linux on
arm64 on the Linux machine after Linux on x86_64, and Windows on x86_64 there
after or before them, followed by Windows on arm64), and publishes one
release once all are done. A failed
platform holds the release back. A platform's tree (Chromium with its git
history, CEF, the build output) stays on its machine, so a run does only
what changed since the last one:

- The same version again, with other changes of ours: the changed files are
  built again, the rest is kept.
- A new CEF version on the same Chromium branch (the build number, `8078`):
  git rewrites the files that differ and ninja builds what depends on them.
- A new Chromium branch: the sources are updated in place, the build output
  starts from zero.
- The first run, or a run with "fresh" ticked: everything from zero. Tick
  "fresh" when an update of the tree failed.

If a job fails (a network error, a restart), run it again: it carries on
where it stopped.

A release is never replaced, since Magnetite pins the archive's hash. To
build a version again, run the workflow with a revision (2, 3 …): it
becomes the release `156.0.15-2`. If publishing failed after the release
was made, re-running the publish job finds the release and passes.

### New Chromium versions

Chromium's security releases start a build on their own. Every hour the
Chromium workflow (`magnetite/tools/chromium-watch.sh`) takes the CEF version Magnetite
pins (its `scripts/cef.sh` on `main`) and our newest release of it, and looks
for a newer tag on the main line of that release's Chromium branch
(`refs/branch-heads/8078`). Once one has more than version increments and
test suppressions, it starts Build CEF with that CEF version on that
Chromium version, as the next revision (`156.0.31-14` after `156.0.31-13`).
The run waits for approval as above. The Chromium run's summary lists the
commits the new version brings.

- It starts each version once. Reject a run to skip that version: the next
  tag with fixes starts the next one. A failed build is run again by hand.
- Tags of side branches that Chrome cuts off an older tag
  (`refs/branch-heads/8078_108`) lack the fixes after it and are never built.
  If a release is built on one by hand, the workflow fails until the next
  build is started by hand too.
- It starts nothing while another build runs or waits for approval, and
  looks again an hour later.
- A new CEF version or Chromium branch is still started by hand: Magnetite
  needs new Rust bindings for it first.
- GitHub turns off a public repository's schedules after 60 days without a
  commit, and mails a warning first. Turn the workflow on again under
  Actions → Chromium.

Once the release is out, Build CEF's last job (pin) starts Magnetite's own
Chromium workflow, which opens the pull request that pins it. A token of
this repository works in this repository only, so the job takes the token of
the organisation's GitHub App, installed on `magnetite` with access to
actions, contents and pull requests: its client ID is the variable
`MAGNETITE_BOT_CLIENT_ID`, its private key the secret
`MAGNETITE_BOT_PRIVATE_KEY`, both of the organisation for `magnetite` and
`magnetite-cef`. Without them the release is still made, and Magnetite's
hourly schedule pins it later.

### Build settings

`magnetite/tools/build-cef.sh` uses the options of CEF's official builds
(`automate-git.py`, `is_official_build=true` with PGO profiles; on Linux
Chromium's Debian sysroot, `use_sysroot=true is_cfi=false`) and adds:

- `proprietary_codecs=true ffmpeg_branding=Chrome`: H.264, AAC and HEVC.
  With them Chromium also builds the OpenH264 encoder
  (`media_use_openh264`, `rtc_use_h264`). WebRTC needs it to send H.264 at
  all: without it, it does not offer the hardware encoder either (seen: a
  screen shared in a Microsoft Teams call did not arrive).
- `symbol_level=0`: no debug symbols.
- `treat_warnings_as_errors=false`: a newer macOS SDK than Chromium was
  tested with must not stop the build.

Before building, it checks that GN resolved the codec args as intended.

## Building on a machine of our own

The same build without the workflow, for the machine it runs on: a Mac with
Apple silicon or Linux on x86_64. On a MacBook Pro with an M4 Pro (14 cores)
a build of everything took 87 minutes. With `CEF_TARGET` it builds for
another platform instead: `macosx64` on the Mac, `linuxarm64`, `windows64` or
`windowsarm64` on Linux (the sections below).

It needs about 200 GB of free disk, `git`, `curl` and `python3`, and, to
publish, `gh` signed in with write access to this repository. On a Mac,
Xcode with its Metal toolchain (from Xcode 26 a download of its own:
`xcodebuild -downloadComponent MetalToolchain`); on Linux, `pkg-config`.

```sh
export CEF_VERSION='156.0.26+g8ea0c73+chromium-156.0.8078.88'
export CEF_WORK=/Volumes/Build/cef    # where to build; default ~/cef
magnetite/tools/build-cef.sh local              # check out or update, build, make the distribution
magnetite/tools/build-cef.sh publish-local      # create the release
```

- `local` checks out CEF and Chromium into `CEF_WORK`, or updates the tree
  that is there to the version, applies our changes, builds and puts the
  archive into `CEF_WORK/cef-distrib/<platform>`. `CEF_FRESH=true` deletes the tree
  first.
- `publish-local` creates the release from that archive. It wants this
  checkout to be its branch as it is on GitHub, with nothing changed, because
  the release notes name the commit. Another build of a released version
  needs a revision (`export CEF_REVISION=2`), as with the workflow. It
  releases every archive of this CEF version in `CEF_WORK/cef-distrib`, each
  built with the changes this commit has, or it stops. That is what this
  machine built, not all six platforms, and a release cannot take files
  later: prefer the workflow, which releases all of them or none.

Build releases only on a machine you would trust with Magnetite's signing
key: what it builds ends up in every Magnetite release.

## Windows, built on Linux

The workflow builds CEF for Windows on x86_64 and on arm64 on our Linux
runner, with Chromium's cross build (`docs/win_cross.md` in Chromium). CEF
itself supports building for Windows on Windows only.

What takes long runs on our runner, what is quick and needs Windows on
GitHub's:

1. **toolchain**, on GitHub's Windows runner, when "toolchain" is ticked:
   installs the Windows SDK Chromium asks for, packages it and the image's
   Visual Studio 2026 with depot_tools' `package_from_installed.py`, and
   hands the package to the next job as an encrypted artifact. Tick it for
   the first run on a runner; the package then stays on the Linux runner
   (`~/cef-windows64-toolchain`) until Chromium asks for another toolchain,
   which stops the build with a message.
2. **build-windows**, on our Linux runner: checks out a tree of its own
   (`~/cef-windows64`, another 200 GB), builds with `target_os="win"` and
   makes the distribution.
3. **check-windows**, on GitHub's Windows runner: loads the distribution's
   `libcef.dll` (`magnetite/tools/build-cef.sh check`); without that there is no
   release. Whether CEF works, only Magnetite shows.
4. **build-windows-arm64**, on our Linux runner after build-windows: builds
   for arm64 in the same tree, with a build output of its own
   (`out/Release_GN_arm64`), as the other platforms of another architecture
   do (below). As CEF's official builds for Windows on arm64 are made
   (`docs/automated_build_setup.md` in CEF): `cefsimple` instead of
   `cefclient`, without ThinLTO and PGO, and V8's snapshot made for arm64
   (below). The package of Visual Studio has the
   compilers and libraries for arm64 already, as `package_from_installed.py`
   takes them unless told otherwise.
5. **check-windows-arm64**, on GitHub's Windows runner for arm64
   (`windows-11-arm`): as check-windows. Its Python is one for arm64; one for
   x86_64 would run emulated and could not load the library.

It needs:

- the repository secret `WIN_TOOLCHAIN_KEY`, any long random text
  (`openssl rand -base64 32`). Artifacts of a public repository are open to
  everyone, and Microsoft's files are not ours to give away, so the package
  travels encrypted and its artifact is deleted after a day;
- on the Linux runner `openssl`, `fusermount` and FUSE 2's library
  `libfuse.so.2` (the package `libfuse2t64` or `libfuse2` on Debian and
  Ubuntu, `fuse-libs` on Fedora, `fuse2` on Arch; FUSE 3 alone is not
  enough): Chromium mounts the Windows SDK in a folder that ignores case.

CEF's tools take the platform from the machine they run on. Our changes for
this build (the commits `build(windows): …`) let `magnetite/tools/build-cef.sh`
name it instead (`MAGNETITE_TARGET_PLATFORM`); with it CEF writes the GN
args it writes on Windows. These changes act only when that variable is set,
which only this build does, and the archive's list leaves them out.

Those args (CDM host verification, the CDM's storage ID, RLZ) are for Windows
and macOS only, and GN gives them to the toolchain of the building machine
too, where Chromium refuses them. One of those changes switches them off
there, as Chromium's own defaults do.

A build for Windows on Linux has no V8 context snapshot (Chromium leaves it
out of a build for another system), so the installer's archive takes
V8's plain snapshot as an input without naming the target that makes it, and
GN stops. Another one names it, as later Chromium versions do.

For the same reason the archive holds `snapshot_blob.bin` where CEF's own
Windows archive holds `v8_context_snapshot.bin` (one more of those
changes): an app has to ship that file next to `libcef.dll` instead.

V8 makes that snapshot, and the code of its builtins, with `mksnapshot`, a
program the build runs on the building machine. For Windows on arm64, V8
builds it in the building machine's own toolchain
(`v8/gni/snapshot_toolchain.gni`). On Windows that toolchain makes code for
the target's processor (V8's `v8_current_cpu`), but Linux's toolchain makes
x86_64 code, since there `v8_current_cpu` follows the toolchain's own processor
(`build/toolchain/gcc_toolchain.gni`). The arm64 `libcef.dll` then held V8
builtins in x86_64 code, and every renderer crashed as it started (a blank
Magnetite window, issue 643 of the app). So build-windows-arm64 sets
`v8_snapshot_toolchain` to `//build/toolchain/linux:clang_x64_v8_arm64`, an
x86_64 `mksnapshot` with V8's arm64 simulator, as Android on arm64 is built.
That toolchain is Linux's, where Chromium turns on pointer authentication for
arm64 (`arm_control_flow_integrity`, `build/config/arm.gni`), and V8 would
make its builtins with it; `libcef.dll` for Windows is without. So it also
sets `v8_control_flow_integrity=false`, which both have on a Windows host.

Known or open:

- Chromium's cross build leaves out its assembler files, so Crashpad cannot
  report crashes (`docs/win_cross.md`).
- Whether Microsoft's licence lets us copy the runner's Visual Studio
  Enterprise to a machine of ours is not checked.
- By hand, on the Linux machine, with a package from `win-toolchain` in
  `~/cef-windows64-toolchain/<toolchain hash>/`:
  `CEF_TARGET=windows64 magnetite/tools/build-cef.sh local`, and then
  `CEF_TARGET=windowsarm64` the same way.

## Intel Macs and Linux on arm64

The workflow builds CEF for macOS on Intel on our Mac and for Linux on arm64
on our Linux runner, with Chromium's cross build for another architecture of
the same system, as CEF's official builds for these platforms are made
(`docs/automated_build_setup.md` in CEF). CEF's tools support both, so they
need no change of ours:

- macOS on Intel (`CEF_TARGET=macosx64`): `CEF_ENABLE_AMD64` lets CEF
  configure a build for x64 on Apple silicon. It needs no Rosetta
  (`docs/mac_arm64.md` in Chromium).
- Linux on arm64 (`CEF_TARGET=linuxarm64`): CEF installs Chromium's Debian
  sysroot for arm64 next to the one for x86_64, which the build's own tools
  use. As in CEF's official builds for it, without ThinLTO and PGO
  (`use_thin_lto=false chrome_pgo_phase=0`).

Each shares the tree of its machine's own build: one checkout, with a build
output of its own (`out/Release_GN_x64` on the Mac, `out/Release_GN_arm64`
on Linux), so the machine needs room for a second build output, not a
second tree. Its job runs after the machine's own build and does not take
"fresh", which that job has done for the tree already. An update of the tree
is done once; each build output is configured again after it
(`magnetite-configured` in the output marks one that is).

Before the release, `magnetite/tools/build-cef.sh check` loads each archive's library
on GitHub's runner for its platform (`macos-15-intel`, `ubuntu-24.04-arm`),
as for Windows; without that there is no release.

By hand, with the `CEF_WORK` of the machine's own build:
`CEF_TARGET=macosx64 magnetite/tools/build-cef.sh local` on the Mac,
`CEF_TARGET=linuxarm64 magnetite/tools/build-cef.sh local` on Linux. `CEF_FRESH=true`
deletes the tree both builds share.

## Our own machines as runners

### Linux

The workflow's Linux build runs on a self-hosted runner with the default
labels `self-hosted`, `Linux`, `X64`. The machine needs what a build on a
machine of our own needs (above): `git`, `curl`, `python3`, `pkg-config`,
and 200 GB free in the runner user's home, where the tree stays (`~/cef`),
plus room for the build for arm64 in it.
Chromium's toolchain and sysroot come with the checkout; nothing else is
installed.

The same holds as for the Mac below: its builds end up in every Magnetite
release, every job runs as the runner's user, and the tree stays between
jobs, so one job could change every later one. Keep the machine to this
repository and physically secure, and run the runner as a user of its own.

### macOS

The workflow's Mac build runs on a Mac of our own, a self-hosted runner with
the label `cef-builder`. `magnetite/build-server/setup-mac.sh` sets such a Mac up.

Run the script as an admin user at the Mac or over Screen Sharing; it
explains each step, asks before anything destructive and can be run again.
It keeps the Mac awake and starts it again after a power cut, turns FileVault
off so it starts unattended, creates `builder` (a standard user that never
logs in), installs Xcode's tools and starts GitHub's Actions runner at boot
as a launch daemon (`org.magnetitebrowser.actions-runner`). The builds use
the volume `cef`; the workflow keeps its tree in `/Volumes/cef/cef`.

- The machine's builds end up in every Magnetite release: keep it
  physically secure. With FileVault off, anyone who reaches it can change
  its disk.
- Once your laptop's key works, the script turns SSH password login off and
  lets in admins only; `builder` has no login shell. Screen Sharing is for
  your admin user only (a step in System Settings).
- The runner's token goes in through the environment, never on a command
  line (sudo would log it, `ps` would show it).
- Workflows here never start on pull requests, and workflows from forks need
  approval for all external contributors (Settings → Actions → General).
  The build job runs from the `magnetite/*` branches only, with a read-only
  token.
- Every job runs as `builder`, who owns the runner and the tree, and the
  tree is kept: a build that was tampered with could change every later
  one. A run with "fresh" starts from an empty tree again.
- An Xcode update changes what is built: the next run notices it and builds
  everything again. The release notes name the Xcode.
- Log: `/Users/builder/Library/Logs/actions-runner.log`. Stop:
  `sudo launchctl bootout system/org.magnetitebrowser.actions-runner`. Start:
  `sudo launchctl bootstrap system /Library/LaunchDaemons/org.magnetitebrowser.actions-runner.plist`.

## Licences

- CEF's own files: the BSD licence (`LICENSE.txt`).
- Magnetite's changes to them (the commits on top of CEF's) and the build in
  `magnetite/` and `.github/`: European Union Public Licence v1.2
  (`magnetite/LICENSE`). `magnetite/tools/build-cef.sh` is based on [OpenArch](https://github.com/dpfaffenbauer/OpenArch)'s build
  script, under the MIT licence (`magnetite/LICENSES/OpenArch-MIT.txt`).
- The distributions: CEF is under the BSD licence, Chromium and its
  third-party code under theirs, listed in each archive's `CREDITS.html`.
  FFmpeg is under the LGPL 2.1 or later; its source is Chromium's
  `third_party/ffmpeg` at the Chromium version in the archive's name, and
  this repository holds what it takes to build it again.
