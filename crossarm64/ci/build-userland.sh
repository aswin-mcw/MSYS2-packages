#!/usr/bin/env bash
# CI stages 3, 5 and 7: cross-build one chain of the userland into the
# sysroot, then assemble the ARM64 root from it (crossarm64/30-mkroot.sh).
#
#   bash crossarm64/ci/build-userland.sh bash|ssh|mingit|tiers
#
#   bash    the bash chain of #6922, plus the tools the test suites call
#           (from a clean sysroot; starts the run's $RUN)
#   ssh     the ssh chain of #6922, plus OpenSSH's regress helpers
#   mingit  the rest of MinGit's usr/bin, then MinGit itself
#   tiers   the rest of Git for Windows' MSYS side: Tiers 1-5 (GnuPG,
#           Perl and its modules, Subversion, ...)
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

case ${1:?bash, ssh, mingit or tiers} in
bash)
  group "Start from the toolchain's sysroot"
  restore_sysroot
  if new_run; then
    rm -rf "$RUN"/{userland,logs,root,openssh-build,mingit,any,gfw-tests,results,gt-*,smoke-*}
  else
    echo "re-run of run ${GITHUB_RUN_ID:-local}: keeping the packages built so far"
  fi
  mark_run
  endgroup
  build_userland "$PR_CONF" libiconv gettext ncurses readline bash gmp coreutils
  build_userland "$HARNESS_CONF" mpfr gawk sed grep diffutils findutils hexdump
  ;;
ssh)
  group "Start from the bash stage"; restore_stage bash; endgroup
  build_userland "$PR_CONF" zlib openssl libxcrypt libcbor libfido2 libedit db sqlite heimdal
  pre=$(cat "$CHAIN")
  build_userland "$PR_CONF" openssh
  # The OpenSSH tests need openssh's build tree with the regress helpers built
  # in it.  A package staged from the cache or an earlier attempt comes
  # without one, and a src/ the checkout kept from an older run may not match:
  # use the tree only when openssh was built in this run (its log is in
  # $RUN/logs, which a new run starts empty), else the copy saved with the
  # same key, else build openssh again.
  group "OpenSSH regress helpers"
  SAVED=$STATE/openssh-build
  for attempt in 1 2; do
    key=$(cat "$CHAIN")
    B=$(ls -d "$REPO"/openssh/src/openssh-*/ 2>/dev/null | head -1 || true)
    if [[ -f $RUN/logs/openssh.log && -n $B ]]; then
      make -C "$B" regress-binaries regress-unit-binaries > "$RUN/logs/openssh-regress.log" 2>&1 ||
        { tail -30 "$RUN/logs/openssh-regress.log"; exit 1; }
      # the sk-dummy provider reads data from msys-2.0.dll without dllimport,
      # which does not work on ARM64 yet (crossarm64/README.md); disable those tests
      mv -f "$B/regress/misc/sk-dummy/sk-dummy.so" "$B/regress/misc/sk-dummy/sk-dummy.so.disabled" 2>/dev/null || true
      rm -rf "$RUN/openssh-build"; cp -a "$B" "$RUN/openssh-build"
      rm -rf "$SAVED" "$SAVED.key"; cp -a "$B" "$SAVED" && echo "$key" > "$SAVED.key"
      echo "regress helpers built; build tree saved for openssh ${key:0:12}"
      break
    elif [[ -d $RUN/openssh-build ]]; then
      echo "reusing $RUN/openssh-build from an earlier attempt of this run"; break
    elif [[ -d $SAVED && $(cat "$SAVED.key" 2>/dev/null) == "$key" ]]; then
      cp -a "$SAVED" "$RUN/openssh-build"
      echo "reusing the build tree saved for openssh ${key:0:12}"; break
    elif [[ $attempt == 1 ]]; then
      echo "no build tree for this openssh: building it again"
      rm -rf "$PKGCACHE/openssh"; rm -f "$RUN"/userland/openssh-[0-9]*-aarch64.pkg.tar.zst
      echo "$pre" > "$CHAIN"
      build_userland "$PR_CONF" openssh
    else
      echo "openssh was rebuilt but left no build tree"; exit 1
    fi
  done
  endgroup
  ;;
mingit)
  group "Start from the ssh stage"; restore_stage ssh; endgroup
  build_userland "$HARNESS_CONF" dash util-linux rebase
  ;;
tiers)
  group "Start from the mingit stage"; restore_stage mingit; endgroup
  # What Git for Windows ships on top of MinGit (Tiers 1-5), in the order the
  # 30 Nov 2026 rebuild used (from the PE imports), minus the three chains above.
  # Host .pc files and -devel packages the sysroot also provides leak into
  # these builds (gnutls found host brotli, subversion linked the x86_64
  # libsasl2): keep both out.
  export PKG_CONFIG_PATH=
  group "Remove host -devel packages that shadow the sysroot"
  leaky=$(pacman -Qq libsasl-devel libcurl-devel brotli-devel libunistring-devel 2>/dev/null || true)
  [[ -z $leaky ]] || pacman -Rdd --noconfirm $leaky
  endgroup
  build_userland "$HARNESS_CONF" bzip2 expat gzip libffi libtasn1 lz4 mintty npth patch \
    ssh-pageant which winpty zstd libunistring nettle unzip dos2unix gdbm libgpg-error \
    libidn2 p11-kit pcre pcre2 tar tig vim xz file gnutls less libassuan libgcrypt \
    libksba perl gnupg nano pinentry
  # Tier 2 extras and the XS Perl modules
  build_userland "$HARNESS_CONF" git-flow filesystem perl-clone perl-termreadkey \
    perl-html-parser perl-net-ssleay
  group "arch=any Perl modules (official MSYS2 packages)"
  rm -rf "$RUN/any"; mkdir -p "$RUN/any"
  pacman -Sw --noconfirm --nodeps --nodeps --cachedir "$RUN/any" \
    perl-authen-sasl perl-convert-binhex perl-encode-locale perl-error perl-file-listing \
    perl-html-tagset perl-http-cookiejar perl-http-cookies perl-http-daemon perl-http-date \
    perl-http-message perl-http-negotiate perl-io-html perl-io-socket-ssl perl-io-stringy \
    perl-json perl-libwww perl-lwp-mediatypes perl-mailtools perl-mime-tools perl-net-http \
    perl-net-smtp-ssl perl-timedate perl-try-tiny perl-uri perl-www-robotrules
  for p in "$RUN"/any/*-any.pkg.tar.zst; do
    bsdtar -xf "$p" -C "$SYSROOT" --exclude .PKGINFO --exclude .BUILDINFO --exclude .MTREE \
      --exclude .INSTALL --exclude .CHANGELOG
  done
  echo "staged $(ls "$RUN"/any/*-any.pkg.tar.zst | wc -l) packages"
  # what follows links against these: fold them into the chain key
  { cat "$CHAIN"; ls "$RUN"/any; } | sha256sum | cut -d' ' -f1 > "$CHAIN.new" && mv -f "$CHAIN.new" "$CHAIN"
  endgroup
  # Tier 5 (Subversion with the Perl bindings, for git svn) and libpsl
  build_userland "$HARNESS_CONF" apr apr-util serf cyrus-sasl subversion libpsl
  ;;
*) echo "unknown chain $1"; exit 2 ;;
esac

group "Save the sysroot of stage '$1'"
save_stage "$1"
endgroup

group "Assemble the ARM64 root"
powershell -NoProfile -File "$(cygpath -w "$REPO/crossarm64/ci/stop-root-processes.ps1")" -Root "$(cygpath -w "$ROOT")"
bash "$REPO/crossarm64/30-mkroot.sh" "$ROOT"
mkdir -p "$ROOT/ci"
cp -f "$REPO"/crossarm64/test/run-*-tests.sh "$REPO/crossarm64/test/ssh-test-setup.sh" "$ROOT/ci/"
if [[ -d $RUN/openssh-build ]]; then
  rm -rf "$ROOT/build/openssh"; mkdir -p "$ROOT/build"
  cp -a "$RUN/openssh-build" "$ROOT/build/openssh"
fi
endgroup

if [[ $1 == mingit ]]; then
  group "Assemble MinGit"
  ROOT=$ROOT CACHE=$STATE/cache bash "$REPO/crossarm64/50-mingit-proto1.sh" "$RUN/mingit"
  endgroup
fi
