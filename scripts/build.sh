#!/usr/bin/env bash
# Builds one part of the package repository, signed, from the packages that fetch.sh checked.
#
# Usage: build.sh STEP --packages DIR --previous DIR --out DIR
#   STEP        rpm, deb, arch or check
#   --packages  what fetch.sh wrote: <name>/{rpm,suse,el10,deb,arch,archive}/ and accepted.tsv; may hold no package
#   --previous  tree of the last publication, with rpm/, rpm-suse/, rpm-el10/, deb/ and arch/; may be empty
#   --out       folder where the step writes rpm/, rpm-suse/ and rpm-el10/ (rpm), deb/ or arch/, which must not exist yet;
#               check reads the assembled tree there
#
# Environment:
#   REPOSITORY_SIGNING_KEY          armored private key (the signing subkey is enough); not read by check
#   REPOSITORY_SIGNING_PASSPHRASE   its passphrase, when it has one
#   GNUPGHOME                       an empty folder for the keyring; a new one is made when unset
#   RESIGN_OLD=yes                  sign again the packages of the previous tree (after a change of key)
#   every name of settings.env      overrides the value of that file
#
# Tools: rpm: createrepo_c rpm rpm-build rpm-sign gnupg2 (Fedora), for the three rpm trees.
#        deb: apt-utils dpkg gnupg gpgv gzip xz-utils (Debian, Ubuntu).
#        arch: pacman makepkg repo-add zstd gnupg util-linux (Arch Linux).
#        check: gnupg, coreutils and rpm.
# The steps do not need each other: run each one where its tools are, then assemble the folders.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/release-package.sh"
. "$(dirname "${BASH_SOURCE[0]}")/release-package-families.sh"
load_settings
load_programs

usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 2
}

[ $# -ge 1 ] || usage
STEP=$1
shift
PACKAGES='' PREVIOUS='' OUT=''
while [ $# -gt 0 ]; do
    case $1 in
        --packages) PACKAGES=${2:?--packages needs a folder}; shift 2 ;;
        --previous) PREVIOUS=${2:?--previous needs a folder}; shift 2 ;;
        --out) OUT=${2:?--out needs a folder}; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$OUT" ] || die "--out is required"
[ -d "$PACKAGES" ] || die "--packages must be an existing folder"
[ -d "$PREVIOUS" ] || die "--previous must be an existing folder"

prepare_out() {
    [ ! -e "$OUT/$1" ] || die "$OUT/$1 exists already: give an empty output folder"
    mkdir -p "$OUT/$1"
}

# The packages of the previous tree that stay candidates: those of the programs in the list, and the release packages.
previous_packages() {
    local system=$1 file name
    while IFS= read -r file; do
        IFS=$TAB read -r name _ < <(file_identity "$file")
        if is_release_name "$name" || is_listed "$system" "$name"; then
            printf '%s\n' "$file"
        else
            note "$system: $(basename "$file") is not in the list any more: removed"
        fi
    done < <(tree_packages "$PREVIOUS" "$system")
}

# Prints the fresh packages that the previous tree does not serve already with the same content, so that a
# package which did not change keeps its bytes and its signature.
only_new() {
    local system=$1 file old
    shift
    for file; do
        old=$(tree_packages "$PREVIOUS" "$system" | grep -F "/$(basename "$file")" | head -n 1 || true)
        if [ -z "$old" ] || ! same_content "$system" "$file" "$old"; then printf '%s\n' "$file"; fi
    done
}

same_content() {
    case $1 in
        rpm | suse | el10) [ "$(rpm -qp --nosignature --qf '%{SHA256HEADER}' "$2" 2>/dev/null)" = "$(rpm -qp --nosignature --qf '%{SHA256HEADER}' "$3" 2>/dev/null)" ] ;;
        *) cmp -s "$2" "$3" ;;
    esac
}

is_previous() {
    case $1 in "$PREVIOUS"/*) return 0 ;; *) return 1 ;; esac
}

# A copy of each release package under a name without a version, with its signature beside it.
release_copy() {
    local file=$1 copy=$2
    cp "$file" "$copy"
    sign_detached "$copy" "$copy.asc" armor
}

# ---------------------------------------------------------------------------------------------
# rpm

# Reads the identity inside the file, "noarch" being one line per processor served.
rpm_candidates() {
    local priority=$1 file name version arch a
    shift
    for file; do
        IFS=$TAB read -r name version arch < <(rpm -qp --nosignature --qf '%{NAME}\t%{VERSION}-%{RELEASE}\t%{ARCH}\n' "$file" 2>/dev/null) || die "cannot read $file"
        if [ "$arch" = noarch ]; then
            for a in "${ARCHES[@]}"; do printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$a" "$version" "$file" "$priority"; done
        else
            printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$arch" "$version" "$file" "$priority"
        fi
    done
}

rpm_sign_one() {
    local file=$1
    local -a opts=(--define "_gpg_name $KEY_FPR" --define "_gpg_path $GNUPGHOME")
    if [ -n "$PASSFILE" ]; then
        opts+=(--define "_gpg_sign_cmd_extra_args --batch --pinentry-mode loopback --passphrase-file $PASSFILE")
    fi
    rpmsign "${opts[@]}" --delsign "$file" >/dev/null 2>&1 || true
    rpmsign "${opts[@]}" --addsign "$file" >/dev/null || die "cannot sign $file"
}

# Every package must carry a signature that the given public key checks.
rpm_verify() {
    local key=$1 file db output
    shift
    db=$(mktemp -d)
    rpmkeys --dbpath "$db" --import "$key" >/dev/null 2>&1 || die "rpm cannot import $key"
    for file; do
        if ! output=$(rpmkeys --dbpath "$db" --define '_pkgverify_level signature' --checksig "$file" 2>&1); then
            die "unsigned or badly signed rpm: $file ($output)"
        fi
        case $output in *"signatures OK"* | *"signature OK"*) ;; *) die "no valid signature on $file ($output)" ;; esac
    done
}

step_rpm() {
    need rpm rpmsign rpmkeys rpmbuild createrepo_c gpg
    setup_gpg
    local system
    for system in rpm suse el10; do rpm_tree "$system"; done
}

rpm_tree() {
    local system=$1 folder dir work built arch path target
    folder=$(tree_dir "$system")
    prepare_out "$folder"
    dir=$OUT/$folder
    work=$(mktemp -d)
    built=$work/rpmbuild
    export_public_key "$dir"
    if [ "$system" = rpm ]; then
        if ! reuse_release rpm "$dir"; then make_release_rpm "$work"; fi
    else
        built=$work/rpmbuild-$system
        if ! reuse_release_family "$folder" "$dir"; then make_release_rpm_family "$system" "$work"; fi
    fi

    local -a fresh=() old=() kept=()
    mapfile -t ARCHES < <(served_arches "$system" "$PREVIOUS")
    mapfile -t fresh < <(list_files "$PACKAGES" -path "*/$system/*.rpm"; list_files "$built/RPMS" -name '*.rpm')
    mapfile -t fresh < <(only_new "$system" "${fresh[@]}")
    mapfile -t old < <(previous_packages "$system")
    { rpm_candidates 2 "${fresh[@]}"; rpm_candidates 1 "${old[@]}"; } >"$work/candidates.tsv"

    while IFS=$TAB read -r arch path; do
        mkdir -p "$dir/$arch"
        cp -n "$path" "$dir/$arch/"
        target=$dir/$arch/$(basename "$path")
        kept+=("$target")
        is_previous "$path" || rpm_sign_one "$target"
    done < <(keep_newest <"$work/candidates.tsv")

    if [ "${RESIGN_OLD:-no}" = yes ]; then
        for path in "${kept[@]}"; do
            (rpm_verify "$dir/$REPOSITORY_ID.asc" "$path") >/dev/null 2>&1 || rpm_sign_one "$path"
        done
    fi
    rpm_verify "$dir/$REPOSITORY_ID.asc" "${kept[@]}"

    for arch in "${ARCHES[@]}"; do
        mkdir -p "$dir/$arch"
        createrepo_c --quiet "$dir/$arch" >&2
        sign_detached "$dir/$arch/repodata/repomd.xml" "$dir/$arch/repodata/repomd.xml.asc" armor
    done
    if [ "$system" = rpm ]; then
        rpm_repo_file "$REPOSITORY_BASE_URL/rpm/$REPOSITORY_ID.asc" >"$dir/$REPOSITORY_ID.repo"
    else
        family_repo_file "$system" "$REPOSITORY_BASE_URL/$folder/$REPOSITORY_ID.asc" >"$dir/$REPOSITORY_ID.repo"
    fi
    path=$(list_files "$dir/${ARCHES[0]}" -name "$RELEASE_PACKAGE_NAME-*.rpm" | sort -V | tail -n 1)
    [ -n "$path" ] || die "the release package is missing from the $folder repository"
    release_copy "$path" "$dir/$RELEASE_PACKAGE_NAME.rpm"
    note "$folder: $(tree_packages "$OUT" "$system" | wc -l) packages for ${ARCHES[*]}"
}

# ---------------------------------------------------------------------------------------------
# deb

deb_candidates() {
    local priority=$1 file name version arch
    shift
    for file; do
        IFS=$TAB read -r name version arch < <(dpkg-deb -W --showformat='${Package}\t${Version}\t${Architecture}\n' "$file") || die "cannot read $file"
        printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$arch" "$version" "$file" "$priority"
    done
}

step_deb() {
    need dpkg-deb apt-ftparchive gpg gpgv gzip xz
    setup_gpg
    prepare_out deb
    local dir=$OUT/deb work arch path name
    local -a names=("$RELEASE_PACKAGE_NAME")
    work=$(mktemp -d)
    export_public_key "$dir"
    mapfile -t -O 1 names < <(former_ids | sed 's/$/-release/')
    if ! reuse_release deb "$dir"; then
        for name in "${names[@]}"; do make_release_deb "$work" "$work/release" "$name"; done
    fi

    local -a fresh=() old=()
    mapfile -t ARCHES < <(served_arches deb "$PREVIOUS")
    mapfile -t fresh < <(list_files "$PACKAGES" -path '*/deb/*.deb'; list_files "$work/release" -name '*.deb')
    mapfile -t fresh < <(only_new deb "${fresh[@]}")
    mapfile -t old < <(previous_packages deb)
    { deb_candidates 2 "${fresh[@]}"; deb_candidates 1 "${old[@]}"; } >"$work/candidates.tsv"

    while IFS=$TAB read -r arch path; do
        name=$(dpkg-deb -f "$path" Package)
        mkdir -p "$dir/pool/main/${name:0:1}/$name"
        cp -n "$path" "$dir/pool/main/${name:0:1}/$name/"
    done < <(keep_newest <"$work/candidates.tsv")

    local suite=$dir/dists/stable packages
    for arch in "${ARCHES[@]}"; do
        packages=$suite/main/binary-$arch
        mkdir -p "$packages"
        (cd "$dir" && apt-ftparchive --arch "$arch" packages pool) >"$packages/Packages" 2>/dev/null
        gzip -9 -n -c "$packages/Packages" >"$packages/Packages.gz"
        xz -9 -c "$packages/Packages" >"$packages/Packages.xz"
    done
    apt-ftparchive \
        -o "APT::FTPArchive::Release::Origin=$REPOSITORY_NAME" \
        -o "APT::FTPArchive::Release::Label=$REPOSITORY_NAME" \
        -o APT::FTPArchive::Release::Suite=stable \
        -o APT::FTPArchive::Release::Codename=stable \
        -o "APT::FTPArchive::Release::Architectures=${ARCHES[*]}" \
        -o APT::FTPArchive::Release::Components=main \
        -o "APT::FTPArchive::Release::Description=$REPOSITORY_NAME" \
        release "$suite" >"$work/Release"
    cp "$work/Release" "$suite/Release"
    gpg "${GPG_OPTS[@]}" --local-user "$KEY_FPR" --clearsign --output "$suite/InRelease" "$suite/Release" || die "cannot sign the Release file"
    sign_detached "$suite/Release" "$suite/Release.gpg" armor
    gpgv --keyring "$dir/$REPOSITORY_ID.gpg" "$suite/InRelease" >"$work/gpgv.log" 2>&1 || die "InRelease is not signed by the exported key: $(tr '\n' ' ' <"$work/gpgv.log")"
    deb_sources_file >"$dir/$REPOSITORY_ID.sources"
    for name in "${names[@]}"; do
        path=$(list_files "$dir/pool/main/${name:0:1}/$name" -name '*.deb' | sort -V | tail -n 1)
        [ -n "$path" ] || die "$name is missing from the deb repository"
        release_copy "$path" "$dir/$name.deb"
    done
    note "deb: $(tree_packages "$OUT" deb | wc -l) packages for ${ARCHES[*]}"
}

# ---------------------------------------------------------------------------------------------
# arch

arch_candidates() {
    local priority=$1 file name version arch a
    shift
    for file; do
        IFS=$TAB read -r name version arch < <(file_identity "$file")
        if [ "$arch" = any ]; then
            for a in "${ARCHES[@]}"; do printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$a" "$version" "$file" "$priority"; done
        else
            printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$arch" "$version" "$file" "$priority"
        fi
    done
}

# Runs makepkg for one folder as an unprivileged user, for the processor given.
arch_makepkg() {
    local folder=$1 carch=$2
    local -a as=()
    if [ "$(id -u)" = 0 ]; then
        id builder >/dev/null 2>&1 || useradd --create-home builder
        as=(runuser -u builder --)
    fi
    {
        cat /etc/makepkg.conf
        echo "PKGDEST=$WORK/built"
        echo "PACKAGER='$MAINTAINER'"
    } | sed "s/^CARCH=.*/CARCH=\"$carch\"/" >"$folder/makepkg.conf"
    chmod -R a+rX "$folder"
    [ "$(id -u)" != 0 ] || chown -R builder "$folder"
    "${as[@]}" bash -c 'cd "$1" && makepkg --config "$1/makepkg.conf" --nodeps --noconfirm --nocheck --force >&2' _ "$folder" || die "makepkg failed in $folder"
}

quoted() {
    printf "'%s'" "${1//\'/\'\\\'\'}"
}

# The Arch package of a program whose release has only an archive with usr/ inside.
arch_from_archive() {
    local name=$1 archive=$2 base arch version folder
    base=$(basename "$archive" .tar.gz)
    arch=${base##*-linux-}
    version=${base#"$name"-}
    version=${version%-linux-*}
    folder=$WORK/build-$name-$arch
    mkdir -p "$folder"
    cp "$archive" "$folder/"
    cat >"$folder/PKGBUILD" <<END
pkgname=$name
pkgver=${version//-/_}
pkgrel=1
pkgdesc=$(quoted "${PROGRAM[$name.summary]}")
arch=($arch)
url=$(quoted "${PROGRAM[$name.homepage]}")
license=($(quoted "${PROGRAM[$name.licence]}"))
depends=(${PROGRAM[$name.arch.depends]:-glibc})
options=(!strip !debug)
source=($(basename "$archive"))
sha256sums=($(sha256sum "$archive" | cut -d' ' -f1))

package() {
  install -d "\$pkgdir/usr"
  cp -a usr/. "\$pkgdir/usr/"
}
END
    arch_makepkg "$folder" "$arch"
}

step_arch() {
    need makepkg repo-add zstd gpg sha256sum bsdtar
    setup_gpg
    prepare_out arch
    local dir=$OUT/arch arch path name id table target
    WORK=$(mktemp -d)
    chmod 755 "$WORK"
    mkdir -p "$WORK/built"
    chmod 777 "$WORK/built"
    export_public_key "$dir"
    local -a names=("$RELEASE_PACKAGE_NAME")
    mapfile -t -O 1 names < <(former_ids | sed 's/$/-release/')
    if ! reuse_release arch "$dir"; then
        for id in "$REPOSITORY_ID" $(former_ids); do
            make_release_arch "$WORK/$id-release" "$id"
            arch_makepkg "$WORK/$id-release" x86_64
        done
    fi
    while IFS= read -r path; do
        name=$(basename "$(dirname "$(dirname "$path")")")
        arch_from_archive "$name" "$path"
    done < <(list_files "$PACKAGES" -path '*/archive/*.tar.gz')

    local -a fresh=() old=() latest=()
    mapfile -t ARCHES < <(served_arches arch "$PREVIOUS")
    mapfile -t fresh < <(list_files "$PACKAGES" -path '*/arch/*.pkg.tar.zst'; list_files "$WORK/built" -name '*.pkg.tar.zst')
    mapfile -t fresh < <(only_new arch "${fresh[@]}")
    mapfile -t old < <(previous_packages arch)
    { arch_candidates 2 "${fresh[@]}"; arch_candidates 1 "${old[@]}"; } >"$WORK/candidates.tsv"

    while IFS=$TAB read -r arch path; do
        mkdir -p "$dir/$arch"
        cp -n "$path" "$dir/$arch/"
        target=$dir/$arch/$(basename "$path")
        if is_previous "$path" && [ "${RESIGN_OLD:-no}" != yes ]; then
            [ -s "$path.sig" ] || die "$path has no signature file"
            cp -n "$path.sig" "$dir/$arch/"
        else
            sign_detached "$target" "$target.sig"
        fi
    done < <(keep_newest <"$WORK/candidates.tsv")

    for arch in "${ARCHES[@]}"; do
        latest=()
        while IFS=$TAB read -r target path; do
            if [ "$target" = "$arch" ]; then latest+=("$path"); fi
        done < <(arch_candidates 1 "$dir/$arch"/*.pkg.tar.zst | keep_latest)
        (cd "$dir/$arch" && repo-add --quiet "$REPOSITORY_ID.db.tar.zst" "${latest[@]##*/}" >&2)
        for table in db files; do
            cp --remove-destination "$dir/$arch/$REPOSITORY_ID.$table.tar.zst" "$dir/$arch/$REPOSITORY_ID.$table"
            sign_detached "$dir/$arch/$REPOSITORY_ID.$table.tar.zst" "$dir/$arch/$REPOSITORY_ID.$table.tar.zst.sig"
            cp "$dir/$arch/$REPOSITORY_ID.$table.tar.zst.sig" "$dir/$arch/$REPOSITORY_ID.$table.sig"
            for id in $(former_ids); do
                cp "$dir/$arch/$REPOSITORY_ID.$table" "$dir/$arch/$id.$table"
                cp "$dir/$arch/$REPOSITORY_ID.$table.sig" "$dir/$arch/$id.$table.sig"
            done
        done
    done

    for name in "${names[@]}"; do
        path=$(list_files "$dir/${ARCHES[0]}" -name "$name-[0-9]*-any.pkg.tar.zst" | sort -V | tail -n 1)
        [ -n "$path" ] || die "$name is missing from the Arch repository"
        cp "$path" "$dir/$name.pkg.tar.zst"
        cp "$path.sig" "$dir/$name.pkg.tar.zst.sig"
    done
    printf '[%s]\nInclude = /etc/pacman.d/%s-mirrorlist\n' "$REPOSITORY_ID" "$REPOSITORY_ID" >"$dir/pacman.conf"
    note "arch: $(tree_packages "$OUT" arch | wc -l) packages for ${ARCHES[*]}"
}

# ---------------------------------------------------------------------------------------------
# check

# True when the version-release of an rpm belongs to the family of the tree: fc for Fedora, suse, el10.
family_matches() {
    case $1 in
        suse) [[ $2 == *[.-]suse* ]] ;;
        el10) [[ $2 == *.el10[._]* || $2 == *.el10 ]] ;;
        *) [[ $2 != *[.-]suse* && $2 != *.el[0-9]* && $2 != *.mga[0-9]* && $2 != *.oma[0-9]* ]] ;;
    esac
}

step_check() {
    need gpg du awk sort rpmkeys
    local tree=$OUT home arch good=0 file fpr system name version part used=0 folder
    local -a parts=(rpm rpm-suse rpm-el10 deb arch)
    for part in "${parts[@]}"; do
        [ -d "$tree/$part" ] || die "$part/ is missing from the tree"
    done
    home=$(mktemp -d)
    chmod 700 "$home"

    for part in "${parts[@]}"; do
        for file in "$tree/$part/$REPOSITORY_ID.asc" "$tree/$part/$REPOSITORY_ID.gpg"; do
            [ -s "$file" ] || die "$file is missing"
            fpr=$(gpg --homedir "$home" --batch --show-keys --with-colons "$file" | awk -F: '$1=="fpr"{print $10; exit}')
            [ "$fpr" = "$REPOSITORY_KEY_FINGERPRINT" ] || die "$file holds the key ${fpr:-nothing}, settings.env says $REPOSITORY_KEY_FINGERPRINT"
        done
        cmp -s <(grep -vE '^(recipe|family) ' "$tree/rpm/$RELEASE_PACKAGE_NAME.txt") <(grep -vE '^(recipe|family) ' "$tree/$part/$RELEASE_PACKAGE_NAME.txt") || die "$part: the release package was not made from the same settings as the rpm one"
    done
    gpg --homedir "$home" --batch --import "$tree/rpm/$REPOSITORY_ID.asc" >/dev/null 2>&1

    local now soon kind expires
    now=$(date +%s)
    soon=$((now + 90 * 86400))
    while IFS=: read -r kind _ _ _ _ _ expires _; do
        case $kind in pub | sub)
            if [ -n "$expires" ] && [ "$expires" -lt "$now" ]; then die "a key of the repository has expired"; fi
            if [ -n "$expires" ] && [ "$expires" -lt "$soon" ]; then note "warning: a key of the repository expires within 90 days: renew it (docs/maintenance.md)"; fi
            ;;
        esac
    done < <(gpg --homedir "$home" --batch --list-keys --with-colons)

    verify_file() {
        local sig=$1 data=$2
        [ -s "$sig" ] || die "$sig is missing"
        gpg --homedir "$home" --batch --status-fd 1 --verify "$sig" "$data" 2>/dev/null | grep -q '^\[GNUPG:\] VALIDSIG' || die "bad signature: $sig"
        good=$((good + 1))
    }

    local -a every=()
    for system in rpm suse el10; do
        folder=$(tree_dir "$system")
        for arch in $(served_arches "$system" "$PREVIOUS"); do
            verify_file "$tree/$folder/$arch/repodata/repomd.xml.asc" "$tree/$folder/$arch/repodata/repomd.xml"
        done
        mapfile -t every < <(tree_packages "$tree" "$system")
        rpm_verify "$tree/$folder/$REPOSITORY_ID.asc" "${every[@]}"
        good=$((good + ${#every[@]}))
        for file in "${every[@]}"; do
            IFS=$TAB read -r name version _ < <(file_identity "$file")
            is_release_name "$name" || family_matches "$system" "$version" || die "$(basename "$file") is in $folder, which serves another family of rpm"
        done
    done

    for arch in $(served_arches deb "$PREVIOUS"); do
        [ -s "$tree/deb/dists/stable/main/binary-$arch/Packages" ] || die "deb: no Packages file for $arch"
        grep -q " main/binary-$arch/Packages\$" "$tree/deb/dists/stable/Release" || die "deb: $arch is not in the Release file"
    done
    verify_file "$tree/deb/dists/stable/Release.gpg" "$tree/deb/dists/stable/Release"
    gpg --homedir "$home" --batch --status-fd 1 --verify "$tree/deb/dists/stable/InRelease" 2>/dev/null | grep -q '^\[GNUPG:\] VALIDSIG' || die "bad signature: InRelease"
    good=$((good + 1))

    for arch in $(served_arches arch "$PREVIOUS"); do
        for file in "$tree/arch/$arch"/*.pkg.tar.zst; do verify_file "$file.sig" "$file"; done
        for name in "$REPOSITORY_ID" $(former_ids); do
            for file in db files; do verify_file "$tree/arch/$arch/$name.$file.sig" "$tree/arch/$arch/$name.$file"; done
        done
    done
    for file in "$tree/rpm/$RELEASE_PACKAGE_NAME.rpm" "$tree/rpm-suse/$RELEASE_PACKAGE_NAME.rpm" "$tree/rpm-el10/$RELEASE_PACKAGE_NAME.rpm" "$tree/deb/$RELEASE_PACKAGE_NAME.deb"; do verify_file "$file.asc" "$file"; done
    verify_file "$tree/arch/$RELEASE_PACKAGE_NAME.pkg.tar.zst.sig" "$tree/arch/$RELEASE_PACKAGE_NAME.pkg.tar.zst"
    note "check: $good signatures verified with the key $REPOSITORY_KEY_FINGERPRINT"

    tree_contents "$tree" >"$home/now.tsv"
    while IFS=$TAB read -r system name arch; do
        awk -F '\t' -v s="$system" -v n="$name" -v a="$arch" '$1==s&&$2==n&&$3==a{ok=1} END{exit !ok}' "$home/now.tsv" || die "$name was checked for $system $arch and is not in the tree"
    done <"$PACKAGES/accepted.tsv"
    while IFS=$TAB read -r system name arch version; do
        if is_release_name "$name" || is_listed "$system" "$name"; then
            awk -F '\t' -v s="$system" -v n="$name" -v a="$arch" '$1==s&&$2==n&&($3==a||$3=="noarch"||$3=="all"||$3=="any"){ok=1} END{exit !ok}' "$home/now.tsv" \
                || die "$name was served for $system $arch and is not in the new tree"
        fi
    done < <(tree_contents "$PREVIOUS")
    for name in "${PROGRAMS[@]}"; do
        if cut -f2 "$home/now.tsv" | grep -qxF "$name"; then used=1; else note "warning: $name is in the list and nothing of it was ever served"; fi
    done
    [ "$used" = 1 ] || die "the tree holds no program"

    used=0
    for part in "${parts[@]}"; do used=$((used + $(du -sb "$tree/$part" | cut -f1))); done
    note "size: $((used / 1048576)) MB, limit $MAX_REPOSITORY_MB MB"
    [ "$used" -le $((MAX_REPOSITORY_MB * 1048576)) ] || die "the repositories take $((used / 1048576)) MB, more than the $MAX_REPOSITORY_MB MB allowed (GitHub Pages stops at 1 GB): lower versions in programs.conf"
    if [ "$used" -gt $((MAX_REPOSITORY_MB * 1048576 * 8 / 10)) ]; then note "warning: less than a fifth of the room is left"; fi
}

case $STEP in
    rpm) step_rpm ;;
    deb) step_deb ;;
    arch) step_arch ;;
    check) step_check ;;
    *) usage ;;
esac
