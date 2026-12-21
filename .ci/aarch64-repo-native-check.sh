#!/bin/bash
# Fork only: checks the fork's aarch64 pacman repository on a Windows ARM64
# machine.  Run from an x86_64 MSYS2 there (pacman, bsdtar and file run
# emulated); everything tested runs natively.
#
#   aarch64-repo-native-check.sh <root> <repo url>
#
#   1 installs every package of msys-aarch64 into a new <root> with pacman
#   2 adds the ARM64 runtime (msys-2.0.dll and the winsup tools) from
#     msys-aarch64-toolchain's cross-msysarm64-runtime
#   3 checks that every PE in the root is ARM64
#   4 runs smoke tests with the root's own bash, outside this MSYS2
# Writes <root>/check-results.txt; exits non-zero if anything failed.

set -uo pipefail
ROOT="$(realpath -m "${1:?usage: aarch64-repo-native-check.sh <root> <repo url>}")"
URL="${2:?usage: aarch64-repo-native-check.sh <root> <repo url>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${ROOT}.work"
fail() { echo "FAILED: $*"; exit 1; }

[[ $(uname -m) == x86_64 ]] || fail "run from an x86_64 MSYS2"
# Only ever remove a root this script made.
if [[ -e ${ROOT} ]]; then
    [[ -f ${ROOT}/.aarch64-repo-check ]] || fail "${ROOT} exists and was not made by this script"
    rm -rf "${ROOT}" || fail "cannot remove the old ${ROOT}"
fi
rm -rf "${WORK}"
mkdir -p "${ROOT}/var/lib/pacman" "${WORK}/cache" "${WORK}/db"
touch "${ROOT}/.aarch64-repo-check"

echo "=== 1 install msys-aarch64 into ${ROOT}"
printf '[options]\nArchitecture = aarch64\nSigLevel = Never\n[msys-aarch64]\nServer = %s\n' "${URL}" > "${WORK}/aarch64.conf"
P=(pacman --config "${WORK}/aarch64.conf" --root "${ROOT}" --dbpath "${ROOT}/var/lib/pacman"
   --cachedir "${WORK}/cache" --noconfirm --noprogressbar)
"${P[@]}" -Sy || fail "sync msys-aarch64"
readarray -t pkgs < <("${P[@]}" -Slq msys-aarch64)
echo "  ${#pkgs[@]} packages"
# --noscriptlet: install scripts run in the root later, not from x86_64.
# -dd: dependencies on packages this repository does not have yet (the perl
# modules, git) are reported below, not fatal here.
"${P[@]}" -S -dd --noscriptlet "${pkgs[@]}" > "${WORK}/install.log" 2>&1 \
    || { tail -20 "${WORK}/install.log"; fail "pacman -S into ${ROOT}"; }
pacman --root "${ROOT}" --dbpath "${ROOT}/var/lib/pacman" -Dk > "${WORK}/missing-deps.txt" 2>&1 || true

echo "=== 2 ARM64 runtime from msys-aarch64-toolchain"
printf '[options]\nSigLevel = Never\n[msys-aarch64-toolchain]\nServer = %s\n' "${URL}" > "${WORK}/toolchain.conf"
T=(pacman --config "${WORK}/toolchain.conf" --dbpath "${WORK}/db" --cachedir "${WORK}/cache" --noconfirm --noprogressbar)
"${T[@]}" -Sy >/dev/null && "${T[@]}" -Sw -dd cross-msysarm64-runtime >/dev/null || fail "download cross-msysarm64-runtime"
mkdir -p "${WORK}/rt"
bsdtar -xf "${WORK}"/cache/cross-msysarm64-runtime-[0-9]*.pkg.tar.zst -C "${WORK}/rt" usr/aarch64-pc-cygwin/bin usr/aarch64-pc-cygwin/libexec \
    || fail "unpack the runtime"
for f in "${WORK}"/rt/usr/aarch64-pc-cygwin/bin/*; do
    # The package also holds cross binutils' x86_64 tool copies; ARM64 only.
    [[ $(file -b "$f") != *ARM64* ]] || cp -f "$f" "${ROOT}/usr/bin/"
done
mkdir -p "${ROOT}/usr/libexec" && cp -f "${WORK}"/rt/usr/aarch64-pc-cygwin/libexec/* "${ROOT}/usr/libexec/"

# Known gap: there is no aarch64 gcc-libs package yet.  Packages built by the
# cross gcc import its runtime DLLs (cyggcc_s-seh-1.dll, cygstdc++-6.dll),
# which only the x86_64 cross-msysarm64-gcc package carries; take them from it.
"${T[@]}" -Sw -dd cross-msysarm64-gcc >/dev/null || fail "download cross-msysarm64-gcc"
mkdir -p "${WORK}/gcc"
bsdtar -xf "${WORK}"/cache/cross-msysarm64-gcc-[0-9]*.pkg.tar.zst -C "${WORK}/gcc" \
    --include '*.dll' usr/lib/gcc/aarch64-pc-cygwin || fail "unpack the gcc runtime DLLs"
gcc_dlls=()
while IFS= read -r -d '' f; do
    [[ $(file -b "$f") == *ARM64* ]] && cp -f "$f" "${ROOT}/usr/bin/" && gcc_dlls+=("$(basename "$f")")
done < <(find "${WORK}/gcc" -name '*.dll' -print0)
echo "  gcc runtime DLLs from the cross toolchain: ${gcc_dlls[*]}"

# What MSYS2's filesystem and install scripts would set up.
mkdir -p "${ROOT}"/{tmp,var/tmp,home,dev,etc}
[[ -f ${ROOT}/usr/bin/sh.exe ]] || cp -f "${ROOT}/usr/bin/bash.exe" "${ROOT}/usr/bin/sh.exe"
[[ -f ${ROOT}/usr/bin/awk.exe || ! -f ${ROOT}/usr/bin/gawk.exe ]] || cp -f "${ROOT}/usr/bin/gawk.exe" "${ROOT}/usr/bin/awk.exe"
[[ -d ${ROOT}/usr/share/zoneinfo ]] || cp -a /usr/share/zoneinfo "${ROOT}/usr/share/"
printf 'none / cygdrive binary,posix=0,noacl,user 0 0\n' > "${ROOT}/etc/fstab"

echo "=== 3 PE architecture"
: > "${WORK}/pe.txt"
while IFS= read -r -d '' f; do
    printf '%s: %s\n' "${f#"${ROOT}"/}" "$(file -b "$f")" >> "${WORK}/pe.txt"
done < <(find "${ROOT}/usr" -type f \( -iname '*.exe' -o -iname '*.dll' \) -print0)
npe=$(wc -l < "${WORK}/pe.txt")
x86=$(grep -vc 'ARM64' "${WORK}/pe.txt" || true)
arm=$(grep -c 'ARM64' "${WORK}/pe.txt" || true)
echo "  ${npe} PE files: ${arm} ARM64, ${x86} other"

echo "=== 4 smoke tests (native)"
cp -f "${HERE}/aarch64-repo-smoke.sh" "${ROOT}/smoke.sh"
printf '@echo off\r\nset "PATH=%%~dp0usr\\bin;%%SystemRoot%%\\system32;%%SystemRoot%%"\r\nset MSYSTEM=MSYS\r\nset "HOME=%%~dp0home"\r\n"%%~dp0usr\\bin\\bash.exe" /smoke.sh\r\n' > "${ROOT}/smoke.cmd"
# Full path: a runner service's cmd.exe may not search the current directory.
smoke_cmd="$(cygpath -w "${ROOT}/smoke.cmd")"
(cd "${ROOT}" && MSYS2_ARG_CONV_EXCL="*" "$(cygpath -u "${SYSTEMROOT}")/System32/cmd.exe" /c "${smoke_cmd}") > "${WORK}/smoke.txt" 2>&1
cat "${WORK}/smoke.txt"

{
    echo "aarch64 repository check: ${URL}"
    echo "packages installed: ${#pkgs[@]}"
    echo "PE files: ${npe} (ARM64 ${arm}, other ${x86})"
    echo "known gap, no aarch64 gcc-libs package: copied from cross-msysarm64-gcc: ${gcc_dlls[*]}"
    echo "dependencies not in the repository yet (missing -> needed by):"
    sed -n "s/^error: missing '\(.*\)' dependency for '\(.*\)'$/\1 \2/p" "${WORK}/missing-deps.txt" \
        | awk '{n[$1]=n[$1] " " $2} END {for (d in n) print "  " d " ->" n[d]}' | sort
    grep -E '^(PASS|FAIL)' "${WORK}/smoke.txt"
} > "${ROOT}/check-results.txt"
cp -f "${WORK}/pe.txt" "${WORK}/install.log" "${ROOT}/" 2>/dev/null

nfail=$(grep -c '^FAIL' "${WORK}/smoke.txt" || true)
npass=$(grep -c '^PASS' "${WORK}/smoke.txt" || true)
echo "=== result: ${npass} passed, ${nfail} failed; non-ARM64 PEs: ${x86}"
[[ ${x86} -eq 0 && ${nfail} -eq 0 && ${npass} -gt 0 ]]
