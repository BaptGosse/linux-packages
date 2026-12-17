#!/usr/bin/env bash
# Checks settings.env and programs.conf, and that the files of SETTINGS_FILES show the address and the
# fingerprint of settings.env.
# Usage: check-settings.sh [--for-publication]
# With --for-publication, the address must also have a DNS record: packages that carry an address which
# leads nowhere would leave every computer without updates.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_settings
load_programs
status=0
for file in $SETTINGS_FILES; do
    path=$ROOT_DIR/$file
    [ -f "$path" ] || { note "$file does not exist"; status=1; continue; }
    for value in "$REPOSITORY_BASE_URL" "$REPOSITORY_KEY_FINGERPRINT"; do
        grep -qF "$value" "$path" || { note "$file does not show $value"; status=1; }
    done
done
[ "$status" = 0 ] || die "run set-setting.sh instead of editing the files by hand"
if [ "${1:-}" = --for-publication ]; then
    host=${REPOSITORY_BASE_URL#*://}
    host=${host%%[/:]*}
    getent hosts "$host" >/dev/null || die "$host has no DNS record yet. Add it, or use the address of GitHub until then: scripts/set-setting.sh REPOSITORY_BASE_URL https://baptgosse.github.io/linux-packages"
fi
note "settings: $REPOSITORY_BASE_URL, ${#PROGRAMS[@]} programs: ${PROGRAMS[*]}"
