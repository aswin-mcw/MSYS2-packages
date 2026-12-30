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

# Reads a recipe as the aarch64 cross build sees it; prints its first pkgname
# and its full version (MSYS2 pacman writes the epoch as 1~, not 1:).
recipe_version() {
    (set +eo pipefail; MSYS2_ARM64_CROSS=1; CARCH=aarch64
     . "${1}/PKGBUILD" >/dev/null 2>&1
     printf '%s %s\n' "${pkgname[0]}" "${epoch:+${epoch}~}${pkgver}-${pkgrel}")
}

# in_repo <recipe> <pacman command...> <repo>: succeeds if <repo> already has
# the recipe's current version.
in_repo() {
    local recipe="${1}" repo="${!#}" name version have
    local -a cmd=("${@:2:$#-2}")
    read -r name version < <(recipe_version "${recipe}")
    have="$("${cmd[@]}" -Si "${repo}/${name}" 2>/dev/null | sed -n 's/^Version *: *//p')"
    [[ -n ${have} && ${have} == "${version}" ]] || return 1
    message "${recipe}: ${version} is already in ${repo}" >&2
}

# sysroot_deps <recipe>: installs into the sysroot the recipe's depends and
# makedepends that the msys-aarch64 repository has, with their dependencies.
# Packages already in the sysroot (built earlier in this run) are kept.
sysroot_deps() {
    local -a queue want=()
    local -A seen=()
    local dep name
    readarray -t queue < <(set +eo pipefail; MSYS2_ARM64_CROSS=1; CARCH=aarch64
        depends=(); makedepends=(); . "${1}/PKGBUILD" >/dev/null 2>&1
        printf '%s\n' "${depends[@]}" "${makedepends[@]}" | sed 's/[<>=:].*//')
    while [[ ${#queue[@]} -gt 0 ]]; do
        dep="${queue[0]}"; queue=("${queue[@]:1}")
        [[ -z ${dep} || -n ${seen[${dep}]:-} ]] && continue
        seen[${dep}]=1
        # Resolves provides (sh -> bash); not in the repository: a host tool.
        name="$("${sysroot_pacman[@]}" -Sddp --print-format '%n' "${dep}" 2>/dev/null | head -1)" || true
        [[ -z ${name} ]] && continue
        "${sysroot_query[@]}" -Q "${name}" >/dev/null 2>&1 && continue
        want+=("${name}")
        readarray -t -O "${#queue[@]}" queue < <("${sysroot_pacman[@]}" -Si "msys-aarch64/${name}" 2>/dev/null \
            | sed -n 's/^Depends On *: *//p' | tr ' ' '\n' | sed 's/[<>=:].*//; /^None$/d; /^$/d')
    done
    [[ ${#want[@]} -eq 0 ]] && return 0
    message "Installing into ${sysroot} from msys-aarch64" "${want[@]}"
    # --overwrite: the msys-2.0.dll and fstab put into the sysroot with the
    # cross toolchain, if msys2-runtime or filesystem is one of them.
    "${sysroot_pacman[@]}" -S --needed --asdeps --noscriptlet --nodeps --nodeps \
        --overwrite 'usr/bin/msys-2.0.dll' --overwrite 'etc/fstab' "${want[@]}"
}

# Detect
list_packages || failure 'Could not detect changed files'
message 'Processing changes'

[ "${#packages[@]}" -eq 0 ] && success 'No changes in package recipes'

# Native builds skip recipes that are only for aarch64 (gcc-libs-aarch64).
if [[ -z ${MSYS2_ARM64_CROSS:-} ]]; then
    packages=($(for package in "${packages[@]}"; do
        readarray -t arch < <(set +eo pipefail; arch=(); . "${package}/PKGBUILD"; printf '%s\n' "${arch[@]}")
        [[ " ${arch[*]} " == *" aarch64 "* && " ${arch[*]} " != *" ${CARCH:-$(uname -m)} "* && " ${arch[*]} " != *" any "* ]] \
            && message "Skipping ${package}: aarch64 only" >&2 || echo "${package}"
    done))
    unset package arch
    [ "${#packages[@]}" -eq 0 ] && success 'No changes in package recipes for this architecture'
fi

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
    unset package toolchain_packages arch

    # The sysroot gets its own pacman configuration and database.
    sysroot=/usr/aarch64-pc-cygwin
    sysroot_conf="$PWD/pacman-aarch64.conf"
    mkdir -p "${sysroot}/var/lib/pacman" "${sysroot}/var/cache/pacman/pkg"
    printf '[options]\nArchitecture = aarch64\nSigLevel = Never\n' > "${sysroot_conf}"
    sysroot_query=(pacman --config "${sysroot_conf}" --root "${sysroot}"
                   --dbpath "${sysroot}/var/lib/pacman")
    sysroot_pacman=("${sysroot_query[@]}" --cachedir "${sysroot}/var/cache/pacman/pkg"
                    --noconfirm --noprogressbar)

    # CI_AARCH64_REPO_URL: a pacman repository of earlier aarch64 builds
    # (msys-aarch64.db: aarch64 packages for the sysroot) and of the cross
    # toolchain (msys-aarch64-toolchain.db: x86_64 packages for the host).
    # Recipes whose version is already there are not built again, and the
    # sysroot dependencies of the others are installed from it.
    if [[ -n ${CI_AARCH64_REPO_URL:-} ]]; then
        message 'Using the aarch64 repository' "${CI_AARCH64_REPO_URL}"
        printf '\n[msys-aarch64-toolchain]\nServer = %s\nSigLevel = Never\n' \
            "${CI_AARCH64_REPO_URL}" >> /etc/pacman.conf
        printf '\n[msys-aarch64]\nServer = %s\n' "${CI_AARCH64_REPO_URL}" >> "${sysroot_conf}"
        pacman -Sy --noconfirm || failure 'Syncing msys-aarch64-toolchain failed'
        "${sysroot_pacman[@]}" -Sy || failure 'Syncing msys-aarch64 failed'

        packages=($(for package in "${packages[@]}"; do
            in_repo "${package}" pacman msys-aarch64-toolchain || echo "${package}"
        done))
        cross_packages=($(for package in "${cross_packages[@]}"; do
            in_repo "${package}" "${sysroot_pacman[@]}" msys-aarch64 || echo "${package}"
        done))
    fi

    # CI_AARCH64_HOST_BUILD: recipes whose build runs the aarch64 programs it
    # builds (perl: Configure's test programs, miniperl).  An x86_64 machine
    # cannot run them, so they are cross-built on Windows on ARM64, where the
    # x86_64 MSYS2 runs emulated and the aarch64 programs natively: there
    # CI_AARCH64_HOST_ONLY=1 builds only these and no toolchain packages.
    cross_packages=($(for package in "${cross_packages[@]}"; do
        if [[ " ${CI_AARCH64_HOST_BUILD:-} " == *" ${package} "* ]]; then
            [[ -n ${CI_AARCH64_HOST_ONLY:-} ]] && echo "${package}" \
                || message "Leaving ${package} to the Windows on ARM64 job (CI_AARCH64_HOST_BUILD)" >&2
        else
            [[ -n ${CI_AARCH64_HOST_ONLY:-} ]] || echo "${package}"
        fi
    done))
    if [[ -n ${CI_AARCH64_HOST_ONLY:-} ]]; then
        [[ ${#packages[@]} -eq 0 ]] || message 'Toolchain packages are built by the x86_64 job' "${packages[@]}"
        packages=()
    fi
    message 'Toolchain packages' "${packages[@]}"
    message 'Packages to cross-build for aarch64' "${cross_packages[@]}"
    [[ ${#packages[@]} -eq 0 && ${#cross_packages[@]} -eq 0 ]] && success 'All changed packages are already in the aarch64 repository'
fi

# Build
message 'Building packages' "${packages[@]}"

message 'Adding an empty local repository'
repo-add "$PWD/artifacts/ci.db.tar.gz"
sed -i '1s|^|[ci]\nServer = file://'"$PWD"'/artifacts/\nSigLevel = Never\n|' /etc/pacman.conf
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
    pacman -S --needed --overwrite '/usr/aarch64-pc-cygwin/*' --noconfirm --noprogressbar \
        cross-msysarm64-binutils cross-msysarm64-gcc cross-msysarm64-runtime \
        cross-msysarm64-runtime-devel cross-msysarm64-w32api-headers \
        cross-msysarm64-w32api-runtime cross-msysarm64-windows-default-manifest

    # aarch64 programs that a build runs (CI_AARCH64_HOST_BUILD) load the ARM64
    # msys-2.0.dll from the sysroot's usr/bin, so the MSYS2 runtime takes the
    # sysroot as their root (it derives the root from the DLL's path).  The
    # sysroot's fstab mounts this MSYS2's root over it: they then see the
    # same files as the build (/bin/sh, make, the source tree, the sysroot
    # itself at /usr/aarch64-pc-cygwin) under the same paths.
    mkdir -p "${sysroot}/usr/bin" "${sysroot}/etc"
    cp -f /usr/aarch64-pc-cygwin/bin/msys-2.0.dll "${sysroot}/usr/bin/"
    printf 'none / cygdrive binary,posix=0,noacl,user 0 0\n%s / ntfs binary,posix=0,noacl,override 0 0\n' \
        "$(cygpath -m /)" > "${sysroot}/etc/fstab"

    # --noscriptlet: install scripts would run aarch64 programs.  --nodeps:
    # host tools in depends are not aarch64 packages; the dependencies that
    # are come from the build order or from sysroot_deps.
    for package in "${cross_packages[@]}"; do
        # Fork testing: recipes not cross-built yet (subversion).
        if [[ " ${CI_CROSS_SKIP:-} " == *" ${package} "* ]]; then
            message "Skipping cross-build of ${package} (CI_CROSS_SKIP)"
            continue
        fi
        echo "::group::[cross-build] ${package}"
        if [[ -n ${CI_AARCH64_REPO_URL:-} ]]; then
            sysroot_deps "${package}" || failure "Installing the sysroot dependencies of ${package} failed"
        fi
        execute 'Clear cache' pacman -Scc --noconfirm
        execute 'Fetch keys' "$DIR/fetch-validpgpkeys.sh"
        # On the Windows on ARM64 runner (x86_64 MSYS2, emulated) makepkg has
        # been seen to exit 0 with no output and no package: build again then.
        # A failing build still fails at once.
        for attempt in 1 2 3; do
            execute 'Building aarch64 binary' makepkg --config "$DIR/../pacman/makepkg_aarch64_cross.conf" --noconfirm --noprogressbar --nocheck --syncdeps --rmdeps --cleanbuild
            compgen -G "$PWD/$package/*.pkg.tar.*" > /dev/null && break
            [[ ${attempt} -lt 3 ]] || failure "makepkg succeeded ${attempt} times without making a package"
            message "makepkg succeeded without making a package (attempt ${attempt} of 3); building again"
        done
        unset attempt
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
