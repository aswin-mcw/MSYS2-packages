#!/bin/bash
# Fork only (not for upstream; there msys2-autobuild publishes packages).
#
# aarch64-repo-update.sh <artifacts dir> <out dir> <repo url>
#
# Adds the packages a CI run built to the aarch64 pacman repository at
# <repo url> (the assets of a GitHub release) and leaves in <out dir> what
# has to be uploaded: the new packages and the updated databases.
#   msys-aarch64            aarch64 packages, installed into the sysroot
#   msys-aarch64-toolchain  the x86_64 cross toolchain, installed on the host
# pacman reads <repo>.db, so each database is uploaded under that name too.

set -eo pipefail
shopt -s nullglob

artifacts="$(cd "${1}" && pwd)"
mkdir -p "${2}"
out="$(cd "${2}" && pwd)"
url="${3%/}"

cd "${artifacts}"
aarch64=(*-aarch64.pkg.tar.zst)
toolchain=(cross-msysarm64-*-x86_64.pkg.tar.zst)

cd "${out}"
update() {
    local db="${1}"; shift
    [[ $# -eq 0 ]] && return 0
    # The first run has no database yet.
    curl -fsSL -o "${db}.db.tar.gz" "${url}/${db}.db.tar.gz" \
        || { echo "No ${db} database yet, creating it"; rm -f "${db}.db.tar.gz"; }
    local -a files=()
    for pkg in "$@"; do
        # GitHub renames release assets with other characters (mintty-1~3.8.4),
        # and pacman would then not find them.  The database records the file
        # name it is given; pacman takes name and version from the package.
        cp "${artifacts}/${pkg}" "${pkg//[^A-Za-z0-9._-]/.}"
        files+=("${pkg//[^A-Za-z0-9._-]/.}")
    done
    repo-add "${db}.db.tar.gz" "${files[@]}"
    rm -f "${db}.db" "${db}.files" "${db}.files.tar.gz" "${db}".*.old
    cp "${db}.db.tar.gz" "${db}.db"
}
update msys-aarch64 "${aarch64[@]}"
update msys-aarch64-toolchain "${toolchain[@]}"
ls -l "${out}"
