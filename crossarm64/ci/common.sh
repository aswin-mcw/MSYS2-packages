# Shared settings for the self-hosted Windows-ARM64 CI (.github/workflows/
# arm64-selfhosted.yml).  Sourced by the other scripts in crossarm64/ci, which
# run in the runner's own MSYS2 (C:\ci-msys64, see setup-runner.ps1).
#
#   $STATE            persists between runs: source cache, toolchain build,
#                     sysroot snapshot, Git build tree, MinGit zip
#   $RUN              this run only: packages, logs, the ARM64 root, results
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
STATE=${CI_STATE:-/c/ci-state}
RUN=$STATE/run
ROOT=$RUN/root
RESULTS=$RUN/results
SYSROOT=/usr/aarch64-pc-cygwin
SNAPSHOT=$STATE/sysroot-toolchain.tar

# the two gcc recipes clone the same repository; keep one copy across runs
export SRCDEST=$STATE/srcdest
mkdir -p "$SRCDEST" "$RUN" "$RESULTS"

# the recipes of #6922 build with the PR's configuration, the test-root
# tools with crossarm64/makepkg-harness.conf
PR_CONF=$REPO/.ci/makepkg-aarch64-cross.conf
HARNESS_CONF=$REPO/crossarm64/makepkg-harness.conf

group()    { echo "::group::$*"; }
endgroup() { echo "::endgroup::"; }

# Packages are cached across runs ($PKGCACHE, see crossarm64/20-build-
# userland.sh) under a key that chains everything staged before them:
# $CHAIN holds the key of the sysroot as it stands, starting from the
# toolchain's.  NO_CACHE=true (workflow_dispatch input no_cache) builds
# and tests everything again.
PKGCACHE=$STATE/pkgcache
CHAIN=$RUN/chain.key
TOOLCHAIN_STAMP=$STATE/toolchain.sha256

# put the sysroot back to what the toolchain stage left: no userland
restore_sysroot() {
  [[ -f $SNAPSHOT ]] || { echo "no sysroot snapshot at $SNAPSHOT - run the toolchain stage"; exit 1; }
  rm -rf "$SYSROOT"
  bsdtar -xpf "$SNAPSHOT" -C /
  cat "$TOOLCHAIN_STAMP" > "$CHAIN" 2>/dev/null || echo none > "$CHAIN"
}

# build recipes into the sysroot with crossarm64/20-build-userland.sh;
# packages built by an earlier attempt of the same run are only staged
# (RESUME), and the free space is checked before each recipe
build_userland() {
  local conf=$1; shift
  local cache=$PKGCACHE
  [[ ${NO_CACHE:-false} != true ]] || cache=
  CONF=$conf PKGDEST=$RUN RESUME=1 DISK_GUARD=$REPO/crossarm64/ci/disk-guard.sh \
    PKGCACHE=$cache CHAIN=$CHAIN \
    bash "$REPO/crossarm64/20-build-userland.sh" "$@"
}

# The sysroot after each build stage, so that re-running a failed job (or a
# workflow_dispatch with start_at) starts from exactly what the stage before
# it produced: $STATE/stages/<stage>.tar.zst, one per stage, overwritten.
STAGES=$STATE/stages
save_stage() {
  mkdir -p "$STAGES"
  bsdtar --zstd -cf "$STAGES/$1.tar.zst.new" -C / "${SYSROOT#/}" &&
    mv -f "$STAGES/$1.tar.zst.new" "$STAGES/$1.tar.zst"
  echo "$GITHUB_SHA ${GITHUB_RUN_ID:-local}" > "$STAGES/$1.info"
  cp -f "$CHAIN" "$STAGES/$1.key"
  ls -l "$STAGES/$1.tar.zst"
}
restore_stage() {
  [[ -f $STAGES/$1.tar.zst ]] || { echo "no saved stage '$1' in $STAGES - run that stage first"; exit 1; }
  echo "sysroot from stage '$1' ($(cat "$STAGES/$1.info" 2>/dev/null))"
  rm -rf "$SYSROOT"
  bsdtar -xpf "$STAGES/$1.tar.zst" -C /
  cat "$STAGES/$1.key" > "$CHAIN" 2>/dev/null || echo "none-$RANDOM" > "$CHAIN"
}

# $RUN belongs to one workflow run: a re-run of failed jobs (same run id)
# keeps it and resumes, a new run starts it afresh
new_run() {
  [[ $(cat "$RUN/.run-id" 2>/dev/null) != "${GITHUB_RUN_ID:-local}" ]]
}
mark_run() { mkdir -p "$RUN"; echo "${GITHUB_RUN_ID:-local}" > "$RUN/.run-id"; }
