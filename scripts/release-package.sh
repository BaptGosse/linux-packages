#!/usr/bin/env bash
# The packages that carry the address and the key: baptgosse-release on every system, and the same
# under its former names for the computers that come from a repository listed in FORMER_REPOSITORIES.
# Sourced by build.sh. A change of this file asks for a new REPOSITORY_CONFIG_REVISION: build.sh checks it.

# What a release package is made of. Two packages of one revision must have the same description.
release_description() {
    echo "revision $REPOSITORY_CONFIG_REVISION"
    echo "address $REPOSITORY_BASE_URL"
    echo "former $FORMER_REPOSITORIES"
    gpg --batch --list-keys --with-colons "$KEY_FPR" | awk -F: '$1=="pub"||$1=="sub"{print "key", $5, "created", $6, "expires", $7} $1=="uid"{print "name", $10}'
    echo "recipe $(sha256sum "$SCRIPTS_DIR/release-package.sh" | cut -d' ' -f1)"
}

# Answers yes when the release package of this revision is in the previous tree and has not to be made again.
reuse_release() {
    local out=$2 previous=$PREVIOUS/$1/$RELEASE_PACKAGE_NAME.txt last
    release_description >"$out/$RELEASE_PACKAGE_NAME.txt"
    [ -s "$previous" ] || return 1
    last=$(awk '$1=="revision"{print $2}' "$previous")
    if [ "$last" -gt "$REPOSITORY_CONFIG_REVISION" ]; then
        die "REPOSITORY_CONFIG_REVISION is $REPOSITORY_CONFIG_REVISION but $last was published: no computer would take the new package"
    elif [ "$last" -lt "$REPOSITORY_CONFIG_REVISION" ]; then
        return 1
    fi
    cmp -s "$previous" "$out/$RELEASE_PACKAGE_NAME.txt" \
        || die "the address, the key or release-package.sh changed since $RELEASE_PACKAGE_NAME $last was published: run scripts/set-setting.sh REPOSITORY_CONFIG_REVISION next"
    return 0
}

# ---------------------------------------------------------------------------------------------
# rpm

rpm_repo_file() {
    local key=$1
    cat <<END
[$REPOSITORY_ID]
name=$REPOSITORY_NAME
baseurl=$REPOSITORY_BASE_URL/rpm/\$basearch
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=$key
END
}

# The release package takes the place of the one of a former repository (Obsoletes). The .repo file that the
# user downloaded belongs to no package when the former release package was never installed: it is set aside.
make_release_rpm() {
    local top=$1/rpmbuild id
    mkdir -p "$top/SOURCES" "$top/SPECS" "$top/RPMS" "$top/BUILD" "$top/BUILDROOT" "$top/SRPMS"
    rpm_repo_file "file:///etc/pki/rpm-gpg/RPM-GPG-KEY-$REPOSITORY_ID" >"$top/SOURCES/$REPOSITORY_ID.repo"
    cp "$OUT/rpm/$REPOSITORY_ID.asc" "$top/SOURCES/RPM-GPG-KEY-$REPOSITORY_ID"
    {
        cat <<END
Name:           $RELEASE_PACKAGE_NAME
Version:        $REPOSITORY_CONFIG_REVISION
Release:        1
Summary:        Address and signing key of the repository $REPOSITORY_NAME
License:        $PACKAGE_LICENSE
URL:            https://github.com/$PROJECT_REPOSITORY
BuildArch:      noarch
Source0:        $REPOSITORY_ID.repo
Source1:        RPM-GPG-KEY-$REPOSITORY_ID
END
        for id in $(former_ids); do
            echo "Provides:       $id-release = %{version}"
            echo "Obsoletes:      $id-release < %{version}"
        done
        cat <<END

%description
The configuration of the repository $REPOSITORY_NAME: its address and the key that signs it. Updating this
package moves the computer to a new address or a new key without any other step.

%install
install -Dm644 %{SOURCE0} %{buildroot}%{_sysconfdir}/yum.repos.d/$REPOSITORY_ID.repo
install -Dm644 %{SOURCE1} %{buildroot}%{_sysconfdir}/pki/rpm-gpg/RPM-GPG-KEY-$REPOSITORY_ID

%posttrans
END
        for id in $(former_ids); do
            cat <<END
if [ -f /etc/yum.repos.d/$id.repo ] && grep -q '^baseurl=$(former_address "$id")/rpm/' /etc/yum.repos.d/$id.repo; then
    mv -f /etc/yum.repos.d/$id.repo /etc/yum.repos.d/$id.repo.rpmsave
fi
END
        done
        cat <<END
:

%files
%config %{_sysconfdir}/yum.repos.d/$REPOSITORY_ID.repo
%{_sysconfdir}/pki/rpm-gpg/RPM-GPG-KEY-$REPOSITORY_ID
END
    } >"$top/SPECS/release.spec"
    rpmbuild -bb --quiet --define "_topdir $top" --define '_binary_payload w19.zstdio' "$top/SPECS/release.spec" >&2
}

# ---------------------------------------------------------------------------------------------
# deb

deb_sources_file() {
    cat <<END
Types: deb
URIs: $REPOSITORY_BASE_URL/deb
Suites: stable
Components: main
Signed-By: /etc/apt/keyrings/$REPOSITORY_ID.gpg
END
}

# One package per name, with the same files: `apt-get upgrade` never installs a package that was not there, so
# a former name cannot become an empty package that depends on the new one. Each replaces the others.
make_release_deb() {
    local out=$2 name=$3 tree=$1/$3 id other
    local -a others=()
    for other in "$RELEASE_PACKAGE_NAME" $(former_ids | sed 's/$/-release/'); do
        if [ "$other" != "$name" ]; then others+=("$other"); fi
    done
    mkdir -p "$tree/DEBIAN" "$tree/etc/apt/sources.list.d" "$tree/etc/apt/keyrings" "$out"
    deb_sources_file >"$tree/etc/apt/sources.list.d/$REPOSITORY_ID.sources"
    cp "$OUT/deb/$REPOSITORY_ID.gpg" "$tree/etc/apt/keyrings/$REPOSITORY_ID.gpg"
    chmod 0644 "$tree/etc/apt/sources.list.d/$REPOSITORY_ID.sources" "$tree/etc/apt/keyrings/$REPOSITORY_ID.gpg"
    echo "/etc/apt/sources.list.d/$REPOSITORY_ID.sources" >"$tree/DEBIAN/conffiles"
    {
        echo "Package: $name"
        echo "Version: $REPOSITORY_CONFIG_REVISION"
        echo "Architecture: all"
        echo "Maintainer: $MAINTAINER"
        echo "Section: misc"
        echo "Priority: optional"
        echo "Homepage: https://github.com/$PROJECT_REPOSITORY"
        if [ ${#others[@]} -gt 0 ]; then
            echo "Provides: $(printf '%s\n' "${others[@]}" | sed "s/\$/ (= $REPOSITORY_CONFIG_REVISION)/" | paste -sd, | sed 's/,/, /g')"
            echo "Conflicts: $(printf '%s\n' "${others[@]}" | paste -sd, | sed 's/,/, /g')"
            echo "Replaces: $(printf '%s\n' "${others[@]}" | paste -sd, | sed 's/,/, /g')"
        fi
        cat <<END
Description: Address and signing key of the repository $REPOSITORY_NAME
 The configuration of the repository $REPOSITORY_NAME: its address and the key
 that signs it. Updating this package moves the computer to a new address or a
 new key without any other step.
END
    } >"$tree/DEBIAN/control"
    {
        echo '#!/bin/sh'
        echo 'set -e'
        for id in $(former_ids); do
            cat <<END
former=/etc/apt/sources.list.d/$id.sources
if [ "\$1" = configure ] && [ -f "\$former" ] && grep -q '^URIs: *$(former_address "$id")/deb/* *\$' "\$former"; then
    mv -f "\$former" "\$former.save"
fi
END
        done
        echo 'exit 0'
    } >"$tree/DEBIAN/postinst"
    chmod 0755 "$tree/DEBIAN/postinst"
    dpkg-deb --root-owner-group --build "$tree" "$out/${name}_${REPOSITORY_CONFIG_REVISION}_all.deb" >&2
}

# ---------------------------------------------------------------------------------------------
# Arch

arch_package_head() {
    local name=$1 sources=$2 sums=$3 depends=$4 backup=$5
    cat <<END
# Maintainer: $MAINTAINER
pkgname=$name
pkgver=$REPOSITORY_CONFIG_REVISION
pkgrel=1
pkgdesc='Address and signing key of the repository $REPOSITORY_NAME'
arch=(any)
url='https://github.com/$PROJECT_REPOSITORY'
license=('$PACKAGE_LICENSE')
depends=($depends)
install=$name.install
backup=(etc/pacman.d/$backup)
source=($sources)
sha256sums=($sums)
END
}

sums_of() {
    local folder=$1 file
    shift
    for file; do printf "'%s' " "$(sha256sum "$folder/$file" | cut -d' ' -f1)"; done
}

# pacman asks the server for a database only when it is newer than its own copy. After a change of address the
# other server may carry an older date, so the copy is marked as old.
arch_forget_date() {
    cat <<END
  touch -c -d 2000-01-01 "\$(pacman-conf DBPath)/sync/$1.db" || true
END
}

make_release_arch() {
    local folder=$1 id=$REPOSITORY_ID
    mkdir -p "$folder"
    gpg --batch --export "$KEY_FPR" >"$folder/$id.gpg"
    echo "$KEY_FPR:4:" >"$folder/$id-trusted"
    : >"$folder/$id-revoked"
    {
        echo "# Address of the repository $REPOSITORY_NAME. The package $RELEASE_PACKAGE_NAME updates it."
        echo "Server = $REPOSITORY_BASE_URL/arch/\$arch"
    } >"$folder/$id-mirrorlist"
    cat >"$folder/$RELEASE_PACKAGE_NAME.install" <<END
post_install() {
  pacman-key --populate $id
  pacman-key --lsign-key $KEY_FPR
}

post_upgrade() {
  post_install
$(arch_forget_date "$id")
}
END
    local -a files=("$id.gpg" "$id-trusted" "$id-revoked" "$id-mirrorlist")
    {
        arch_package_head "$RELEASE_PACKAGE_NAME" "${files[*]}" "$(sums_of "$folder" "${files[@]}")" "" "$id-mirrorlist"
        cat <<END

package() {
  install -Dm644 $id.gpg "\$pkgdir/usr/share/pacman/keyrings/$id.gpg"
  install -Dm644 $id-trusted "\$pkgdir/usr/share/pacman/keyrings/$id-trusted"
  install -Dm644 $id-revoked "\$pkgdir/usr/share/pacman/keyrings/$id-revoked"
  install -Dm644 $id-mirrorlist "\$pkgdir/etc/pacman.d/$id-mirrorlist"
}
END
    } >"$folder/PKGBUILD"
}

# The pacman.conf of a computer that comes from a former repository keeps its section [ID], which a package cannot
# change: the file that section includes stays, and leads to the new address. The trees carry the database under
# that name too. A package that replaced this one would remove the file, and pacman would not start any more.
make_former_arch() {
    local folder=$1 id=$2
    mkdir -p "$folder"
    {
        echo "# The repository [$id] is now $REPOSITORY_NAME. The package $id-release keeps this file."
        echo "Include = /etc/pacman.d/$REPOSITORY_ID-mirrorlist"
    } >"$folder/$id-mirrorlist"
    cat >"$folder/$id-release.install" <<END
post_upgrade() {
$(arch_forget_date "$id")
}
END
    {
        arch_package_head "$id-release" "$id-mirrorlist" "$(sums_of "$folder" "$id-mirrorlist")" "$RELEASE_PACKAGE_NAME" "$id-mirrorlist"
        cat <<END

package() {
  install -Dm644 $id-mirrorlist "\$pkgdir/etc/pacman.d/$id-mirrorlist"
}
END
    } >"$folder/PKGBUILD"
}
