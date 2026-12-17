#!/usr/bin/env bash
# Looks at the latest release of every program and says what changed since the last publication.
#
# Usage: look.sh --state DIR --out DIR [--all]
#   --state  folder with the state.tsv of the last publication, or without it
#   --out    folder where plan.tsv is written, with the files of each release in files-<name>.tsv
#   --all    take every program again, even unchanged
#
# Output: changed=true when there is something to take or to rebuild. Needs gh and GH_TOKEN, and nothing
# else: it runs every hour, and reads two small answers per program.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
load_settings
load_programs
need gh sha256sum awk

STATE='' OUT='' ALL=no
while [ $# -gt 0 ]; do
    case $1 in
        --state) STATE=${2:?}/state.tsv; shift 2 ;;
        --out) OUT=${2:?}; shift 2 ;;
        --all) ALL=yes; shift ;;
        *) die "usage: look.sh --state DIR --out DIR [--all]" ;;
    esac
done
[ -n "$STATE" ] && [ -n "$OUT" ] || die "usage: look.sh --state DIR --out DIR [--all]"
[ -f "$STATE" ] || STATE=/dev/null
mkdir -p "$OUT"

today=$(date -u +%F)
inputs=$({
    cd "$ROOT_DIR"
    sha256sum scripts/* site/* | sort
    sha256sum <"${PROGRAMS_FILE:-programs.conf}"
    sed -n 's/^\([A-Z_]*\)=.*/\1/p' settings.env | while IFS= read -r key; do printf '%s=%s\n' "$key" "${!key}"; done
} | sha256sum | cut -c1-32)

FIELDS='[.tag_name, (.draft|tostring), .published_at], (.assets[] | [.name, (.digest // ("updated " + .updated_at)), (.size|tostring)]) | @tsv'

latest_release() {
    local repository=$1 prereleases=$2
    if [ "$prereleases" = yes ]; then
        gh api "repos/$repository/releases?per_page=50" --jq "[.[] | select((.draft|not) and (.tag_name|test(\"^v?[0-9]\")))] | sort_by(.published_at) | last | if . == null then empty else $FIELDS end"
    else
        gh api "repos/$repository/releases/latest" --jq "$FIELDS"
    fi
}

changed=no
: >"$OUT/plan.tsv"
for name in "${PROGRAMS[@]}"; do
    entry=$(program_entry "$name")
    IFS=$TAB read -r _ _ served served_digest served_entry _ _ refused_digest refused_day _ \
        < <(awk -F '\t' -v name="$name" '$1=="program"&&$2==name' "$STATE"; echo) || true
    action=fetch tag=- digest=- published=-
    if ! answer=$(latest_release "${PROGRAM[$name.repository]}" "${PROGRAM[$name.prereleases]}" 2>&1); then
        case $answer in
            *"HTTP 404"*) action=gone ;;
            *) action=unknown; note "warning: $name: GitHub did not answer: $answer" ;;
        esac
    elif [ -z "$answer" ]; then
        action=gone
    else
        IFS=$TAB read -r tag draft published <<<"${answer%%$'\n'*}"
        printf '%s\n' "$answer" | sed 1d | sort >"$OUT/files-$name.tsv"
        digest=$({ echo "$tag"; cat "$OUT/files-$name.tsv"; } | sha256sum | cut -c1-32)
        if [ "$draft" != false ]; then
            action=gone
        elif [[ ! $tag =~ ^v?[0-9][0-9A-Za-z.+_~-]*$ ]]; then
            action=gone
            note "warning: $name: the latest release is $tag, which is not a version"
        elif [ "$ALL" = yes ]; then
            action=fetch
        elif [ "$digest" = "${refused_digest:-}" ] && [ "$today" = "${refused_day:-}" ] && [ "$entry" = "${served_entry:-}" ]; then
            action=refused
        elif [ "$digest" = "${served_digest:-}" ] && [ "$entry" = "${served_entry:-}" ]; then
            action=same
        fi
    fi
    if [ "$action" = gone ] && [ -n "${served:-}" ] && [ "${served:-}" != - ]; then
        note "$name: no published release any more, $served stays served"
    fi
    [ "$action" != fetch ] || changed=yes
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$action" "$tag" "$digest" "$entry" "$published" >>"$OUT/plan.tsv"
    note "$name: $action ($tag)"
done

rebuild=no
if [ "$inputs" != "$(awk -F '\t' '$1=="inputs"{print $2; exit}' "$STATE")" ]; then
    rebuild=yes
    note "the settings, the list or the scripts changed since the last publication"
fi
[ "$ALL" = no ] || rebuild=yes
printf '%s\n' "$inputs" >"$OUT/inputs"
printf '%s\n' "$rebuild" >"$OUT/rebuild"
if [ "$changed$rebuild" = nono ]; then output changed=false; else output changed=true; fi
output "base=$REPOSITORY_BASE_URL"
