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

# arch=any packages (ca-certificates, ...) are not cross-built; as in every
# MSYS2 repository they belong in msys-aarch64 too.  Add the official package
# from the host's msys repository for each dependency that nothing in
# msys-aarch64 provides, and refresh the ones already added when msys has a
# newer version.  Repeats until the dependencies of what it added are covered.
db_scan() {
    # Prints "H name" for each name/provides, "D name" for each dependency and
    # "A name version" for each arch=any package of the database.
    bsdtar -xOf "${1}" --include='*/desc' | awk '
        /^%NAME%$/ {s="n"; next} /^%VERSION%$/ {s="v"; next}
        /^%ARCH%$/ {s="a"; next} /^%PROVIDES%$/ {s="p"; next}
        /^%DEPENDS%$/ {s="d"; next} /^%/ || /^$/ {s=""; next}
        { v=$0; sub(/[<>=].*/, "", v)
          if (s=="n") { name=v; print "H " v }
          else if (s=="p") { print "H " v }
          else if (s=="d") { print "D " v }
          else if (s=="v") { ver=$0 }
          else if (s=="a" && $0=="any") { print "A " name " " ver } }'
}
add_any() {
    local db=msys-aarch64 pass name have want file fetched=
    if [[ ! -f ${db}.db.tar.gz ]]; then
        curl -fsSL -o "${db}.db.tar.gz" "${url}/${db}.db.tar.gz" || return 0
        fetched=1
    fi
    for pass in 1 2 3 4 5; do
        local -a files=()
        local -A provided=()
        while read -r kind name have; do
            case ${kind} in
                H) provided[${name}]=1 ;;
                A) want="$(pacman -Si "msys/${name}" 2>/dev/null | sed -n 's/^Version *: *//p')"
                   [[ -n ${want} && ${want} != "${have}" ]] && files+=("${name}") ;;
            esac
        done < <(db_scan "${db}.db.tar.gz")
        while read -r name; do
            [[ -n ${provided[${name}]:-} ]] && continue
            [[ $(pacman -Si "msys/${name}" 2>/dev/null | sed -n 's/^Architecture *: *//p') == any ]] \
                && files+=("${name}")
        done < <(db_scan "${db}.db.tar.gz" | sed -n 's/^D //p' | sort -u)
        if [[ ${#files[@]} -eq 0 ]]; then
            # Nothing changed: do not upload a database that was only fetched.
            [[ -n ${fetched} ]] && rm -f "${db}.db.tar.gz"
            return 0
        fi
        fetched=
        echo "Adding arch=any packages from msys: ${files[*]}"
        local -a added=()
        for name in "${files[@]}"; do
            file="$(pacman -Sddp "msys/${name}")"
            # Same renaming as in update(): GitHub would rename the asset.
            added+=("$(basename "${file}" | sed 's/%7[Ee]/~/; s/[^A-Za-z0-9._-]/./g')")
            curl -fsSL -o "${added[-1]}" "${file}"
        done
        repo-add "${db}.db.tar.gz" "${added[@]}"
        rm -f "${db}.db" "${db}.files" "${db}.files.tar.gz" "${db}".*.old
        cp "${db}.db.tar.gz" "${db}.db"
    done
}
add_any
ls -l "${out}"
