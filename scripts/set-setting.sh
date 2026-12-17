#!/usr/bin/env bash
# Changes the address or the key everywhere at once.
# Usage: set-setting.sh REPOSITORY_BASE_URL https://example.org
#        set-setting.sh REPOSITORY_KEY_FINGERPRINT 0123456789ABCDEF0123456789ABCDEF01234567
#        set-setting.sh REPOSITORY_CONFIG_REVISION next      (the key was renewed or its name changed)
# It rewrites settings.env and every file of SETTINGS_FILES, and counts the change in
# REPOSITORY_CONFIG_REVISION, so that the computers take the new release package at their next update.
# Commit and push afterwards: the workflow publishes by itself.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_settings

usage="usage: set-setting.sh REPOSITORY_BASE_URL|REPOSITORY_KEY_FINGERPRINT|REPOSITORY_CONFIG_REVISION VALUE"
name=${1:?$usage}
new=${2:?$usage}
case $name in
    REPOSITORY_BASE_URL)
        [[ $new =~ ^https?://[A-Za-z0-9.:-]+(/[A-Za-z0-9._~/-]*[A-Za-z0-9._~-])?$ ]] || die "not an address without a trailing slash: $new"
        ;;
    REPOSITORY_KEY_FINGERPRINT)
        is_fingerprint "$new" || die "a fingerprint is 40 hexadecimal digits in capitals, without spaces"
        ;;
    REPOSITORY_CONFIG_REVISION)
        [ "$new" = next ] || die "the only value is: next"
        ;;
    *) die "$usage" ;;
esac

revision=$((REPOSITORY_CONFIG_REVISION + 1))
if [ "$new" != next ]; then
    old=${!name}
    [ "$old" != "$new" ] || die "$name is already $new"
    pattern=$(escape_sed "$old")
    replacement=$(escape_sed "$new")
    for file in settings.env $SETTINGS_FILES; do
        [ -f "$ROOT_DIR/$file" ] || die "$file is listed in SETTINGS_FILES and does not exist"
        sed -i "s|$pattern|$replacement|g" "$ROOT_DIR/$file"
    done
    note "$name is now $new in settings.env and in: $SETTINGS_FILES"
fi
sed -i "s|^REPOSITORY_CONFIG_REVISION=.*|REPOSITORY_CONFIG_REVISION=$revision|" "$ROOT_DIR/settings.env"
note "REPOSITORY_CONFIG_REVISION is now $revision: the next publication carries a newer $RELEASE_PACKAGE_NAME"
