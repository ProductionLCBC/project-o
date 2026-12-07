#!/usr/bin/env bash
# Project O — the hosted macOS CI, run on this Mac against a commit.
#
# Usage: scripts/ci-local.sh [--hosted] [--no-app] [<commit>]
#
# Checks <commit> (HEAD by default) out into a checkout of its own, outside
# every worktree, and runs what the hosted macOS jobs run: swift build
# --build-tests, swift test, and the app's Xcode build with its checks. The
# checkout keeps its build folders from run to run and git rewrites only the
# files that differ, so a run after a small change compiles only that.
#
# What it proves: the commit as committed builds and passes from a clean tree,
# so an uncommitted file can't hide a missing one, on this Mac's toolchain.
# Without --hosted it runs every test, the Metal and codec tests included,
# which the hosted runner skips, with the DeckLink SDK linked in from the main
# checkout's vendor/ when it is there, as a session's worktree has it. With
# --hosted it builds as the runner does, without the SDK, and skips what the
# runner skips. Each kind of run has a checkout of its own, so neither
# rebuilds for the other. --no-app leaves out the app's Xcode build.
#
# What it can't prove, and the full hosted run before a merge does: the
# runner's newer Xcode and Swift, and its narrow screen. Linux portability is
# the hosted Linux job's, which runs on every push.
#
# Don't run it beside another `swift test` on this Mac: the timing tests share
# the machine. One run at a time holds the checkout; a second says so and stops.
#
# The whole log goes to <dir>/logs/<commit>-<time>.log, and the exit status is
# the failing step's. O_CI_LOCAL_DIR names the folder
# (~/Library/Caches/ProjectO/ci-local by default).
set -euo pipefail

hosted=0
app=1
rev=HEAD
while [[ $# -gt 0 ]]; do
  case "$1" in
    --hosted) hosted=1 ;;
    --no-app) app=0 ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed -E 's/^# ?//'; exit 0 ;;
    -*) echo "ci-local.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
    *) rev="$1" ;;
  esac
  shift
done

repo="$(git rev-parse --show-toplevel)"
sha="$(git rev-parse --verify --quiet "$rev^{commit}")" || { echo "ci-local.sh: no commit $rev" >&2; exit 2; }
short="${sha:0:7}"
dir="${O_CI_LOCAL_DIR:-$HOME/Library/Caches/ProjectO/ci-local}"
if [[ $hosted -eq 1 ]]; then checkout="$dir/checkout-hosted"; else checkout="$dir/checkout-full"; fi
main_checkout="$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")"
sdk="$main_checkout/vendor/DeckLinkSDK"
mkdir -p "$dir/logs"
log="$dir/logs/$short-$(date +%Y%m%d-%H%M%S).log"

# One run at a time: the lock is a folder holding the owner's pid.
lock="$dir/lock"
if ! mkdir "$lock" 2>/dev/null; then
  owner="$(cat "$lock/pid" 2>/dev/null || true)"
  if [[ -n "$owner" ]] && kill -0 "$owner" 2>/dev/null; then
    echo "ci-local.sh: another run (pid $owner) holds $checkout; try again when it ends" >&2
    exit 3
  fi
  rm -rf "$lock" && mkdir "$lock"
fi
echo $$ > "$lock/pid"
trap 'rm -rf "$lock"' EXIT

if [[ "$rev" == HEAD ]] && [[ -n "$(git -C "$repo" status --porcelain --untracked-files=no)" ]]; then
  echo "ci-local: the working tree has uncommitted changes; this run tests $short as committed, without them"
fi

# The checkout: a clone of its own, brought to the commit. Only files that
# differ are rewritten, so unchanged files keep the timestamps the build saw.
if [[ ! -d "$checkout/.git" ]]; then
  git clone --quiet --no-checkout "$repo" "$checkout"
fi
git -C "$checkout" fetch --quiet --no-tags "$repo" '+refs/heads/*:refs/remotes/source/*'
git -C "$checkout" cat-file -e "$sha^{commit}" 2>/dev/null || git -C "$checkout" fetch --quiet --no-tags "$repo" "$sha"
git -C "$checkout" checkout --quiet --force --detach "$sha"
git -C "$checkout" clean --quiet -fdx -e .build -e /vendor/DeckLinkSDK
if [[ $hosted -eq 0 ]] && [[ -f "$sdk/Mac/include/DeckLinkAPI.h" ]]; then
  mkdir -p "$checkout/vendor"
  [[ -L "$checkout/vendor/DeckLinkSDK" ]] || ln -s "$sdk" "$checkout/vendor/DeckLinkSDK"
  sdk_note="the DeckLink SDK linked from $sdk"
elif [[ $hosted -eq 1 ]]; then
  sdk_note="no DeckLink SDK, as on the runner"
else
  sdk_note="no DeckLink SDK found at $sdk"
fi
cd "$checkout"

summary=()
step() {
  local name="$1"; shift
  local start=$SECONDS status=0
  echo "ci-local: $name"
  echo "== ci-local: $name" >> "$log"
  "$@" >> "$log" 2>&1 || status=$?
  local took=$((SECONDS - start))
  summary+=("$name ${took}s")
  if [[ $status -ne 0 ]]; then
    echo "---- last lines of $log"
    tail -n 60 "$log"
    echo "ci-local: $short FAILED at \"$name\" (exit $status) after ${took}s; whole log: $log"
    exit "$status"
  fi
}

# Called from step's `||`, where bash ignores set -e, so each command is
# chained: the first failure is the step's.
app_build() {
  local bundle=".build/xcode/Build/Products/Debug/Project O.app"
  plutil -lint app/ProjectO.xcodeproj/project.pbxproj &&
    xcodebuild -project app/ProjectO.xcodeproj -scheme "Project O" -configuration Debug \
      -derivedDataPath .build/xcode OENGINE_CONFIGURATION=debug build &&
    test -x "$bundle/Contents/Helpers/oengine" &&
    test -d "$bundle/Contents/Resources/ProjectO_OEngine.bundle" &&
    codesign --verify --deep --strict --verbose=2 "$bundle"
}

echo "ci-local: $short ($(git log -1 --format=%s | cut -c1-72)) in $checkout, $sdk_note; log $log"
step "toolchain" bash -c 'xcodebuild -version; swift --version'
step "swift build --build-tests" swift build --build-tests
if [[ $hosted -eq 1 ]]; then
  step "swift test (the runner's set)" env NSUnbufferedIO=YES O_HOSTED_RUNNER=1 swift test --skip-build
else
  step "swift test (every test)" env NSUnbufferedIO=YES swift test --skip-build
fi
tests="$(grep -E "Executed [0-9]+ tests?, with" "$log" | tail -n 1 | sed -E 's/^[[:space:]]+//' || true)"
if [[ $app -eq 1 ]]; then
  step "Build Project O.app" app_build
fi

printf 'ci-local: %s green — %s\n' "$short" "$(IFS=';'; echo "${summary[*]}" | sed 's/;/, /g')"
[[ -n "$tests" ]] && echo "ci-local: $tests"
echo "ci-local: whole log $log"
