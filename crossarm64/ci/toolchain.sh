#!/usr/bin/env bash
# CI stage 1: the cross toolchain and both runtime stages.
#
# Rebuilt only when one of the toolchain recipes (or the driver script)
# changed since the last successful build, or with FORCE_TOOLCHAIN=true.
#
# TOOLCHAIN_UPSTREAM=latest builds binutils, GCC and mingw-w64 from the head
# of their upstream branches instead of the commits the recipes pin, with our
# patches on top (crossarm64/ci/toolchain-upstream.sh): the copies of the
# recipes are re-pinned before the hash, so the toolchain is rebuilt exactly
# when upstream moved, and a patch that no longer applies stops the stage
# before anything is removed.  The default, pinned, builds what is committed.
# The recipes are built in $STATE/toolchain, not in the checkout, so the
# runtime build tree (which the winsup testsuite runs from, with absolute
# paths in its Makefiles) survives the next run's checkout.  Afterwards the
# sysroot is saved; every run's userland starts from that snapshot.
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

TC=$STATE/toolchain
NEXT=$STATE/toolchain.next
STAMP=$STATE/toolchain.sha256
UPSTREAM=${TOOLCHAIN_UPSTREAM:-pinned}
cd "$REPO"
recipes=(cross-msysarm64-* msys2-runtime-aarch64 msys2-runtime-aarch64-stage-2)

group "Copy the recipes"
rm -rf "$NEXT"; mkdir -p "$NEXT"
cp -a "${recipes[@]}" crossarm64 "$NEXT/"
endgroup
case $UPSTREAM in
pinned) ;;
latest) bash "$REPO/crossarm64/ci/toolchain-upstream.sh" pin "$NEXT" ;;
*) echo "TOOLCHAIN_UPSTREAM must be pinned or latest, not '$UPSTREAM'"; exit 2 ;;
esac

hash=$(cd "$NEXT" && find "${recipes[@]}" crossarm64/10-build-toolchain.sh -type f | LC_ALL=C sort |
       xargs sha256sum | sha256sum | cut -d' ' -f1)
echo "toolchain recipes ($UPSTREAM): $hash"

if [[ ${FORCE_TOOLCHAIN:-false} != true && -f $STAMP && $(cat "$STAMP") == "$hash" &&
      -f $SNAPSHOT && -d $TC/msys2-runtime-aarch64-stage-2/src ]]; then
  echo "unchanged since the last build: reusing the installed toolchain"
  rm -rf "$NEXT"
  exit 0
fi

# before anything is removed: the installed toolchain stays usable if not
[[ $UPSTREAM == pinned ]] || bash "$REPO/crossarm64/ci/toolchain-upstream.sh" check "$NEXT"
rm -f "$STAMP"

group "Remove the previous toolchain"
installed=$(pacman -Qq | grep -E '^cross-msysarm64-' || true)
[[ -z $installed ]] || pacman -Rdd --noconfirm $installed
rm -rf "$SYSROOT"
endgroup

group "Use the recipes in $TC"
rm -rf "$TC"; mv "$NEXT" "$TC"
endgroup

# 10-build-toolchain.sh prints one line per recipe; the logs go to the artifact
PKGDEST=$STATE/toolchain-pkgs bash "$TC/crossarm64/10-build-toolchain.sh"
mkdir -p "$RESULTS/logs"; cp -a "$STATE/toolchain-pkgs/logs/." "$RESULTS/logs/"

group "Save the sysroot"
bsdtar -cf "$SNAPSHOT" -C / "${SYSROOT#/}"
ls -l "$SNAPSHOT"
endgroup
echo "$hash" > "$STAMP"
