#!/usr/bin/env bash
# Move the toolchain recipes to the newest upstream sources, for the CI's
# toolchain stage (crossarm64/ci/toolchain.sh, TOOLCHAIN_UPSTREAM=latest).
#
#   bash crossarm64/ci/toolchain-upstream.sh pin   DIR
#   bash crossarm64/ci/toolchain-upstream.sh check DIR
#
# DIR holds copies of the recipes; the checkout is never changed.
#
#   pin    fetches each upstream into makepkg's own clone of it ($SRCDEST/<name>,
#          the same bare mirror the recipes build from) and points the recipes'
#          _upstream_commit at the head of its branch, with pkgver following
#          upstream's version.  Writes $OUT/upstream.txt and $OUT/pins.patch
#          (the change to the PKGBUILDs, to commit once a run with it is green).
#   check  applies each recipe's patches to its new commit, the way its
#          prepare() does.  A patch upstream already has (it applies in
#          reverse) is dropped from DIR and listed in $OUT/dropped-patches.sh;
#          the first patch that neither applies nor is upstream is named and
#          the check fails, so a stale patch stops the stage in minutes rather
#          than hours into the build.  Exits 1 if any recipe fails.
#
# TOOLCHAIN_UPSTREAMS picks the upstreams (default: all of them below).  The
# MSYS2 runtime (msys2-runtime*, cross-msysarm64-runtime-devel) is not here:
# it follows msys2/msys2-runtime's releases, and its port is our own series.
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

MODE=${1:?pin or check}
DIR=$(cd "${2:?recipe directory}" && pwd)
OUT=$RESULTS/toolchain-upstream
mkdir -p "$OUT"

# name (makepkg's source name, so its clone in $SRCDEST) | URL | branch | recipes
UPSTREAMS=(
  "binutils|https://sourceware.org/git/binutils-gdb.git|master|cross-msysarm64-binutils"
  "gcc|https://gcc.gnu.org/git/gcc.git|master|cross-msysarm64-gcc-stage1 cross-msysarm64-gcc"
  "mingw-w64|https://github.com/mingw-w64/mingw-w64.git|master|cross-msysarm64-w32api-headers cross-msysarm64-w32api-runtime"
)
WANT=" ${TOOLCHAIN_UPSTREAMS:-binutils gcc mingw-w64} "

pin_of() { sed -n 's/^_upstream_commit=//p' "$1/PKGBUILD"; }

# the upstream version at commit $2 of mirror $1, for pkgver
version_of() {
  case $3 in
  gcc)      git -C "$1" show "$2:gcc/BASE-VER" ;;
  binutils) git -C "$1" show "$2:bfd/version.m4" | sed -n 's/.*BFD_VERSION\], \[\([^]]*\)\].*/\1/p' ;;
  *)        : ;;   # mingw-w64: keep the recipe's pkgver
  esac
}

# The patches of recipe $1, in the order its prepare() applies them, as
# "method file": the woarm64-* series (globbed, so one upstream already has
# can be dropped), then the fixed ones it names.
patches_of() {
  local r=$1 p m
  case $r in
  cross-msysarm64-binutils) m=patch ;;
  cross-msysarm64-gcc-stage1|cross-msysarm64-gcc) m=git-ws ;;
  cross-msysarm64-w32api-headers|cross-msysarm64-w32api-runtime) m=git ;;
  *) echo "no patch method for $r" >&2; return 1 ;;
  esac
  for p in "$DIR/$r"/woarm64-*.patch; do echo "$m $p"; done
  if [[ $m == git-ws ]]; then
    for p in 0012-Handle-spaces-in-path-for-default-manifest.patch              0014-gcc-9-branch-clone_function_name_1-Retain-any-stdcall-suffix.patch              0020-libgomp-Don-t-hard-code-MS-printf-attributes.patch; do echo "fixed-ws $DIR/$r/$p"; done
    [[ $r == cross-msysarm64-gcc-stage1 ]] || echo "fixed-ws $DIR/$r/9997-msys-libtool-shared.patch"
    echo "fixed-ws $DIR/$r/9999-msys-macro.patch"
  fi
}

# try patch $2 with method $1 in the current directory: applies, upstream
# (it reverse-applies: upstream has it already) or fails
try_patch() {
  case $1 in
  patch)
    if patch -Nsp1 --dry-run -i "$2" >/dev/null 2>&1; then patch -Nbp1 -i "$2" >/dev/null && echo applies
    elif patch -Rsfp1 --dry-run -i "$2" >/dev/null 2>&1; then echo upstream
    else patch -Np1 --dry-run -i "$2" 2>&1 | sed 's/^/    /' >&2; echo fails; fi ;;
  git|git-ws|fixed-ws)
    local ws=(); [[ $1 == git ]] || ws=(--whitespace=fix)
    if git apply "${ws[@]}" --check "$2" 2>/dev/null; then git apply "${ws[@]}" "$2" 2>/dev/null && echo applies
    elif git apply "${ws[@]}" -R --check "$2" 2>/dev/null; then echo upstream
    else git apply "${ws[@]}" --check "$2" 2>&1 | sed 's/^/    /' >&2; echo fails; fi ;;
  esac
}

case $MODE in
pin)
  : > "$OUT/upstream.txt"
  for u in "${UPSTREAMS[@]}"; do
    IFS='|' read -r name url branch recipes <<< "$u"
    [[ $WANT == *" $name "* ]] || continue
    m=$SRCDEST/$name
    group "Fetch $name ($url $branch)"
    if [[ -d $m ]]; then git -C "$m" fetch --prune origin
    else git clone --mirror "$url" "$m"; fi
    new=$(git -C "$m" rev-parse --verify "refs/heads/$branch^{commit}")
    ver=$(version_of "$m" "$new" "$name")
    for r in $recipes; do
      old=$(pin_of "$DIR/$r")
      n=$(git -C "$m" rev-list --count "$old..$new" 2>/dev/null || echo "?")
      sed -i "s/^_upstream_commit=.*/_upstream_commit=$new/" "$DIR/$r/PKGBUILD"
      if [[ -n $ver ]]; then
        case $r in
        cross-msysarm64-gcc-stage1)
          sed -i -e "s/^_realver=.*/_realver=$ver/" -e "s/^pkgver=.*/pkgver=${ver}dev/" "$DIR/$r/PKGBUILD" ;;
        *) sed -i "s/^pkgver=.*/pkgver=$ver/" "$DIR/$r/PKGBUILD" ;;
        esac
      fi
      printf '%-34s %s -> %s  %s commits  %s\n' "$r" "${old:0:12}" "${new:0:12}" "$n" \
        "$(git -C "$m" log -1 --format='%cs %s' "$new" | cut -c1-70)" | tee -a "$OUT/upstream.txt"
    done
    endgroup
  done
  # what the recipes would need to be committed as (relative to the checkout)
  ( cd "$DIR" && for d in cross-msysarm64-*; do
      diff -u --label "a/$d/PKGBUILD" --label "b/$d/PKGBUILD" "$REPO/$d/PKGBUILD" "$d/PKGBUILD" || true
    done ) > "$OUT/pins.patch"
  if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
    { echo "### Toolchain upstreams"; echo '```'; cat "$OUT/upstream.txt"; echo '```'; } >> "$GITHUB_STEP_SUMMARY"
  fi
  ;;
check)
  fail=0
  : > "$OUT/patch-check.txt"
  for u in "${UPSTREAMS[@]}"; do
    IFS='|' read -r name url branch recipes <<< "$u"
    [[ $WANT == *" $name "* ]] || continue
    m=$SRCDEST/$name
    wt=$STATE/upstream-check/$name
    # one checkout per upstream (both GCC recipes pin the same commit), reset
    # between recipes
    git -C "$m" worktree remove --force "$wt" 2>/dev/null || true
    rm -rf "$wt"; git -C "$m" worktree prune
    for r in $recipes; do
      group "Do $r's patches apply on $name $(pin_of "$DIR/$r" | cut -c1-12)?"
      if [[ -d $wt ]]; then
        git -C "$wt" checkout -q --detach --force "$(pin_of "$DIR/$r")" && git -C "$wt" clean -qfdx
      else
        git -C "$m" worktree add --detach --quiet "$wt" "$(pin_of "$DIR/$r")"
      fi
      [[ $r != cross-msysarm64-gcc-stage1 ]] || rm -f "$wt/libgomp/config/cygwin/plugin-suffix.h"
      ok=1; : > "$OUT/patch-check-$r.log"
      while read -r how p; do
        res=$(cd "$wt" && try_patch "$how" "$p" 2>>"$OUT/patch-check-$r.log")
        case $res in
        applies) ;;
        upstream)
          if [[ $how == fixed-ws ]]; then
            echo "FAIL  $r: $(basename "$p") is upstream now; drop it from prepare()" | tee -a "$OUT/patch-check.txt"
            ok=0; break
          fi
          # the recipe globs its series: dropping the file drops the patch
          rm -f "$p"
          echo "drop  $r: $(basename "$p") (upstream has it)" | tee -a "$OUT/patch-check.txt" ;;
        *)
          echo "FAIL  $r: $(basename "$p") no longer applies and needs rebasing" | tee -a "$OUT/patch-check.txt"
          tail -15 "$OUT/patch-check-$r.log"
          ok=0; break ;;
        esac
      done < <(patches_of "$r")
      if [[ $ok == 1 ]]; then echo "ok    $r" | tee -a "$OUT/patch-check.txt"; else fail=1; fi
      endgroup
    done
    git -C "$m" worktree remove --force "$wt" 2>/dev/null || true
    rm -rf "$wt"; git -C "$m" worktree prune
  done
  # the patches to git rm with pins.patch, once a run on the new upstreams passed
  { grep '^drop' "$OUT/patch-check.txt" || true; } |
    sed 's#^drop  \([^:]*\): \([^ ]*\).*#git rm \1/\2#' > "$OUT/dropped-patches.sh"
  if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
    { echo "### Our patches on the new upstreams"; echo '```'; cat "$OUT/patch-check.txt"; echo '```'; } >> "$GITHUB_STEP_SUMMARY"
  fi
  exit $fail
  ;;
*) echo "unknown mode $MODE"; exit 2 ;;
esac
