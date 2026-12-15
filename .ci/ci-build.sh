#!/bin/bash

set -eo pipefail

# AppVeyor and Drone Continuous Integration for MSYS2
# Author: Renato Silva <br.renatosilva@gmail.com>
# Author: Qian Hong <fracting@gmail.com>

DIR="$( cd "$( dirname "$0" )" && pwd )"

# Configure
mkdir artifacts
git remote add upstream 'https://github.com/MSYS2/MSYS2-packages'
git fetch --quiet upstream

pacman --noconfirm -Fy

# Enable colors
normal=$(tput sgr0 2>/dev/null || true)
red=$(tput setaf 1 2>/dev/null || true)
green=$(tput setaf 2 2>/dev/null || true)
cyan=$(tput setaf 6 2>/dev/null || true)

# Basic status function
_status() {
    local type="${1}"
    local status="${package:+${package}: }${2}"
    local items=("${@:3}")
    case "${type}" in
        failure) local -n nameref_color='red';   title='[MSYS2 CI] FAILURE:' ;;
        success) local -n nameref_color='green'; title='[MSYS2 CI] SUCCESS:' ;;
        message) local -n nameref_color='cyan';  title='[MSYS2 CI]'
    esac
    # format-string safety
    printf '\n%s%s%s %s\n\n' "${nameref_color}" "${title}" "${normal}" "${status}"
    # if an array has an empty element, it will print nothing after it
    if [ "${#items[@]}" -gt 0 ]; then
        printf '\t%s\n' "${items[@]}"
    fi
}

# Run command with status
execute(){
    local status="${1}"
    local command="${2}"
    local arguments=("${@:3}")
    cd "${package:-.}"
    message "${status}"
    if [[ "${command}" != *:* ]]
        then "${command}" "${arguments[@]}"
        else "${command%%:*}" | "${command#*:}" "${arguments[@]}"
    fi || failure "${status} failed"
    cd - > /dev/null
}

# Get changed packages in correct build order
list_packages() {
    # readarray doesn't work with a plain pipe
    # The order comes from the native dependencies. With MSYS2_ARM64_CROSS set
    # some recipes build fewer packages (gettext only libintl), so dependencies
    # such as bash's on gettext-devel would no longer be found.
    readarray -t packages < <(env -u MSYS2_ARM64_CROSS "$DIR/ci-get-build-order.py")

    # readarray returns its own exit status, if ci-get-build-order.py crashes
    # and outputs nothing, list_packages still succeeds and reports "no changes"
    # code below propagates exit status of the most recent process substitution ($! is a PID)
    wait "$!"
}

pkgver_from_metadata() {
    local version
    version="$(sed -n 's/^Version[[:space:]]*:[[:space:]]*//p')"
    version="${version%-*}"
    # escape all metacharacters
    printf '%s\n' "${version#*~}" | sed 's/[][\.^$*|]/\\&/g'
}

# Status functions
failure() { local status="${1}"; local items=("${@:2}"); _status failure "${status}." "${items[@]}"; exit 1; }
success() { local status="${1}"; local items=("${@:2}"); _status success "${status}." "${items[@]}"; exit 0; }
message() { local status="${1}"; local items=("${@:2}"); _status message "${status}"  "${items[@]}"; }

# Detect
list_packages || failure 'Could not detect changed files'
message 'Processing changes'

[ "${#packages[@]}" -eq 0 ] && success 'No changes in package recipes'

# Cross-building for aarch64-pc-cygwin (MSYS2_ARM64_CROSS=1). The cross
# toolchain is not in the repository yet, so the changed toolchain packages are
# built and installed first; then every changed package that lists aarch64 in
# arch=() is cross-built and installed into the toolchain sysroot, where the
# packages after it find its headers and libraries.
declare -a cross_packages=()
if [[ -n ${MSYS2_ARM64_CROSS:-} ]]; then
    declare -a toolchain_packages=()
    for package in "${packages[@]}"; do
        case "${package}" in
            cross-msysarm64-*|msys2-runtime-aarch64*)
                toolchain_packages+=("${package}") ;;
            *)
                readarray -t arch < <(set +eo pipefail; arch=(); . "${package}/PKGBUILD"; printf '%s\n' "${arch[@]}")
                [[ " ${arch[*]} " == *" aarch64 "* ]] && cross_packages+=("${package}") ;;
        esac
    done
    packages=("${toolchain_packages[@]}")
    message 'Toolchain packages' "${packages[@]}"
    message 'Packages to cross-build for aarch64' "${cross_packages[@]}"
    unset package toolchain_packages arch
fi

# Build
message 'Building packages' "${packages[@]}"

message 'Adding an empty local repository'
repo-add "$PWD/artifacts/ci.db.tar.gz"
sed -i '1s|^|[ci]\nServer = file://'"$PWD"'/artifacts/\nSigLevel = Never\n|' /etc/pacman.conf

# Fork testing: CI_SEED_DIR holds the packages of an earlier green run (the
# cross toolchain and aarch64 builds of the packages below CI_BASE_REF), so
# only the packages above CI_BASE_REF are built.  The seed toolchain goes into
# the [ci] repository; the seed aarch64 packages go into the sysroot below.
declare -a seed_aarch64=()
if [[ -n ${CI_SEED_DIR:-} && ${#cross_packages[@]} -gt 0 ]]; then
    seed_dir="$(cygpath -u "${CI_SEED_DIR}")"
    message 'Seeding from' "${seed_dir}"
    cp "${seed_dir}"/cross-msysarm64-*-x86_64.pkg.tar.* artifacts/
    repo-add "$PWD/artifacts/ci.db.tar.gz" "$PWD"/artifacts/cross-msysarm64-*.pkg.tar.*
    readarray -t seed_aarch64 < <(ls "${seed_dir}"/*-aarch64.pkg.tar.*)
fi
pacman -Sy

# Remove git and python
pacman -R --recursive --unneeded --noconfirm --noprogressbar git python

# Enable linting
export MAKEPKG_LINT_PKGBUILD=1

# cross-msysarm64-gcc and cross-msysarm64-gcc-stage1 pull the same gcc commit,
# and a bare clone of it costs ~25-30 minutes on a runner; share the download
# between those two only.  Every other package keeps makepkg's default
# per-package source directory.
gcc_srccache="${PWD}/.srccache"

message 'Building packages'
for package in "${packages[@]}"; do
    echo "::group::[build] ${package}"
    case "${package}" in
        cross-msysarm64-gcc-stage1|cross-msysarm64-gcc)
            export SRCDEST="${gcc_srccache}"
            mkdir -p "${SRCDEST}" ;;
        *)
            unset SRCDEST ;;
    esac
    execute 'Clear cache' pacman -Scc --noconfirm
    execute 'Fetch keys' "$DIR/fetch-validpgpkeys.sh"
    rm -rf B && cp -r "${package}" B && cd B
    message 'Building binary'
    makepkg --noconfirm --noprogressbar --nocheck --syncdeps --rmdeps --cleanbuild || failure 'Building binary failed'
    cd - > /dev/null
    repo-add "$PWD/artifacts/ci.db.tar.gz" "$PWD/B"/*.pkg.tar.*
    pacman -Sy
    cp "$PWD/B"/*.pkg.tar.* "$PWD/artifacts"
    echo "::endgroup::"

    cd B
    for pkg in *.pkg.tar.*; do
        # skip signatures as they cannot be build
        [[ "$pkg" == *.sig ]] && continue

        pkgname="$(echo "$pkg" | rev | cut -d- -f4- | rev)"
        skip_install=0
        grep -qFx "${package}" "$DIR/ci-dont-install-list.txt" && skip_install=1

        echo "::group::[install] ${pkgname}"
        [ "${skip_install}" -eq 1 ] || pacman --noprogressbar --upgrade --noconfirm "$pkg"
        echo "::endgroup::"

        echo "::group::[meta-diff] ${pkgname}"
        message "Package info diff for ${pkgname}"
        diff -Nur <(pacman -Si ${MSYSTEM,,}/"${pkgname}" | sed '/Download Size/d') <(pacman -Qip "${pkg}" | sed '/Compressed Size/d') || true
        echo "::endgroup::"

        echo "::group::[file-diff] ${pkgname}"
        message "File listing diff for ${pkgname}"
        old_pkgver="$(pacman -Si ${MSYSTEM,,}/"${pkgname}" | pkgver_from_metadata || true)"
        new_pkgver="$(pacman -Qip "${pkg}" | pkgver_from_metadata || true)"
        diff -Nur \
            <(pacman -Fl ${MSYSTEM,,}/"${pkgname}" | sed -e 's|^[^ ]* |/|' ${old_pkgver:+-e "s|${old_pkgver}|PKGVER|g"} | sort) \
            <(pacman -Qlp "${pkg}" | sed -e 's|^[^ ]* ||' ${new_pkgver:+-e "s|${new_pkgver}|PKGVER|g"} | sort) || true
        echo "::endgroup::"

        echo "::group::[runtime-dependencies] ${pkgname}"
        if [ "${skip_install}" -eq 0 ]; then
            message "Runtime dependencies for ${pkgname}"
            readarray -t binaries < <(pacman -Ql "${pkgname}" | sed -e 's|^[^ ]* ||' | grep -E "${MINGW_PREFIX}/.+\.(dll|exe|pyd)$")
            if [ "${#binaries[@]}" -ne 0 ]; then
                for binary in "${binaries[@]}"; do
                    echo "${binary}:"
                    ntldd -M "${binary}" | grep -iv "ext-ms\|api-ms\|Windows\|HvsiFileTrust\|wpaxholder\|ngcrecovery\|AzureAttest\|PdmUtilities\|WTDSENSOR\|wtdccm\|SAMSRV\|LSASRV\|EDPCSP\|policymanagerprecheck\|dmenterprisediagnostics\|EFSCORE\|FVESKYBACKUP\|DeclaredConfiguration" || true
                done
                message "DLL bases for ${pkgname}"
                rebase -i "${binaries[@]}" | GREP_COLORS="mt=1;35" grep --color=always "msys-.*\|" \
                    || echo "        None"
            fi
        fi
        echo "::endgroup::"

        echo "::group::[uninstall] ${pkgname}"
        message "Uninstalling $pkgname"
        [ "${skip_install}" -eq 1 ] || pacman -R --recursive --unneeded --noconfirm --noprogressbar "$pkgname"
        echo "::endgroup::"
    done
    cd - > /dev/null

    rm -rf B
    unset package
done

if [[ ${#cross_packages[@]} -gt 0 ]]; then
    message 'Installing the aarch64 cross toolchain'
    pacman -S --needed --noconfirm --noprogressbar \
        cross-msysarm64-binutils cross-msysarm64-gcc cross-msysarm64-runtime \
        cross-msysarm64-runtime-devel cross-msysarm64-w32api-headers \
        cross-msysarm64-w32api-runtime cross-msysarm64-windows-default-manifest

    # The sysroot gets its own pacman database. --noscriptlet: install scripts
    # would run aarch64 programs. --nodeps: aarch64 dependencies can't be
    # resolved from a repository yet; the build order takes care of them.
    sysroot=/usr/aarch64-pc-cygwin
    mkdir -p "${sysroot}/var/lib/pacman" "${sysroot}/var/cache/pacman/pkg"
    sysroot_pacman=(pacman --root "${sysroot}" --dbpath "${sysroot}/var/lib/pacman"
                    --cachedir "${sysroot}/var/cache/pacman/pkg" --arch aarch64
                    --noconfirm --noprogressbar)

    if [[ ${#seed_aarch64[@]} -gt 0 ]]; then
        "${sysroot_pacman[@]}" -U --noscriptlet --nodeps --nodeps "${seed_aarch64[@]}"             || failure "Seeding ${sysroot} failed"
    fi

    for package in "${cross_packages[@]}"; do
        # Fork testing: packages that cannot cross-build on x64 (the Perl XS
        # modules run the target perl.exe).
        if [[ " ${CI_CROSS_SKIP:-} " == *" ${package} "* ]]; then
            message "Skipping cross-build of ${package} (CI_CROSS_SKIP)"
            continue
        fi
        echo "::group::[cross-build] ${package}"
        execute 'Clear cache' pacman -Scc --noconfirm
        execute 'Fetch keys' "$DIR/fetch-validpgpkeys.sh"
        execute 'Building aarch64 binary' makepkg --config "$DIR/../pacman/makepkg_aarch64_cross.conf" --noconfirm --noprogressbar --nocheck --syncdeps --rmdeps --cleanbuild
        cp $PWD/$package/*.pkg.tar.* $PWD/artifacts
        echo "::endgroup::"

        echo "::group::[sysroot-install] ${package}"
        "${sysroot_pacman[@]}" -U --noscriptlet --nodeps --nodeps $PWD/$package/*.pkg.tar.* \
            || failure "Installing into ${sysroot} failed"
        echo "::endgroup::"

        rm -f "${package}"/*.pkg.tar.*
        unset package
    done
fi
success 'All packages built successfully'
