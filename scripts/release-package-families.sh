#!/usr/bin/env bash
# The release package of the openSUSE (suse) and RHEL 10 family (el10) rpm trees: the address and the key, as
# release-package.sh does for Fedora, which stays as it is. Sourced by build.sh. A change of this file asks for a new
# REPOSITORY_CONFIG_REVISION, like a change of release-package.sh, but only for these two trees.

family_repo_path() {
    case $1 in
        suse) echo /etc/zypp/repos.d ;;
        el10) echo /etc/yum.repos.d ;;
    esac
}

family_repo_file() {
    local system=$1 key=$2 folder
    folder=$(tree_dir "$system")
    cat <<END
[$REPOSITORY_ID]
name=$REPOSITORY_NAME
baseurl=$REPOSITORY_BASE_URL/$folder/\$basearch
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=$key
END
    if [ "$system" = suse ]; then
        echo "autorefresh=1"
        echo "type=rpm-md"
    fi
}

family_description() {
    release_description
    echo "family $(sha256sum "$SCRIPTS_DIR/release-package-families.sh" | cut -d' ' -f1)"
}

reuse_release_family() {
    local folder=$1 out=$2 previous=$PREVIOUS/$1/$RELEASE_PACKAGE_NAME.txt last
    family_description >"$out/$RELEASE_PACKAGE_NAME.txt"
    [ -s "$previous" ] || return 1
    last=$(awk '$1=="revision"{print $2}' "$previous")
    if [ "$last" -gt "$REPOSITORY_CONFIG_REVISION" ]; then
        die "REPOSITORY_CONFIG_REVISION is $REPOSITORY_CONFIG_REVISION but $last was published: no computer would take the new package"
    elif [ "$last" -lt "$REPOSITORY_CONFIG_REVISION" ]; then
        return 1
    fi
    cmp -s "$previous" "$out/$RELEASE_PACKAGE_NAME.txt" \
        || die "the address, the key or release-package-families.sh changed since $RELEASE_PACKAGE_NAME $last was published for $folder: run scripts/set-setting.sh REPOSITORY_CONFIG_REVISION next"
    return 0
}

make_release_rpm_family() {
    local system=$1 top=$2/rpmbuild-$1 folder repos
    folder=$(tree_dir "$system")
    repos=$(family_repo_path "$system")
    mkdir -p "$top/SOURCES" "$top/SPECS" "$top/RPMS" "$top/BUILD" "$top/BUILDROOT" "$top/SRPMS"
    family_repo_file "$system" "file:///etc/pki/rpm-gpg/RPM-GPG-KEY-$REPOSITORY_ID" >"$top/SOURCES/$REPOSITORY_ID.repo"
    cp "$OUT/$folder/$REPOSITORY_ID.asc" "$top/SOURCES/RPM-GPG-KEY-$REPOSITORY_ID"
    cat >"$top/SPECS/release.spec" <<END
Name:           $RELEASE_PACKAGE_NAME
Version:        $REPOSITORY_CONFIG_REVISION
Release:        1
Summary:        Address and signing key of the repository $REPOSITORY_NAME
License:        $PACKAGE_LICENSE
URL:            https://github.com/$PROJECT_REPOSITORY
BuildArch:      noarch
Source0:        $REPOSITORY_ID.repo
Source1:        RPM-GPG-KEY-$REPOSITORY_ID

%description
The configuration of the repository $REPOSITORY_NAME: its address and the key that signs it. Updating this
package moves the computer to a new address or a new key without any other step.

%install
install -Dm644 %{SOURCE0} %{buildroot}$repos/$REPOSITORY_ID.repo
install -Dm644 %{SOURCE1} %{buildroot}%{_sysconfdir}/pki/rpm-gpg/RPM-GPG-KEY-$REPOSITORY_ID

%files
%config $repos/$REPOSITORY_ID.repo
%{_sysconfdir}/pki/rpm-gpg/RPM-GPG-KEY-$REPOSITORY_ID
END
    rpmbuild -bb --quiet --define "_topdir $top" --define '_binary_payload w19.zstdio' "$top/SPECS/release.spec" >&2
}
