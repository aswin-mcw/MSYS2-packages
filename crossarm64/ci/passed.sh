#!/usr/bin/env bash
# Skip a test suite whose inputs have not changed since it last passed.
#
#   bash crossarm64/ci/passed.sh check  <suite> <stage> <results dir> [extra]...
#   bash crossarm64/ci/passed.sh record <suite> <results dir>
#
# The key of a suite covers the sysroot it tests (the chain key saved with
# <stage>, or the toolchain's for <stage> = toolchain), the harness
# (crossarm64 without its docs) and this workflow, and any extra inputs
# (test selection, GfW release).  "check" writes skip=true|false to
# $GITHUB_OUTPUT; on a skip it puts the results of the passing run back in
# <results dir>, for the steps and jobs that read them.  "record" (after the
# suite passed) saves the key and the results.  NO_CACHE=true never skips.
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

PASSED=$STATE/passed
out=${GITHUB_OUTPUT:-/dev/null}
cmd=${1:?check or record}; suite=${2:?suite}

case $cmd in
check)
  stage=${3:?stage}; dir=${4:?results dir}; shift 4
  if [[ $stage == toolchain ]]; then sysroot=$(cat "$TOOLCHAIN_STAMP" 2>/dev/null || true)
  else sysroot=$(cat "$STAGES/$stage.key" 2>/dev/null || true); fi
  harness=$(cd "$REPO" && find crossarm64 -type f ! -name '*.md' -print0 | LC_ALL=C sort -z |
            xargs -0 sha256sum | cat - .github/workflows/arm64-selfhosted.yml | sha256sum | cut -d' ' -f1)
  key=$(printf '%s\n' "$suite" "$sysroot" "$harness" "$@" | sha256sum | cut -d' ' -f1)
  mkdir -p "$RUN"; echo "$key" > "$RUN/.pending-$suite"
  if [[ -n $sysroot && ${NO_CACHE:-false} != true && -d $PASSED/$suite/results &&
        $(cat "$PASSED/$suite/key" 2>/dev/null) == "$key" ]]; then
    echo "$suite: nothing it tests has changed since run $(cat "$PASSED/$suite/run" 2>/dev/null), which passed: skipping"
    echo "::notice::$suite: unchanged since run $(cat "$PASSED/$suite/run" 2>/dev/null), which passed; not run again"
    rm -rf "$dir"; mkdir -p "$(dirname "$dir")"; cp -a "$PASSED/$suite/results" "$dir"
    echo skip=true >> "$out"
  else
    echo "$suite: inputs changed (or never passed): running"
    echo skip=false >> "$out"
  fi
  ;;
record)
  dir=${3:?results dir}
  [[ -f $RUN/.pending-$suite ]] || { echo "no pending key for $suite"; exit 0; }
  rm -rf "$PASSED/$suite"; mkdir -p "$PASSED/$suite"
  cp -a "$dir" "$PASSED/$suite/results"
  cp -f "$RUN/.pending-$suite" "$PASSED/$suite/key"
  echo "${GITHUB_RUN_ID:-local}" > "$PASSED/$suite/run"
  echo "$suite passed: recorded $(cat "$PASSED/$suite/key")"
  ;;
*) echo "unknown command $cmd"; exit 2 ;;
esac
